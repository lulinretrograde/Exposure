namespace Exposure.Core;

public enum Edge { Top, Bottom, Left, Right }
public enum Axis { Vertical, Horizontal }

/// Selection snapping, object picking, ruler and pipette. All coordinates are image pixels, top-left origin.
public static class ImageAnalysis
{
    public const int DefaultTolerance = 6;

    // Auto-adjust (A)

    /// Snaps every edge of `rect` to content. The background is the dominant colour of the selection's
    /// 1-px border, fixed for the whole operation: edges lying on background shrink inwards onto the
    /// content; edges that cut through content grow outwards until they reach a background line.
    public static IntRect AutoAdjust(PixelBuffer buf, IntRect rect, int tolerance = DefaultTolerance)
    {
        var r = rect.Clamped(buf.Width, buf.Height);
        if (r.Width <= 1 || r.Height <= 1 || IsUniform(buf, r, tolerance) || BorderBackground(buf, r) is not { } bg) return r;
        for (int i = 0; i < 4; i++)
        {
            var before = r;
            foreach (var e in Enum.GetValues<Edge>()) r = AdjustEdge(buf, r, e, tolerance, bg);
            if (r == before) break;
        }
        return r;
    }

    /// Adjusts one edge only (click on a single marquee edge).
    public static IntRect AdjustEdge(PixelBuffer buf, IntRect rect, Edge edge, int tolerance = DefaultTolerance, RGB8? background = null)
    {
        var r = rect.Clamped(buf.Width, buf.Height);
        if (r.Width <= 0 || r.Height <= 0) return r;
        var bgOpt = background ?? BorderBackground(buf, r);
        if (bgOpt is not { } bg) return r;
        var span = r;
        bool IsBackground(int pos) => LineMatches(buf, pos, edge, span, bg, tolerance);

        int edgeLine = edge switch
        {
            Edge.Top => r.MinY,
            Edge.Bottom => r.MaxY - 1,
            Edge.Left => r.MinX,
            _ => r.MaxX - 1,
        };
        int inward = edge is Edge.Top or Edge.Left ? 1 : -1;
        bool vertical = edge is Edge.Top or Edge.Bottom;

        if (IsBackground(edgeLine))
        {
            // Shrink: walk inwards while lines stay background.
            int p = edgeLine;
            int limit = vertical ? r.Height : r.Width;
            int steps = 0;
            while (steps < limit - 1 && IsBackground(p + inward)) { p += inward; steps++; }
            if (steps == limit - 1) return r;  // all background
            Set(ref r, edge, p + inward);
        }
        else
        {
            // Grow: walk outwards until a background line (or the image border).
            int p = edgeLine - inward;
            int maxPos = vertical ? buf.Height : buf.Width;
            while (p >= 0 && p < maxPos && !IsBackground(p)) p -= inward;
            Set(ref r, edge, Math.Clamp(p + inward, 0, maxPos - 1));
        }
        return r;
    }

    /// Most frequent colour on the 1-px border of `r`.
    static RGB8? BorderBackground(PixelBuffer buf, IntRect r)
    {
        if (r.IsEmpty) return null;
        var counts = new Dictionary<RGB8, int>();
        void Add(RGB8 c) => counts[c] = counts.GetValueOrDefault(c) + 1;
        for (int x = r.MinX; x < r.MaxX; x++) { Add(buf.Pixel(x, r.MinY)); Add(buf.Pixel(x, r.MaxY - 1)); }
        for (int y = r.MinY; y < r.MaxY; y++) { Add(buf.Pixel(r.MinX, y)); Add(buf.Pixel(r.MaxX - 1, y)); }
        return counts.MaxBy(kv => kv.Value).Key;
    }

    /// True if every pixel of row/column `pos` inside `span` matches `color`.
    static bool LineMatches(PixelBuffer buf, int pos, Edge edge, IntRect span, RGB8 color, int tolerance)
    {
        if (edge is Edge.Top or Edge.Bottom)
        {
            if (pos < 0 || pos >= buf.Height) return false;
            for (int x = span.MinX; x < span.MaxX; x++) if (!buf.Pixel(x, pos).Matches(color, tolerance)) return false;
        }
        else
        {
            if (pos < 0 || pos >= buf.Width) return false;
            for (int y = span.MinY; y < span.MaxY; y++) if (!buf.Pixel(pos, y).Matches(color, tolerance)) return false;
        }
        return true;
    }

