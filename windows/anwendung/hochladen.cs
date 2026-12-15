using System;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.IO;
using System.Linq;
using System.Net.Http;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using Exposure.Core;
using static Exposure.Native;

namespace Exposure;

/// Secrets in the Windows Credential Manager (per user, encrypted by the system).
static class Credentials
{
    const uint Generic = 1, PersistLocalMachine = 2;
    static string Target(string account) => "Exposure/" + account;

    public static void Set(string account, string value)
    {
        CredDelete(Target(account), Generic, 0);
        if (string.IsNullOrEmpty(value)) return;
        var blob = Encoding.Unicode.GetBytes(value);
        var ptr = Marshal.AllocHGlobal(blob.Length);
        try
        {
            Marshal.Copy(blob, 0, ptr, blob.Length);
            var c = new CREDENTIAL
            {
                Type = Generic, TargetName = Target(account), CredentialBlob = ptr, CredentialBlobSize = (uint)blob.Length,
                Persist = PersistLocalMachine, UserName = account,
            };
            CredWrite(ref c, 0);
        }
        finally { Marshal.FreeHGlobal(ptr); }
    }

    public static string Get(string account)
    {
        if (!CredRead(Target(account), Generic, 0, out var p)) return "";
        try
        {
            var c = Marshal.PtrToStructure<CREDENTIAL>(p);
            if (c.CredentialBlob == IntPtr.Zero || c.CredentialBlobSize == 0) return "";
            return Marshal.PtrToStringUni(c.CredentialBlob, (int)c.CredentialBlobSize / 2);
        }
        finally { CredFree(p); }
    }
}

/// Where uploads go: S3, or one of the custom uploaders by id.
sealed record Destination(bool S3, Guid? Custom)
{
    public static readonly Destination Amazon = new(true, null);
    public static Destination Uploader(Guid id) => new(false, id);
}

sealed record UploadRecord
{
    public Guid Id { get; init; } = Guid.NewGuid();
    public DateTime Date { get; init; } = DateTime.Now;
    public string FileName { get; init; } = "";
    public string Url { get; init; } = "";
    public string? DeletionURL { get; init; }
    public string Destination { get; init; } = "";
    public Guid? HistoryID { get; init; }
}

sealed class UploadService
{
    public static readonly UploadService Shared = new();
    static readonly HttpClient http = new() { Timeout = TimeSpan.FromMinutes(5) };
    static readonly JsonSerializerOptions json = new() { WriteIndented = true };

    public readonly ObservableCollection<CustomUploader> Uploaders = [];
    public readonly ObservableCollection<UploadRecord> Records = [];
    public event Action? Changed;
    readonly string uploadersPath = Path.Combine(Prefs.Folder, "uploaders.json");
    readonly string recordsPath = Path.Combine(Prefs.Folder, "uploads.json");

    UploadService()
    {
        try { foreach (var u in JsonSerializer.Deserialize<List<CustomUploader>>(File.ReadAllText(uploadersPath)) ?? []) Uploaders.Add(u); } catch { }
        try { foreach (var r in JsonSerializer.Deserialize<List<UploadRecord>>(File.ReadAllText(recordsPath)) ?? []) Records.Add(r); } catch { }
        Uploaders.CollectionChanged += (_, _) => { SaveUploaders(); Changed?.Invoke(); };
    }

    public void SaveUploaders() => File.WriteAllText(uploadersPath, JsonSerializer.Serialize(Uploaders.ToList(), json));
    void SaveRecords() => File.WriteAllText(recordsPath, JsonSerializer.Serialize(Records.ToList(), json));

    public Destination? Destination
    {
        get => Prefs.Get<Destination?>(Prefs.Key.Destination, null);
        set
        {
            if (value == null) Prefs.Remove(Prefs.Key.Destination); else Prefs.Set(Prefs.Key.Destination, value);
            Changed?.Invoke();
        }
    }

    public string S3Secret
    {
        get => Credentials.Get("s3.secret");
        set { Credentials.Set("s3.secret", value); Changed?.Invoke(); }
    }

    public bool IsConfigured => Destination switch
    {
        { S3: true } => Prefs.S3 is { } c && c.Bucket != "" && c.AccessKey != "" && S3Secret != "",
        { Custom: { } id } => Uploaders.Any(u => u.Id == id),
        _ => false,
    };

    public string Name(Destination? d) => d switch
    {
        { S3: true } => "Amazon S3 or compatible",
        { Custom: { } id } => Uploaders.FirstOrDefault(u => u.Id == id)?.DisplayName ?? "Missing uploader",
        _ => "None",
    };

    public CustomUploader ImportSXCU(string path)
    {
        var u = CustomUploader.LoadSXCU(File.ReadAllBytes(path));
        Uploaders.Add(u);
        return u;
    }

    public void Replace(CustomUploader u)
    {
        int i = Uploaders.ToList().FindIndex(x => x.Id == u.Id);
        if (i >= 0) Uploaders[i] = u; else Uploaders.Add(u);
    }

    // Upload

    public async Task<UploadRecord> Upload(byte[] data, string fileName, string mimeType, Guid? historyID = null)
    {
        var dest = Destination ?? throw new CustomUploader.UploadException("Choose an upload destination in Settings first.");
        CustomUploader.Result result;
        if (dest.S3) result = await UploadS3(data, fileName, mimeType);
        else
        {
            var u = Uploaders.FirstOrDefault(x => x.Id == dest.Custom) ?? throw new CustomUploader.UploadException("The selected uploader no longer exists.");
            result = await UploadCustom(u, data, fileName, mimeType);
        }
        var rec = new UploadRecord { FileName = fileName, Url = result.Url, DeletionURL = result.DeletionURL, Destination = Name(dest), HistoryID = historyID };
        Records.Insert(0, rec);
        SaveRecords();
        return rec;
    }

