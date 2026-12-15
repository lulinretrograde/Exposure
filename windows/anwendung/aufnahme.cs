using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading.Tasks;
using System.Windows;
using Exposure.Core;
using Microsoft.Win32;
using SkiaSharp;

namespace Exposure;

/// Runs a capture mode and then the after-capture tasks (from Settings, or from a URL's `then=`).
sealed class CaptureCoordinator
{
    public static readonly CaptureCoordinator Shared = new();
    bool busy;
    public ShotSession? Last { get; private set; }

    public void Perform(HotkeyAction action)
    {
        switch (action)
        {
            case HotkeyAction.Fullscreen: Capture(CaptureMode.Fullscreen); break;
            case HotkeyAction.Area: Capture(CaptureMode.Area); break;
            case HotkeyAction.Window: Capture(CaptureMode.Window); break;
            case HotkeyAction.Scrolling: Capture(CaptureMode.Scrolling); break;
            case HotkeyAction.ScrollingReverse: Capture(CaptureMode.ScrollingReverse); break;
            case HotkeyAction.RepeatArea: Capture(CaptureMode.RepeatArea); break;
            case HotkeyAction.Delayed: Capture(CaptureMode.Delayed, 3); break;
            case HotkeyAction.Append: Capture(CaptureMode.Append); break;
            case HotkeyAction.Ocr: Capture(CaptureMode.Ocr); break;
            case HotkeyAction.LoadClipboard: LoadClipboard(); break;
            case HotkeyAction.LoadFile: LoadFile(); break;
            case HotkeyAction.CopyLast:
                var s = Last ?? (HistoryStore.Shared.Entries.FirstOrDefault() is { } e ? HistoryStore.Shared.Load(e.Id) : null);
                if (s != null)
                {
                    Output.CopyImage(Renderer.Export(s));
                    Toast.Show("Last capture copied");
                }
                break;
        }
    }

    public async void Capture(CaptureMode mode, int? delay = null, IReadOnlyList<AfterAction>? then = null)
    {
        if (busy || AreaSelector.IsActive) return;
        busy = true;
        try { await Run(mode, delay, then); }
        catch (Exception e) { Toast.Show("Capture failed", e.Message); }
        finally { busy = false; }
    }

    async Task Run(CaptureMode mode, int? delay, IReadOnlyList<AfterAction>? then)
    {
        switch (mode)
        {
            case CaptureMode.Fullscreen:
                Deliver(Screens.Capture(Screens.UnderCursor(), null, "fullscreen"), then);
                break;

            case CaptureMode.Delayed:
                await Countdown.Run(delay ?? 3);
                Deliver(Screens.Capture(Screens.UnderCursor(), null, "delayed"), then);
                break;

            case CaptureMode.Area or CaptureMode.Append or CaptureMode.Ocr:
            {
                var hint = mode == CaptureMode.Ocr ? "Select the text to copy" : null;
                if (await AreaSelector.Select(SelectorMode.Area, hint) is not SelectionResult.Area(var rect, var monitor, var frozen)) return;
                Capture c;
                if (frozen != null)
                {
                    c = new Capture { Image = ImageUtil.Crop(frozen, rect).ToRasterImage(true), Scale = monitor.Scale, Monitor = monitor.Name, Rect = rect };
                    var fg = Screens.Windows(monitor).FirstOrDefault();
                    c.SourceApp = fg?.App ?? "";
                    c.SourceWindow = fg?.Title ?? "";
                }
                else
                {
                    // Give the compositor a frame to remove the overlay.
                    await Task.Delay(60);
                    c = Screens.Capture(monitor, rect, "area");
                }
                c.Mode = mode == CaptureMode.Ocr ? "ocr" : "area";
                Prefs.StoreRepeat(rect, monitor.Name);
                if (mode == CaptureMode.Ocr) await TextRecognition.CopyText(c.Image);
                else if (mode == CaptureMode.Append && EditorWindow.Shared.Session is { } open)
                {
                    open.Edit(s => s.Append(c.Image, c.Scale));
                    EditorWindow.Shared.ShowAndFit();
                }
                else Deliver(c, then);
                break;
            }

            case CaptureMode.RepeatArea:
                if (Prefs.RepeatArea is not var (r, name) || Screens.Named(name) is not { } m)
                {
                    Toast.Show("No area to repeat yet", "Capture an area first.");
                    return;
                }
                Deliver(Screens.Capture(m, r, "area"), then);
                break;

            case CaptureMode.Window:
            {
                if (await AreaSelector.Select(SelectorMode.Window) is not SelectionResult.Window(var w, var monitor, _)) return;
                await Task.Delay(60);
                var style = Prefs.WindowBackground;
                using var raw = Screens.CaptureWindow(w);
                var img = WindowCompositor.Compose(raw, style, monitor.Scale);
                if (ReferenceEquals(img, raw)) img = raw.ToRasterImage(true);
                Deliver(new Capture
                {
                    Image = img, Scale = monitor.Scale, Monitor = monitor.Name, Rect = monitor.Local(w.Frame), Mode = "window",
                    SourceApp = w.App, SourceWindow = w.Title,
                }, then);
                break;
            }

            case CaptureMode.Scrolling or CaptureMode.ScrollingReverse:
                if (await new ScrollCapture().Run(mode == CaptureMode.ScrollingReverse) is { } sc) Deliver(sc, then);
                break;
        }
    }

