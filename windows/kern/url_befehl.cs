namespace Exposure.Core;

/// The `exposure://` automation API (must be enabled in Settings, Advanced).
public enum CaptureMode { Fullscreen, Area, Window, RepeatArea, Scrolling, ScrollingReverse, Delayed, Append, Ocr }

public enum AfterAction { Copy, Save, Edit, Pin, Thumbnail, Upload }

public abstract record URLCommand
{
    public sealed record Show : URLCommand;
    public sealed record Grab(CaptureMode Mode, int? Delay, IReadOnlyList<AfterAction> Then) : URLCommand
    {
        public bool Equals(Grab? o) => o != null && Mode == o.Mode && Delay == o.Delay && Then.SequenceEqual(o.Then);
        public override int GetHashCode() => HashCode.Combine(Mode, Delay, Then.Count);
    }
    public sealed record Ocr : URLCommand;
    public sealed record LoadClipboard : URLCommand;
    public sealed record LoadFile : URLCommand;
    public sealed record Uploads : URLCommand;
    public sealed record Settings : URLCommand;

    public const string Scheme = "exposure";

    public static URLCommand? Parse(string text)
    {
        if (!Uri.TryCreate(text, UriKind.Absolute, out var url) || !url.Scheme.Equals(Scheme, StringComparison.OrdinalIgnoreCase)) return null;
        string host = url.Host.ToLowerInvariant();
        var parts = Uri.UnescapeDataString(url.AbsolutePath).Split('/', StringSplitOptions.RemoveEmptyEntries).Select(p => p.ToLowerInvariant()).ToList();
        var then = new List<AfterAction>();
        foreach (var pair in url.Query.TrimStart('?').Split('&', StringSplitOptions.RemoveEmptyEntries))
        {
            var kv = pair.Split('=', 2);
            if (kv[0] != "then" || kv.Length < 2) continue;
            foreach (var a in Uri.UnescapeDataString(kv[1]).Split(','))
                if (Enum.TryParse<AfterAction>(a.Trim(), true, out var act)) then.Add(act);
            break;
        }
        switch (host)
        {
            case "show": return new Show();
            case "ocr": return new Ocr();
            case "uploads": return new Uploads();
            case "settings": return new Settings();
            case "load":
                return parts.FirstOrDefault() switch { "clipboard" => new LoadClipboard(), "file" => new LoadFile(), _ => null };
            case "grab":
                if (parts.Count == 0) return null;
                var first = parts[0];
                if (first.StartsWith("delayed"))
                {
                    var kv = first.Split('=');
                    int? n = kv.Length > 1 && int.TryParse(kv[1], out var v) ? Math.Clamp(v, 0, 3600) : null;
                    return new Grab(CaptureMode.Delayed, n ?? 3, then);
                }
                return first switch
                {
                    "fullscreen" => new Grab(CaptureMode.Fullscreen, null, then),
                    "area" => new Grab(CaptureMode.Area, null, then),
                    "window" => new Grab(CaptureMode.Window, null, then),
                    "repeat" => new Grab(CaptureMode.RepeatArea, null, then),
                    "append" => new Grab(CaptureMode.Append, null, then),
                    "scrolling" => new Grab(parts.ElementAtOrDefault(1) == "reverse" ? CaptureMode.ScrollingReverse : CaptureMode.Scrolling, null, then),
                    _ => null,
                };
            default: return null;
        }
    }
}
