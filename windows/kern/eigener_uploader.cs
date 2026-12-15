using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.Json.Serialization;
using System.Text.RegularExpressions;
using System.Xml;

namespace Exposure.Core;

/// A custom HTTP uploader, field-compatible with ShareX `.sxcu` files so existing configs import as-is.
public sealed record CustomUploader
{
    [JsonConverter(typeof(JsonStringEnumConverter))]
    public enum BodyType { None, MultipartFormData, FormURLEncoded, JSON, XML, Binary }

    /// Local identity for the destination setting; not part of the .sxcu format.
    [JsonPropertyName("ExposureID")] public Guid Id { get; init; } = Guid.NewGuid();
    public string? Version { get; init; }
    public string? Name { get; init; }
    public string? DestinationType { get; init; }
    public string? RequestMethod { get; init; }
    [JsonPropertyName("RequestURL")] public string RequestURL { get; init; } = "";
    public Dictionary<string, string>? Parameters { get; init; }
    public Dictionary<string, string>? Headers { get; init; }
    public BodyType? Body { get; init; }
    public Dictionary<string, string>? Arguments { get; init; }
    public string? FileFormName { get; init; }
    public string? Data { get; init; }
    [JsonPropertyName("URL")] public string? Url { get; init; }
    [JsonPropertyName("ThumbnailURL")] public string? ThumbnailURL { get; init; }
    [JsonPropertyName("DeletionURL")] public string? DeletionURL { get; init; }
    public string? ErrorMessage { get; init; }

    public CustomUploader() { }

    public static CustomUploader Make(string name, string requestURL, string method = "POST",
                                      BodyType body = BodyType.MultipartFormData, string fileFormName = "file") => new()
    {
        Name = name, RequestURL = requestURL, RequestMethod = method, Body = body, FileFormName = fileFormName,
        DestinationType = "ImageUploader, FileUploader", Version = "17.0.0",
    };

    /// Name shown in the UI: the explicit name, else the request host.
    [JsonIgnore]
    public string DisplayName => !string.IsNullOrEmpty(Name) ? Name
        : Uri.TryCreate(RequestURL, UriKind.Absolute, out var u) ? u.Host : RequestURL;

    static readonly JsonSerializerOptions ReadOptions = new()
    {
        PropertyNameCaseInsensitive = true,
        ReadCommentHandling = JsonCommentHandling.Skip,
        AllowTrailingCommas = true,
    };

    public static CustomUploader LoadSXCU(byte[] data)
    {
        var u = JsonSerializer.Deserialize<CustomUploader>(data, ReadOptions) ?? throw new InvalidDataException("The file is empty.");
        if (string.IsNullOrWhiteSpace(u.RequestURL)) throw new InvalidDataException("The file has no RequestURL.");
        return u with { Id = Guid.NewGuid() };
    }

    public byte[] ExportSXCU()
    {
        var o = new SortedDictionary<string, object?>(StringComparer.Ordinal);
        void Put(string k, object? v) { if (v != null) o[k] = v; }
        Put("Version", Version); Put("Name", Name); Put("DestinationType", DestinationType); Put("RequestMethod", RequestMethod);
        Put("RequestURL", RequestURL); Put("Parameters", Parameters); Put("Headers", Headers); Put("Body", Body?.ToString());
        Put("Arguments", Arguments); Put("FileFormName", FileFormName); Put("Data", Data); Put("URL", Url);
        Put("ThumbnailURL", ThumbnailURL); Put("DeletionURL", DeletionURL); Put("ErrorMessage", ErrorMessage);
        return JsonSerializer.SerializeToUtf8Bytes(o, new JsonSerializerOptions
        {
            WriteIndented = true,
            Encoder = System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping,
        });
    }

    // Request

    public sealed class UploadException(string message) : Exception(message);

