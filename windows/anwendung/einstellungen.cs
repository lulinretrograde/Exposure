using System;
using System.Collections.Generic;
using System.IO;
using System.Text.Json;
using System.Text.Json.Nodes;
using Exposure.Core;

namespace Exposure;

enum EscAction { Copy, Save, CopyAndSave, Close }
enum ThumbnailClose { ClickOutside, Esc, CloseButton }
enum WindowBackground { TrimShadow, Wallpaper, Solid, Transparent }
enum ScrollMode { Automatic, Manual }
enum DefaultZoom { Fit, Actual }
enum SaveFormat { Png, Jpeg }

static class Titles
{
    public static string Of(EscAction a) => a switch
    {
        EscAction.Copy => "Copy", EscAction.Save => "Save", EscAction.CopyAndSave => "Copy and save", _ => "Just close",
    };
    public static string Of(ThumbnailClose a) => a switch
    {
        ThumbnailClose.ClickOutside => "Click outside or Esc", ThumbnailClose.Esc => "Esc only", _ => "Only the close button",
    };
    public static string Of(WindowBackground a) => a switch
    {
        WindowBackground.TrimShadow => "No shadow", WindowBackground.Wallpaper => "Wallpaper",
        WindowBackground.Solid => "Solid colour", _ => "Shadow on transparent",
    };
    public static string Of(DefaultZoom a) => a == DefaultZoom.Fit ? "Fit to window" : "Prefer 100 %";
}

/// Settings in one JSON file next to the history (%LOCALAPPDATA%\Exposure\settings.json).
/// Every write saves at once, so a crash never loses a change.
static class Prefs
{
    public static readonly string Folder = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Exposure");
    static readonly string FilePath = Path.Combine(Folder, "settings.json");
    static JsonObject store = Load();

    public static event Action<string>? Changed;

    static JsonObject Load()
    {
        Directory.CreateDirectory(Folder);
        try { return JsonNode.Parse(File.ReadAllText(FilePath)) as JsonObject ?? []; }
        catch { return []; }
    }

    static void Save()
    {
        var tmp = FilePath + ".tmp";
        File.WriteAllText(tmp, store.ToJsonString(new JsonSerializerOptions { WriteIndented = true }));
        File.Move(tmp, FilePath, true);
    }

    public static bool Has(string key) => store.ContainsKey(key);

    public static T Get<T>(string key, T fallback)
    {
        if (!store.TryGetPropertyValue(key, out var n) || n is null) return fallback;
        try { return n.Deserialize<T>() ?? fallback; } catch { return fallback; }
    }

    public static void Set<T>(string key, T value)
    {
        store[key] = value is null ? null : JsonSerializer.SerializeToNode(value);
        Save();
        Changed?.Invoke(key);
    }

    public static void Remove(string key)
    {
        store.Remove(key);
        Save();
        Changed?.Invoke(key);
    }

    static TEnum GetEnum<TEnum>(string key, TEnum fallback) where TEnum : struct, Enum =>
        Enum.TryParse<TEnum>(Get(key, ""), true, out var v) ? v : fallback;
    static void SetEnum<TEnum>(string key, TEnum v) where TEnum : struct, Enum => Set(key, v.ToString());

    public static class Key
    {
        public const string AfterEditor = "after.editor", AfterThumbnail = "after.thumbnail", AfterCopy = "after.copy",
            AfterSave = "after.save", AfterUpload = "after.upload", ThumbnailClose = "thumbnail.close",
            WindowBackground = "window.background", WindowSolidColor = "window.solidColor", ScrollSpeed = "scroll.speed",
            ScrollMaxHeight = "scroll.maxHeight", ScrollMode = "scroll.mode", ScrollReverse = "scroll.reverse",
            LegacyArea = "area.legacy", DefaultZoom = "editor.defaultZoom", SaveFolder = "save.folder", SaveFormat = "save.format",
            DownscaleHiDpi = "save.downscaleHiDpi", FileTemplate = "save.template", UrlAPI = "advanced.urlAPI",
            EscAction = "advanced.escAction", HideTrayIcon = "advanced.hideTrayIcon", OcrRemoveBreaks = "advanced.ocrRemoveBreaks",
            Snapping = "draw.snapping", HandDrawn = "draw.handDrawn", ColorIndex = "draw.colorIndex", StrokeWidth = "draw.strokeWidth",
            ContrastMode = "inspector.contrast", ShowPoints = "inspector.points", RulerSensitivity = "ruler.sensitivity",
            RepeatRect = "repeat.rect", RepeatMonitor = "repeat.monitor", S3 = "upload.s3", Destination = "upload.destination",
            Counter = "save.counter", CopyURL = "afterUpload.copyURL", OpenURL = "afterUpload.openURL", Notify = "afterUpload.notify",
            EditorBounds = "editor.bounds", HistoryBounds = "history.bounds";
    }