    public void Deliver(Capture c, IReadOnlyList<AfterAction>? then = null) => Deliver(new ShotSession(c), then);

    public void Deliver(ShotSession s, IReadOnlyList<AfterAction>? then = null)
    {
        Last = s;
        HistoryStore.Shared.Store(s);
        var actions = then?.ToList() ?? [];
        if (then == null)
        {
            if (Prefs.AfterCopy) actions.Add(AfterAction.Copy);
            if (Prefs.AfterSave) actions.Add(AfterAction.Save);
            if (Prefs.AfterUpload) actions.Add(AfterAction.Upload);
            if (Prefs.AfterThumbnail) actions.Add(AfterAction.Thumbnail);
            if (Prefs.AfterEditor) actions.Add(AfterAction.Edit);
            if (actions.Count == 0) actions.Add(AfterAction.Edit);
        }
        var messages = new List<string>();
        foreach (var a in actions)
        {
            switch (a)
            {
                case AfterAction.Copy:
                    Output.CopyImage(Renderer.Export(s));
                    messages.Add("Copied");
                    break;
                case AfterAction.Save:
                    if (Output.Save(s) is { } path) messages.Add("Saved as " + Path.GetFileName(path));
                    break;
                case AfterAction.Upload: Output.Upload(s); break;
                case AfterAction.Pin: PinWindow.Show(s); break;
                case AfterAction.Thumbnail: ThumbnailPanel.Show(s); break;
                case AfterAction.Edit: EditorWindow.Shared.Open(s); break;
            }
        }
        if (messages.Count > 0 && !actions.Contains(AfterAction.Edit) && !actions.Contains(AfterAction.Upload))
            Toast.Show(string.Join(". ", messages));
    }

    public void LoadClipboard()
    {
        SKImage? img = null;
        double scale = 1;
        try
        {
            if (Clipboard.GetDataObject()?.GetData("PNG") is MemoryStream png) img = SKImage.FromEncodedData(png.ToArray());
            else if (Clipboard.ContainsImage() && Clipboard.GetImage() is { } bmp)
            {
                img = ImageUtil.FromBitmapSource(bmp);
                scale = Math.Max(1, Math.Round(bmp.DpiX / 96));
            }
            else if (Clipboard.ContainsFileDropList() && Clipboard.GetFileDropList() is { Count: > 0 } files && files[0] is { } f)
            {
                OpenFile(f);
                return;
            }
        }
        catch { }
        if (img == null)
        {
            Toast.Show("No image on the clipboard");
            return;
        }
        var s = new ShotSession(img, scale, "clipboard");
        HistoryStore.Shared.Store(s);
        EditorWindow.Shared.Open(s);
    }

    public void LoadFile()
    {
        var d = new OpenFileDialog
        {
            Filter = "Images|*.png;*.jpg;*.jpeg;*.gif;*.bmp;*.webp;*.tif;*.tiff;*.heic;*.ico|All files|*.*",
            Title = "Open image",
        };
        if (d.ShowDialog() == true) OpenFile(d.FileName);
    }

    public void OpenFile(string path)
    {
        (SKImage image, double scale)? loaded = null;
        try { loaded = ImageUtil.Load(File.ReadAllBytes(path)); } catch { }
        if (loaded is not var (img, scale))
        {
            Toast.Show("Could not open the image", Path.GetFileName(path));
            return;
        }
        var s = new ShotSession(img, scale, "file");
        s.Document.SourceWindow = Path.GetFileNameWithoutExtension(path);
        HistoryStore.Shared.Store(s);
        EditorWindow.Shared.Open(s);
    }

    public void Handle(URLCommand cmd)
    {
        if (!Prefs.UrlAPI)
        {
            Toast.Show("URL commands are turned off", "Turn them on in Settings, Advanced.", ("Open Settings", () => SettingsWindow.ShowTab("Advanced")));
            return;
        }
        switch (cmd)
        {
            case URLCommand.Show: EditorWindow.Shared.Reopen(); break;
            case URLCommand.Grab g: Capture(g.Mode, g.Delay, g.Then.Count == 0 ? null : g.Then); break;
            case URLCommand.Ocr: Capture(CaptureMode.Ocr); break;
            case URLCommand.LoadClipboard: LoadClipboard(); break;
            case URLCommand.LoadFile: LoadFile(); break;
            case URLCommand.Uploads: HistoryWindow.ShowWindow(uploads: true); break;
            case URLCommand.Settings: SettingsWindow.ShowTab(null); break;
        }
    }
}