    /// Builds the upload request for one file. Interactive functions ({inputbox}, {select}) go through `context.Ask`.
    public PreparedRequest MakeRequest(byte[] file, string fileName, string mimeType, TemplateContext? context = null)
    {
        var ctx = (context ?? new TemplateContext()).With(fileName: fileName);
        string Expand(string s) => UploaderTemplate.Expand(s, ctx);

        var urlText = Expand(RequestURL);
        if (!Uri.TryCreate(urlText, UriKind.Absolute, out var url)) throw new UploadException($"The request URL is not valid: {RequestURL}");
        if (Parameters is { Count: > 0 } p)
        {
            var extra = string.Join("&", p.Keys.Order(StringComparer.Ordinal).Select(k => $"{FormEncode(k)}={FormEncode(Expand(p[k]))}"));
            var b = new UriBuilder(url);
            b.Query = string.IsNullOrEmpty(b.Query.TrimStart('?')) ? extra : b.Query.TrimStart('?') + "&" + extra;
            url = b.Uri;
        }
        var req = new PreparedRequest(url) { Method = (RequestMethod ?? "POST").ToUpperInvariant() };
        foreach (var (k, v) in Headers ?? []) req.Headers[k] = Expand(v);

        var args = (Arguments ?? []).ToDictionary(kv => kv.Key, kv => Expand(kv.Value));
        var keys = args.Keys.Order(StringComparer.Ordinal).ToList();
        switch (Body ?? BodyType.MultipartFormData)
        {
            case BodyType.None:
                break;
            case BodyType.MultipartFormData:
                var form = new MultipartForm();
                foreach (var k in keys) form.AddField(k, args[k]);
                form.AddFile(FileFormName ?? "file", fileName, mimeType, file);
                req.Headers["Content-Type"] = form.ContentType;
                req.Body = form.Finish();
                break;
            case BodyType.FormURLEncoded:
                req.Headers["Content-Type"] = "application/x-www-form-urlencoded";
                req.Body = Encoding.UTF8.GetBytes(string.Join("&", keys.Select(k => $"{FormEncode(k)}={FormEncode(args[k])}")));
                break;
            case BodyType.JSON:
                req.Headers["Content-Type"] = "application/json";
                req.Body = Data != null ? Encoding.UTF8.GetBytes(Expand(Data))
                    : JsonSerializer.SerializeToUtf8Bytes(new SortedDictionary<string, string>(args, StringComparer.Ordinal));
                break;
            case BodyType.XML:
                req.Headers["Content-Type"] = "application/xml";
                req.Body = Encoding.UTF8.GetBytes(Expand(Data ?? ""));
                break;
            case BodyType.Binary:
                if (!req.Headers.ContainsKey("Content-Type")) req.Headers["Content-Type"] = mimeType;
                req.Body = file;
                break;
        }
        return req;
    }

    static string FormEncode(string s) => Uri.EscapeDataString(s);

    public sealed record Result(string Url, string? ThumbnailURL, string? DeletionURL);

    /// Reads the links out of a response. An empty URL template means the body itself is the link.
    public Result Parse(byte[] body, int status, IDictionary<string, string> headers, string? responseURL, string fileName,
                        TemplateContext? context = null)
    {
        var ctx = (context ?? new TemplateContext()).With(fileName: fileName) with
        {
            Response = Encoding.UTF8.GetString(body),
            ResponseHeaders = headers.ToDictionary(kv => kv.Key.ToLowerInvariant(), kv => kv.Value),
            ResponseURL = responseURL,
        };
        if (status is < 200 or >= 300)
        {
            var msg = ErrorMessage != null ? UploaderTemplate.Expand(ErrorMessage, ctx) : "";
            throw new UploadException(msg.Length == 0 ? $"The server answered with status {status}." : msg);
        }
        var template = (Url ?? "").Trim();
        var link = (template.Length == 0 ? ctx.Response : UploaderTemplate.Expand(template, ctx)).Trim();
        if (link.Length == 0) throw new UploadException("The response did not contain a link.");
        string? Opt(string? t)
        {
            if (string.IsNullOrEmpty(t)) return null;
            var v = UploaderTemplate.Expand(t, ctx).Trim();
            return v.Length == 0 ? null : v;
        }
        return new Result(link, Opt(ThumbnailURL), Opt(DeletionURL));
    }

