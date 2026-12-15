using System;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Documents;
using System.Windows.Interop;
using System.Windows.Media;
using Exposure.Core;
using Microsoft.Win32;
using SkiaSharp;
using static Exposure.Native;

namespace Exposure;

static class Shell
{
    public static void Open(string target)
    {
        try { Process.Start(new ProcessStartInfo(target) { UseShellExecute = true }); }
        catch (Exception e) { Toast.Show("Could not open", e.Message); }
    }

    public static void Reveal(string file)
    {
        try { Process.Start("explorer.exe", $"/select,\"{file}\""); } catch { }
    }
}

static class Output
{
    public static void CopyString(string s)
    {
        for (int i = 0; i < 5; i++)
        {
            // The clipboard is a shared resource; another app may hold it for a moment.
            try { Clipboard.SetDataObject(s, true); return; }
            catch (COMException) { System.Threading.Thread.Sleep(40); }
        }
    }

    /// PNG (keeps transparency, read by browsers and Office) plus a DIB for older apps.
    public static void CopyImage(SKImage image)
    {
        var data = new DataObject();
        data.SetData("PNG", new MemoryStream(ImageUtil.Png(image)), false);
        data.SetImage(ImageUtil.ToBitmapSource(image));
        for (int i = 0; i < 5; i++)
        {
            try { Clipboard.SetDataObject(data, true); return; }
            catch (COMException) { System.Threading.Thread.Sleep(40); }
        }
        Toast.Show("Could not copy", "Another app is holding the clipboard.");
    }

    public static string FileName(ShotSession s, SKImage image) => FileNaming.Name(Prefs.FileTemplate, new FileNaming.Context
    {
        Date = s.Document.Created, App = s.Document.SourceApp, Window = s.Document.SourceWindow, Mode = s.Document.Mode,
        Width = image.Width, Height = image.Height, Counter = Prefs.FileTemplate.Contains("{counter}") ? Prefs.NextCounter() : 1,
    });

    public static byte[] Encoded(SKImage image, SaveFormat format) => format == SaveFormat.Jpeg ? ImageUtil.Jpeg(image) : ImageUtil.Png(image);

    static string? ChooseFolder()
    {
        var d = new OpenFolderDialog
        {
            Title = "Choose where Exposure saves screenshots. You can change this later in Settings.",
            InitialDirectory = Environment.GetFolderPath(Environment.SpecialFolder.MyPictures),
        };
        return d.ShowDialog() == true ? d.FolderName : null;
    }

    /// Saves to the default folder (asks once). Returns the written file.
    public static string? Save(ShotSession s)
    {
        using var image = Renderer.Export(s, Prefs.DownscaleHiDpi);
        var folder = Prefs.SaveFolder;
        if (folder == null)
        {
            folder = ChooseFolder();
            if (folder == null) return null;
            Prefs.SaveFolder = folder;
        }
        var ext = Prefs.SaveFormat == SaveFormat.Jpeg ? ".jpg" : ".png";
        var name = FileName(s, image);
        var path = Path.Combine(folder, name + ext);
        for (int n = 2; File.Exists(path); n++) path = Path.Combine(folder, $"{name} {n}{ext}");
        try
        {
            Directory.CreateDirectory(folder);
            File.WriteAllBytes(path, Encoded(image, Prefs.SaveFormat));
            HistoryStore.Shared.Update(s.Document.Id, e => e with { SavedPath = path });
            return path;
        }
        catch (Exception e)
        {
            MessageBox.Show(e.Message, "Could not save", MessageBoxButton.OK, MessageBoxImage.Error);
            return null;
        }
    }

    /// Save dialog; the chosen type (or a typed .jpg) decides the format.
    public static string? SaveAs(ShotSession s, Window? owner)
    {
        using var image = Renderer.Export(s, Prefs.DownscaleHiDpi);
        var d = new SaveFileDialog
        {
            FileName = FileName(s, image),
            Filter = "PNG image|*.png|JPEG image|*.jpg;*.jpeg",
            FilterIndex = Prefs.SaveFormat == SaveFormat.Jpeg ? 2 : 1,
            AddExtension = true,
            InitialDirectory = Prefs.SaveFolder ?? "",
        };
        if (d.ShowDialog(owner) != true) return null;
        var ext = Path.GetExtension(d.FileName).ToLowerInvariant();
        var fmt = ext is ".jpg" or ".jpeg" ? SaveFormat.Jpeg : SaveFormat.Png;
        try
        {
            File.WriteAllBytes(d.FileName, Encoded(image, fmt));
            HistoryStore.Shared.Update(s.Document.Id, e => e with { SavedPath = d.FileName });
            return d.FileName;
        }
        catch (Exception e)
        {
            MessageBox.Show(e.Message, "Could not save", MessageBoxButton.OK, MessageBoxImage.Error);
            return null;
        }
    }