    static HttpRequestMessage Message(PreparedRequest r)
    {
        var m = new HttpRequestMessage(new HttpMethod(r.Method), r.Url);
        if (r.Body.Length > 0 || r.Method is "POST" or "PUT" or "PATCH") m.Content = new ByteArrayContent(r.Body);
        foreach (var (k, v) in r.Headers)
        {
            if (k.Equals("Host", StringComparison.OrdinalIgnoreCase) || k.Equals("Content-Length", StringComparison.OrdinalIgnoreCase)) continue;
            // Content-Type and friends belong to the content in HttpClient, everything else to the request.
            if (!m.Headers.TryAddWithoutValidation(k, v)) m.Content?.Headers.TryAddWithoutValidation(k, v);
        }
        return m;
    }

    static async Task<(byte[] body, int status, Dictionary<string, string> headers, string? url)> Send(PreparedRequest r)
    {
        using var resp = await http.SendAsync(Message(r));
        var body = await resp.Content.ReadAsByteArrayAsync();
        var headers = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        foreach (var h in resp.Headers) headers[h.Key] = string.Join(", ", h.Value);
        foreach (var h in resp.Content.Headers) headers[h.Key] = string.Join(", ", h.Value);
        return (body, (int)resp.StatusCode, headers, resp.RequestMessage?.RequestUri?.ToString());
    }

    async Task<CustomUploader.Result> UploadCustom(CustomUploader u, byte[] data, string fileName, string mimeType)
    {
        var ctx = new TemplateContext { Ask = (kind, args) => Prompt(kind, args) };
        var req = u.MakeRequest(data, fileName, mimeType, ctx);
        var (body, status, headers, url) = await Send(req);
        return u.Parse(body, status, headers, url, fileName, ctx);
    }

    async Task<CustomUploader.Result> UploadS3(byte[] data, string fileName, string mimeType)
    {
        var c = Prefs.S3;
        var key = c.ObjectKey(fileName);
        var url = c.ObjectURL(key) ?? throw new CustomUploader.UploadException($"Not a valid endpoint: {c.Endpoint}");
        var req = new PreparedRequest(url) { Method = "PUT", Body = data };
        req.Headers["Content-Type"] = mimeType;
        SigV4.Sign(req, c.AccessKey, S3Secret, c.Region);
        var (body, status, _, _) = await Send(req);
        if (status is < 200 or >= 300)
        {
            var msg = UploaderTemplate.RegexValue(Encoding.UTF8.GetString(body), "<Message>(.*?)</Message>", "1");
            throw new CustomUploader.UploadException(msg ?? $"S3 answered with status {status}.");
        }
        return new CustomUploader.Result(c.PublicURL(key)?.ToString() ?? url.ToString(), null, url.ToString());
    }

    /// Removes the file from the server when possible (S3 or a deletion URL), then from the list.
    public async Task Delete(UploadRecord r)
    {
        if (r.DeletionURL is { } del && Uri.TryCreate(del, UriKind.Absolute, out var url))
        {
            if (r.Destination == Name(Exposure.Destination.Amazon))
            {
                var req = new PreparedRequest(url) { Method = "DELETE" };
                var c = Prefs.S3;
                SigV4.Sign(req, c.AccessKey, S3Secret, c.Region);
                try { await Send(req); } catch { }
            }
            else Shell.Open(del);
        }
        Forget(r);
    }

    public void Forget(UploadRecord r)
    {
        var hit = Records.FirstOrDefault(x => x.Id == r.Id);
        if (hit != null) Records.Remove(hit);
        SaveRecords();
    }

    /// The {prompt:} and {select:} template functions ask the user while the request is built.
    static string? Prompt(string kind, IReadOnlyList<string> args)
    {
        var w = new Window
        {
            Title = "Exposure", SizeToContent = SizeToContent.WidthAndHeight, ResizeMode = ResizeMode.NoResize,
            WindowStartupLocation = WindowStartupLocation.CenterScreen, Topmost = true, ShowInTaskbar = false,
        };
        string? result = null;
        var stack = new StackPanel { Margin = new Thickness(20), MinWidth = 300 };
        if (kind == "select")
        {
            stack.Children.Add(new TextBlock { Text = "Choose a value", FontWeight = FontWeights.SemiBold, Margin = new Thickness(0, 0, 0, 10) });
            foreach (var a in args)
            {
                var b = new Button { Content = a, Margin = new Thickness(0, 0, 0, 6), Padding = new Thickness(10, 4, 10, 4), HorizontalAlignment = HorizontalAlignment.Stretch };
                b.Click += (_, _) => { result = a; w.DialogResult = true; };
                stack.Children.Add(b);
            }
        }
        else
        {
            stack.Children.Add(new TextBlock { Text = args.Count > 0 && args[0] != "" ? args[0] : "Input", FontWeight = FontWeights.SemiBold, Margin = new Thickness(0, 0, 0, 10) });
            var box = new TextBox { Text = args.Count > 1 ? args[1] : "", MinWidth = 280 };
            stack.Children.Add(box);
            var row = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right, Margin = new Thickness(0, 14, 0, 0) };
            var ok = new Button { Content = "OK", IsDefault = true, MinWidth = 80, Margin = new Thickness(0, 0, 8, 0) };
            ok.Click += (_, _) => { result = box.Text; w.DialogResult = true; };
            row.Children.Add(ok);
            row.Children.Add(new Button { Content = "Cancel", IsCancel = true, MinWidth = 80 });
            stack.Children.Add(row);
            w.Loaded += (_, _) => { box.Focus(); box.SelectAll(); };
        }
        w.Content = stack;
        w.ShowDialog();
        return result;
    }
}