    /// Ready-made destinations that work without an account, plus Imgur (needs a client ID).
    public static IReadOnlyList<CustomUploader> Presets =>
    [
        Make("Catbox", "https://catbox.moe/user/api.php", fileFormName: "fileToUpload") with { Arguments = new() { ["reqtype"] = "fileupload" } },
        Make("0x0.st", "https://0x0.st") with { Headers = new() { ["User-Agent"] = "Exposure" } },
        Make("Imgur", "https://api.imgur.com/3/image", fileFormName: "image") with
        {
            Headers = new() { ["Authorization"] = "Client-ID YOUR_CLIENT_ID" },
            Url = "{json:data.link}",
            DeletionURL = "https://imgur.com/delete/{json:data.deletehash}",
            ErrorMessage = "{json:data.error}",
        },
    ];
}

public sealed record TemplateContext
{
    public string FileName { get; init; } = "";
    public string Input { get; init; } = "";
    public string Response { get; init; } = "";
    public string? ResponseURL { get; init; }
    public Dictionary<string, string> ResponseHeaders { get; init; } = [];
    /// Answers {inputbox:title|default} and {select:a|b}; returns null to use the default.
    public Func<string, IReadOnlyList<string>, string?>? Ask { get; init; }
    public Func<int, int> Random { get; init; } = n => System.Random.Shared.Next(Math.Max(n, 1));

    public TemplateContext With(string fileName) => this with { FileName = fileName };
}

/// The `.sxcu` expression language: `{function:arg|arg}` with `\` escaping `{ } | \`.
public static class UploaderTemplate
{
    public static string Expand(string s, TemplateContext ctx)
    {
        var o = new StringBuilder();
        int i = 0;
        while (i < s.Length)
        {
            char ch = s[i];
            if (ch == '\\' && i + 1 < s.Length) { o.Append(s[i + 1]); i += 2; continue; }
            if (ch == '{' && MatchingBrace(s, i) is int end)
            {
                o.Append(Evaluate(s[(i + 1)..end], ctx));
                i = end + 1;
                continue;
            }
            o.Append(ch);
            i++;
        }
        return o.ToString();
    }

    static int? MatchingBrace(string s, int start)
    {
        int depth = 0;
        for (int i = start; i < s.Length; i++)
        {
            char c = s[i];
            if (c == '\\') { i++; continue; }
            if (c == '{') depth++;
            if (c == '}' && --depth == 0) return i;
        }
        return null;
    }

    /// Splits on unescaped `|` outside nested braces, keeping escapes for the later expand pass.
    static List<string> SplitArgs(string s)
    {
        var parts = new List<string>();
        var cur = new StringBuilder();
        int depth = 0;
        for (int i = 0; i < s.Length; i++)
        {
            char c = s[i];
            if (c == '\\' && i + 1 < s.Length) { cur.Append(c).Append(s[i + 1]); i++; continue; }
            if (c == '{') depth++;
            if (c == '}') depth--;
            if (c == '|' && depth == 0) { parts.Add(cur.ToString()); cur.Clear(); } else cur.Append(c);
        }
        parts.Add(cur.ToString());
        return parts;
    }

    static string Evaluate(string inner, TemplateContext ctx)
    {
        int colon = inner.IndexOf(':');
        string name = (colon >= 0 ? inner[..colon] : inner).ToLowerInvariant();
        var args = colon >= 0 ? SplitArgs(inner[(colon + 1)..]).Select(a => Expand(a, ctx)).ToList() : [];
        switch (name)
        {
            case "response": return ctx.Response;
            case "responseurl": return ctx.ResponseURL ?? "";
            case "filename": return ctx.FileName;
            case "input": return ctx.Input;
            case "header": return ctx.ResponseHeaders.GetValueOrDefault((args.FirstOrDefault() ?? "").ToLowerInvariant()) ?? "";
            case "base64": return Convert.ToBase64String(Encoding.UTF8.GetBytes(string.Join("|", args)));
            case "random": return args.Count == 0 ? "" : args[ctx.Random(args.Count)];
            case "select": return ctx.Ask?.Invoke("select", args) ?? args.FirstOrDefault() ?? "";
            case "inputbox": return ctx.Ask?.Invoke("inputbox", args) ?? (args.Count > 1 ? args[1] : "");
            case "outputbox": return "";
            case "json":
            {
                var (input, path) = args.Count > 1 ? (args[0], args[1]) : (ctx.Response, args.FirstOrDefault() ?? "");
                return JsonValue(input, path) ?? "";
            }
            case "xml":
            {
                var (input, path) = args.Count > 1 ? (args[0], args[1]) : (ctx.Response, args.FirstOrDefault() ?? "");
                return XmlValue(input, path) ?? "";
            }
            case "regex":
                return args.Count switch
                {
                    0 => "",
                    1 => RegexValue(ctx.Response, args[0], null),
                    2 => RegexValue(ctx.Response, args[0], args[1]),
                    _ => RegexValue(args[0], args[1], args[2]),
                } ?? "";
            default:
                return "{" + inner + "}";
        }
    }