    /// Writes a temporary PNG (for drag-out, open with, share).
    public static string? TemporaryFile(ShotSession s)
    {
        try
        {
            using var image = Renderer.Export(s, Prefs.DownscaleHiDpi);
            var dir = Path.Combine(Path.GetTempPath(), "Exposure");
            Directory.CreateDirectory(dir);
            var path = Path.Combine(dir, FileName(s, image) + ".png");
            File.WriteAllBytes(path, ImageUtil.Png(image));
            return path;
        }
        catch { return null; }
    }

    /// Fits the image on one page, in the orientation that suits it.
    public static void Print(ShotSession s)
    {
        using var img = Renderer.Export(s);
        var dlg = new PrintDialog();
        dlg.PrintTicket.PageOrientation = img.Width > img.Height ? System.Printing.PageOrientation.Landscape : System.Printing.PageOrientation.Portrait;
        if (dlg.ShowDialog() != true) return;
        double pw = dlg.PrintableAreaWidth, ph = dlg.PrintableAreaHeight;
        double ppp = s.Document.PixelsPerPoint;
        double w = img.Width / ppp, h = img.Height / ppp;
        double f = Math.Min(1, Math.Min(pw * 0.94 / w, ph * 0.94 / h));
        var visual = new DrawingVisual();
        using (var dc = visual.RenderOpen())
            dc.DrawImage(ImageUtil.ToBitmapSource(img), new Rect((pw - w * f) / 2, (ph - h * f) / 2, w * f, h * f));
        dlg.PrintVisual(visual, "Exposure screenshot");
    }

    public static void OpenWith(ShotSession s, Window? owner)
    {
        if (TemporaryFile(s) is not { } file) return;
        var info = new OPENASINFO { pcszFile = file, oaifInFlags = 0x04 | 0x01 | 0x20 };  // exec, allow registration, hide registration
        var hwnd = owner != null ? new WindowInteropHelper(owner).Handle : IntPtr.Zero;
        SHOpenWithDialog(hwnd, ref info);
    }

    public static void Share(ShotSession s, Window owner)
    {
        if (TemporaryFile(s) is not { } file) return;
        if (!ShareSheet.Show(owner, file)) Shell.Reveal(file);
    }

    /// Uploads the rendered image and runs the after-upload actions.
    public static async void Upload(ShotSession s)
    {
        var svc = UploadService.Shared;
        if (!svc.IsConfigured)
        {
            Toast.Show("No upload destination", "Choose one in Settings, Destinations.", ("Open Settings", () => SettingsWindow.ShowTab("Destinations")));
            return;
        }
        byte[] data;
        string name;
        using (var image = Renderer.Export(s, Prefs.DownscaleHiDpi))
        {
            data = Encoded(image, Prefs.SaveFormat);
            name = FileName(s, image) + (Prefs.SaveFormat == SaveFormat.Jpeg ? ".jpg" : ".png");
        }
        var mime = Prefs.SaveFormat == SaveFormat.Jpeg ? "image/jpeg" : "image/png";
        HistoryStore.Shared.Store(s);
        var hid = s.Document.Id;
        Toast.Show("Uploading…", svc.Name(svc.Destination), sticky: true);
        try
        {
            var rec = await svc.Upload(data, name, mime, hid);
            HistoryStore.Shared.Update(hid, e => e with { UploadURL = rec.Url });
            if (Prefs.CopyURL) CopyString(rec.Url);
            if (Prefs.OpenURL) Shell.Open(rec.Url);
            if (Prefs.Notify) Toast.Show(Prefs.CopyURL ? "Link copied" : "Uploaded", rec.Url, ("Open", () => Shell.Open(rec.Url)));
            else Toast.Hide();
        }
        catch (Exception e)
        {
            Toast.Show("Upload failed", e is System.Net.Http.HttpRequestException h ? h.Message : e.Message);
        }
    }
}