    /// Sets the first (top/left) or last (bottom/right) content line of `r`.
    static void Set(ref IntRect r, Edge edge, int line)
    {
        r = edge switch
        {
            Edge.Top => new IntRect(r.X, line, r.Width, r.MaxY - line),
            Edge.Bottom => r with { Height = line - r.Y + 1 },
            Edge.Left => new IntRect(line, r.Y, r.MaxX - line, r.Height),
            _ => r with { Width = line - r.X + 1 },
        };
    }

    public static bool IsUniform(PixelBuffer buf, IntRect r, int tolerance)
    {
        var rr = r.Clamped(buf.Width, buf.Height);
        if (rr.IsEmpty) return true;
        var first = buf.Pixel(rr.MinX, rr.MinY);
        for (int y = rr.MinY; y < rr.MaxY; y++)
            for (int x = rr.MinX; x < rr.MaxX; x++)
                if (!buf.Pixel(x, y).Matches(first, tolerance)) return false;
        return true;
    }

    /// Grows `rect` by `padding` on all sides, clamped to the image.
    public static IntRect Pad(IntRect rect, int padding, int width, int height) => rect.Inset(-padding).Clamped(width, height);

    /// "Smart select": snaps to content, then gives all four sides the same margin (the largest of
    /// the original margins), so the subject sits centred.
    public static IntRect Balanced(PixelBuffer buf, IntRect rect, int tolerance = DefaultTolerance)
    {
        var r = rect.Clamped(buf.Width, buf.Height);
        var content = AutoAdjust(buf, r, tolerance);
        int margin = new[] { content.MinX - r.MinX, content.MinY - r.MinY, r.MaxX - content.MaxX, r.MaxY - content.MaxY, 0 }.Max();
        return Pad(content, margin, buf.Width, buf.Height);
    }

    // Object pick (Ctrl+click)

    /// Flood-fills from (x, y) across similar colours and returns the bounding box of the region.
    public static IntRect? ObjectBounds(PixelBuffer buf, int x, int y, int tolerance = DefaultTolerance, int maxPixels = 25_000_000)
    {
        if (!buf.Contains(x, y)) return null;
        var seed = buf.Pixel(x, y);
        var visited = new bool[buf.Width * buf.Height];
        var stack = new Stack<(int, int)>();
        stack.Push((x, y));
        visited[y * buf.Width + x] = true;
        int minX = x, maxX = x, minY = y, maxY = y, count = 0;
        Span<(int, int)> n = stackalloc (int, int)[4];
        while (stack.Count > 0)
        {
            var (px, py) = stack.Pop();
            if (++count > maxPixels) break;
            minX = Math.Min(minX, px); maxX = Math.Max(maxX, px); minY = Math.Min(minY, py); maxY = Math.Max(maxY, py);
            n[0] = (px + 1, py); n[1] = (px - 1, py); n[2] = (px, py + 1); n[3] = (px, py - 1);
            foreach (var (nx, ny) in n)
            {
                if (!buf.Contains(nx, ny)) continue;
                int i = ny * buf.Width + nx;
                if (!visited[i] && buf.Pixel(nx, ny).Matches(seed, tolerance)) { visited[i] = true; stack.Push((nx, ny)); }
            }
        }
        return new IntRect(minX, minY, maxX - minX + 1, maxY - minY + 1);
    }

    // Ruler (1 / 2)

    public readonly record struct Measurement(int Start, int End)
    {
        public int Length => End - Start;
    }