    /// Minimal JsonPath: `data.link`, `files[0].url`, optional leading `$.`.
    public static string? JsonValue(string text, string path)
    {
        JsonNode? node;
        try { node = JsonNode.Parse(text); } catch { return null; }
        var p = path.Trim();
        if (p.StartsWith("$.")) p = p[2..]; else if (p == "$") p = "";
        var tokens = new List<object>();
        foreach (var seg in p.Split('.', StringSplitOptions.RemoveEmptyEntries))
        {
            var s = seg;
            int b = s.IndexOf('[');
            if (b < 0) { tokens.Add(s); continue; }
            if (b > 0) tokens.Add(s[..b]);
            s = s[b..];
            while (s.IndexOf('[') is int open && open >= 0 && s.IndexOf(']') is int close && close > open)
            {
                var idx = s[(open + 1)..close].Trim('\'', '"');
                tokens.Add(int.TryParse(idx, out var n) ? n : idx);
                s = s[(close + 1)..];
            }
        }
        foreach (var t in tokens)
        {
            if (t is int i && node is JsonArray arr && i >= 0 && i < arr.Count) node = arr[i];
            else if (t is string k && node is JsonObject obj && obj.TryGetPropertyValue(k, out var v)) node = v;
            else return null;
        }
        return node switch
        {
            null => null,
            JsonValue v when v.GetValueKind() == JsonValueKind.String => v.GetValue<string>(),
            JsonValue v => v.ToJsonString(),
            _ => node.ToJsonString(new JsonSerializerOptions { Encoder = System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping }),
        };
    }

    public static string? XmlValue(string text, string xpath)
    {
        try
        {
            var doc = new XmlDocument();
            doc.LoadXml(text);
            return doc.SelectSingleNode(xpath)?.InnerText;
        }
        catch { return null; }
    }

    /// `group` may be an index (0 = whole match) or a group name.
    public static string? RegexValue(string text, string pattern, string? group)
    {
        Match m;
        try { m = Regex.Match(text, pattern); } catch { return null; }
        if (!m.Success) return null;
        Group g;
        if (group != null && int.TryParse(group, out var i)) { if (i >= m.Groups.Count) return null; g = m.Groups[i]; }
        else if (!string.IsNullOrEmpty(group)) g = m.Groups[group];
        else g = m.Groups[0];
        return g.Success ? g.Value : null;
    }
}

/// multipart/form-data body builder.
public sealed class MultipartForm
{
    public string Boundary { get; } = "ExposureBoundary" + Guid.NewGuid().ToString("N").ToUpperInvariant();
    readonly MemoryStream body = new();

    public string ContentType => $"multipart/form-data; boundary={Boundary}";

    void Write(string s) { var b = Encoding.UTF8.GetBytes(s); body.Write(b, 0, b.Length); }

    public void AddField(string name, string value) =>
        Write($"--{Boundary}\r\nContent-Disposition: form-data; name=\"{name}\"\r\n\r\n{value}\r\n");

    public void AddFile(string name, string fileName, string mimeType, byte[] data)
    {
        Write($"--{Boundary}\r\nContent-Disposition: form-data; name=\"{name}\"; filename=\"{fileName}\"\r\nContent-Type: {mimeType}\r\n\r\n");
        body.Write(data, 0, data.Length);
        Write("\r\n");
    }

    public byte[] Finish()
    {
        Write($"--{Boundary}--\r\n");
        return body.ToArray();
    }
}
