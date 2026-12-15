using System.Globalization;

namespace Exposure.Core;

/// File names like `EXP-20220718-fna`: date plus an alphabetic time code that sorts correctly by name.
public static class FileNaming
{
    public const string DefaultTemplate = "EXP-{date}-{timecode}";
    public static readonly string[] Tokens = ["{date}", "{time}", "{timecode}", "{app}", "{window}", "{mode}", "{counter}", "{width}", "{height}"];

    /// Seconds of the day (0 to 86 399) as three base-26 letters (26^3 = 17 576, so 5-second resolution).
    /// Fixed length, so lexical order equals chronological order within a day.
    public static string Timecode(DateTime local)
    {
        int seconds = local.Hour * 3600 + local.Minute * 60 + local.Second;
        int v = seconds * 17_576 / 86_400;
        var chars = new char[3];
        for (int i = 2; i >= 0; i--) { chars[i] = (char)('a' + v % 26); v /= 26; }
        return new string(chars);
    }

    public sealed class Context
    {
        /// Local wall-clock time of the capture.
        public DateTime Date = DateTime.Now;
        public string App = "";
        public string Window = "";
        public string Mode = "area";
        public int Counter = 1;
        public int Width;
        public int Height;
    }

    public static string Name(string template, Context c)
    {
        var inv = CultureInfo.InvariantCulture;
        var values = new Dictionary<string, string>
        {
            ["{date}"] = c.Date.ToString("yyyyMMdd", inv),
            ["{time}"] = c.Date.ToString("HHmmss", inv),
            ["{timecode}"] = Timecode(c.Date),
            ["{app}"] = c.App,
            ["{window}"] = c.Window,
            ["{mode}"] = c.Mode,
            ["{counter}"] = c.Counter.ToString(inv),
            ["{width}"] = c.Width.ToString(inv),
            ["{height}"] = c.Height.ToString(inv),
        };
        var s = template;
        foreach (var (k, v) in values) s = s.Replace(k, v);
        var sb = new System.Text.StringBuilder();
        foreach (var ch in s) sb.Append("/:\\?%*|\"<>".Contains(ch) || char.IsControl(ch) ? '-' : ch);
        s = sb.ToString().Trim().TrimEnd('.');
        return s.Length == 0 ? "Exposure" : s;
    }
}