    /// Measures from the cursor to the nearest colour edge in both directions along `axis`.
    /// `outer` keeps walking past the first edge to the next one (outer dimension).
    public static Measurement? Measure(PixelBuffer buf, int x, int y, Axis axis, int threshold, bool outer = false)
    {
        if (!buf.Contains(x, y)) return null;
        int len = axis == Axis.Vertical ? buf.Height : buf.Width;
        int pos = axis == Axis.Vertical ? y : x;
        RGB8 Px(int p) => axis == Axis.Vertical ? buf.Pixel(x, p) : buf.Pixel(p, y);
        int Walk(int p0, int dir)
        {
            var b = Px(p0);
            int p = p0;
            while (p + dir >= 0 && p + dir < len && Px(p + dir).Matches(b, threshold)) p += dir;
            return p;
        }
        int lo = Walk(pos, -1), hi = Walk(pos, 1);
        if (outer)
        {
            if (lo > 0) lo = Walk(lo - 1, -1);
            if (hi < len - 1) hi = Walk(hi + 1, 1);
        }
        return new Measurement(lo, hi + 1);
    }

    // Pipette

    /// The darkest pixel in a (2r+1)^2 window: the text colour under antialiased glyphs.
    public static RGB8? DarkestNear(PixelBuffer buf, int x, int y, int radius = 4)
    {
        if (!buf.Contains(x, y)) return null;
        var best = buf.Pixel(x, y);
        double bestL = ColorMath.RelativeLuminance(best);
        for (int yy = Math.Max(0, y - radius); yy <= Math.Min(buf.Height - 1, y + radius); yy++)
            for (int xx = Math.Max(0, x - radius); xx <= Math.Min(buf.Width - 1, x + radius); xx++)
            {
                var c = buf.Pixel(xx, yy);
                double l = ColorMath.RelativeLuminance(c);
                if (l < bestL) { best = c; bestL = l; }
            }
        return best;
    }

    static readonly double[] Lut = Enumerable.Range(0, 256).Select(i => ColorMath.SrgbToLinear(i / 255.0)).ToArray();

    /// Average colour of `rect`, averaged in linear light.
    public static RGB8? AverageColor(PixelBuffer buf, IntRect rect)
    {
        var r = rect.Clamped(buf.Width, buf.Height);
        if (r.IsEmpty) return null;
        double sr = 0, sg = 0, sb = 0;
        for (int y = r.MinY; y < r.MaxY; y++)
            for (int x = r.MinX; x < r.MaxX; x++)
            {
                var c = buf.Pixel(x, y);
                sr += Lut[c.R]; sg += Lut[c.G]; sb += Lut[c.B];
            }
        double n = (double)r.Width * r.Height;
        byte Back(double v) => (byte)Math.Round(ColorMath.LinearToSrgb(v / n) * 255, MidpointRounding.AwayFromZero);
        return new RGB8(Back(sr), Back(sg), Back(sb));
    }

    /// Most frequent colour in `rect` (sampled for large rects).
    public static RGB8? DominantColor(PixelBuffer buf, IntRect rect)
    {
        var r = rect.Clamped(buf.Width, buf.Height);
        if (r.IsEmpty) return null;
        int step = Math.Max(1, (int)Math.Sqrt((double)r.Width * r.Height / 250_000));
        var counts = new Dictionary<uint, int>();
        for (int y = r.MinY; y < r.MaxY; y += step)
            for (int x = r.MinX; x < r.MaxX; x += step)
            {
                uint k = buf.Pixel(x, y).Packed;
                counts[k] = counts.GetValueOrDefault(k) + 1;
            }
        return counts.Count == 0 ? null : RGB8.FromPacked(counts.MaxBy(kv => kv.Value).Key);
    }

    /// Text/background pair used for the contrast readout over the marquee: background = dominant colour,
    /// text = the colour that differs most from it in luminance.
    public static (RGB8 text, RGB8 background)? ContrastPair(PixelBuffer buf, IntRect rect)
    {
        var r = rect.Clamped(buf.Width, buf.Height);
        if (DominantColor(buf, r) is not { } bg) return null;
        double bgL = ColorMath.RelativeLuminance(bg);
        int step = Math.Max(1, (int)Math.Sqrt((double)r.Width * r.Height / 250_000));
        var best = bg;
        double bestD = 0;
        for (int y = r.MinY; y < r.MaxY; y += step)
            for (int x = r.MinX; x < r.MaxX; x += step)
            {
                var c = buf.Pixel(x, y);
                double d = Math.Abs(ColorMath.RelativeLuminance(c) - bgL);
                if (d > bestD) { best = c; bestD = d; }
            }
        return bestD == 0 ? null : (best, bg);
    }
}