    public static bool AfterEditor { get => Get(Key.AfterEditor, true); set => Set(Key.AfterEditor, value); }
    public static bool AfterThumbnail { get => Get(Key.AfterThumbnail, false); set => Set(Key.AfterThumbnail, value); }
    public static bool AfterCopy { get => Get(Key.AfterCopy, false); set => Set(Key.AfterCopy, value); }
    public static bool AfterSave { get => Get(Key.AfterSave, false); set => Set(Key.AfterSave, value); }
    public static bool AfterUpload { get => Get(Key.AfterUpload, false); set => Set(Key.AfterUpload, value); }
    public static ThumbnailClose ThumbnailClose { get => GetEnum(Key.ThumbnailClose, Exposure.ThumbnailClose.ClickOutside); set => SetEnum(Key.ThumbnailClose, value); }
    public static WindowBackground WindowBackground { get => GetEnum(Key.WindowBackground, Exposure.WindowBackground.Wallpaper); set => SetEnum(Key.WindowBackground, value); }
    public static string WindowSolidColorHex { get => Get(Key.WindowSolidColor, "#3B82F6"); set => Set(Key.WindowSolidColor, value); }
    public static RGB8 WindowSolidColor => ColorMath.ParseHex(WindowSolidColorHex) ?? new RGB8(59, 130, 246);
    public static double ScrollSpeed { get => Math.Max(0.25, Get(Key.ScrollSpeed, 1.0)); set => Set(Key.ScrollSpeed, value); }
    public static int ScrollMaxHeight { get => Math.Clamp(Get(Key.ScrollMaxHeight, 30_000), 1000, 400_000); set => Set(Key.ScrollMaxHeight, value); }
    public static ScrollMode ScrollMode { get => GetEnum(Key.ScrollMode, Exposure.ScrollMode.Automatic); set => SetEnum(Key.ScrollMode, value); }
    public static bool ScrollReverse { get => Get(Key.ScrollReverse, false); set => Set(Key.ScrollReverse, value); }
    public static bool LegacyArea { get => Get(Key.LegacyArea, false); set => Set(Key.LegacyArea, value); }
    public static DefaultZoom DefaultZoom { get => GetEnum(Key.DefaultZoom, Exposure.DefaultZoom.Fit); set => SetEnum(Key.DefaultZoom, value); }
    public static SaveFormat SaveFormat { get => GetEnum(Key.SaveFormat, Exposure.SaveFormat.Png); set => SetEnum(Key.SaveFormat, value); }
    public static bool DownscaleHiDpi { get => Get(Key.DownscaleHiDpi, false); set => Set(Key.DownscaleHiDpi, value); }
    public static string FileTemplate { get => Get(Key.FileTemplate, FileNaming.DefaultTemplate); set => Set(Key.FileTemplate, value); }
    public static bool UrlAPI { get => Get(Key.UrlAPI, false); set => Set(Key.UrlAPI, value); }
    public static EscAction EscAction { get => GetEnum(Key.EscAction, Exposure.EscAction.Copy); set => SetEnum(Key.EscAction, value); }
    public static bool HideTrayIcon { get => Get(Key.HideTrayIcon, false); set => Set(Key.HideTrayIcon, value); }
    public static bool OcrRemoveBreaks { get => Get(Key.OcrRemoveBreaks, false); set => Set(Key.OcrRemoveBreaks, value); }
    public static bool Snapping { get => Get(Key.Snapping, true); set => Set(Key.Snapping, value); }
    public static bool HandDrawn { get => Get(Key.HandDrawn, false); set => Set(Key.HandDrawn, value); }
    public static int ColorIndex { get => Math.Clamp(Get(Key.ColorIndex, 0), 0, RGBAColor.Palette.Length - 1); set => Set(Key.ColorIndex, value); }
    public static double StrokeWidth { get => Get(Key.StrokeWidth, 4.0); set => Set(Key.StrokeWidth, value); }
    public static ContrastMode ContrastMode { get => GetEnum(Key.ContrastMode, Core.ContrastMode.Wcag); set => SetEnum(Key.ContrastMode, value); }
    public static bool ShowPoints { get => Get(Key.ShowPoints, false); set => Set(Key.ShowPoints, value); }
    public static int RulerSensitivity { get => Get(Key.RulerSensitivity, 8); set => Set(Key.RulerSensitivity, Math.Clamp(value, 0, 64)); }
    public static bool CopyURL { get => Get(Key.CopyURL, true); set => Set(Key.CopyURL, value); }
    public static bool OpenURL { get => Get(Key.OpenURL, false); set => Set(Key.OpenURL, value); }
    public static bool Notify { get => Get(Key.Notify, true); set => Set(Key.Notify, value); }

    public static string? SaveFolder
    {
        get { var f = Get<string?>(Key.SaveFolder, null); return string.IsNullOrEmpty(f) ? null : f; }
        set { if (value == null) Remove(Key.SaveFolder); else Set(Key.SaveFolder, value); }
    }

    public static S3Config S3 { get => Get(Key.S3, new S3Config()); set => Set(Key.S3, value); }

    public static int NextCounter()
    {
        int v = Get(Key.Counter, 1);
        Set(Key.Counter, v + 1);
        return v;
    }

    // Repeat area: a rect in physical pixels, relative to the monitor it was taken on.

    public static void StoreRepeat(IntRect rect, string monitor)
    {
        Set(Key.RepeatRect, new[] { rect.X, rect.Y, rect.Width, rect.Height });
        Set(Key.RepeatMonitor, monitor);
    }

    public static (IntRect rect, string monitor)? RepeatArea
    {
        get
        {
            var r = Get<int[]?>(Key.RepeatRect, null);
            if (r is not { Length: 4 }) return null;
            return (new IntRect(r[0], r[1], r[2], r[3]), Get(Key.RepeatMonitor, ""));
        }
    }
}
