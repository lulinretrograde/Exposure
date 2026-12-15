namespace Exposure.Core;

/// One recognised text fragment; `Box` is in image pixels, top-left origin.
public readonly record struct TextFragment(string Text, RectD Box);

/// Turns OCR fragments into text with lines, indentation and paragraphs preserved.
public static class TextLayout
{
    public static string Compose(IEnumerable<TextFragment> fragments)
    {
        var frags = fragments.Where(f => f.Text.Length > 0).ToList();
        if (frags.Count == 0) return "";

        // 1. Group into lines: sorted by vertical centre, boxes whose heights overlap form one line.
        var lines = new List<List<TextFragment>>();
        foreach (var f in frags.OrderBy(f => f.Box.MidY))
        {
            if (lines.Count > 0)
            {
                var r = lines[^1][0];
                double overlap = Math.Min(r.Box.MaxY, f.Box.MaxY) - Math.Max(r.Box.MinY, f.Box.MinY);
                if (overlap > 0.5 * Math.Min(r.Box.Height, f.Box.Height)) { lines[^1].Add(f); continue; }
            }
            lines.Add([f]);
        }
        lines = lines.Select(l => l.OrderBy(f => f.Box.MinX).ToList()).ToList();

        // Average character width across everything.
        int totalChars = frags.Sum(f => f.Text.Length);
        double charWidth = Math.Max(1, frags.Sum(f => f.Box.Width) / Math.Max(1, totalChars));
        double left = frags.Min(f => f.Box.MinX);

        // Median line pitch for paragraph detection.
        var tops = lines.Select(l => l.Min(f => f.Box.MinY)).ToList();
        var pitches = tops.Skip(1).Zip(tops, (a, b) => a - b).OrderBy(x => x).ToList();
        double medianPitch = pitches.Count == 0 ? 0 : pitches[(pitches.Count - 1) / 2];

        var o = new List<string>();
        for (int i = 0; i < lines.Count; i++)
        {
            var line = lines[i];
            if (i > 0 && medianPitch > 0 && tops[i] - tops[i - 1] > medianPitch * 1.6) o.Add("");
            var s = new string(' ', Math.Max(0, (int)Math.Round((line[0].Box.MinX - left) / charWidth, MidpointRounding.AwayFromZero)));
            for (int j = 0; j < line.Count; j++)
            {
                if (j > 0)
                {
                    double gap = line[j].Box.MinX - line[j - 1].Box.MaxX;
                    s += new string(' ', Math.Max(1, (int)Math.Round(gap / charWidth, MidpointRounding.AwayFromZero)));
                }
                s += line[j].Text;
            }
            o.Add(s);
        }
        return string.Join("\n", o);
    }

    /// Joins lines within paragraphs (blank lines separate paragraphs) and repairs hyphenation.
    public static string RemoveLineBreaks(string text)
    {
        var paragraphs = new List<List<string>>();
        var cur = new List<string>();
        foreach (var raw in text.Replace("\r\n", "\n").Split('\n'))
        {
            if (raw.Trim().Length == 0)
            {
                if (cur.Count > 0) { paragraphs.Add(cur); cur = []; }
                continue;
            }
            cur.Add(raw);
        }
        if (cur.Count > 0) paragraphs.Add(cur);
        return string.Join("\n\n", paragraphs.Select(lines =>
        {
            var s = "";
            foreach (var raw in lines)
            {
                var line = raw.Trim();
                if (s.Length == 0) { s = line; continue; }
                if (s.EndsWith('-') && char.IsLower(line[0])) s = s[..^1] + line;
                else s += " " + line;
            }
            return s;
        }));
    }
}
