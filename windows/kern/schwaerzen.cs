namespace Exposure.Core;

/// Destructive hide operations: they change the base pixels so nothing can be recovered from the file.
public static class Redaction
{
    /// Block size used when the user does not pick one: at least 8 px, about a sixth of the height.
    public static int DefaultBlockSize(IntRect rect) => Math.Max(8, Math.Min(rect.Height, rect.Width) / 6);

    /// Pixelates `rect`. Noise is mixed into each block so the mosaic cannot be brute-forced back to text.
    public static void Pixelate(PixelBuffer buf, IntRect rect, int? block = null, ulong seed = 0x5EED)
    {
        var r = rect.Clamped(buf.Width, buf.Height);
        if (r.IsEmpty) return;
        int b = Math.Max(2, block ?? DefaultBlockSize(r));
        var rng = new SeededRandom(seed);
        for (int y = r.MinY; y < r.MaxY; y += b)
        {
            int bh = Math.Min(b, r.MaxY - y);
            for (int x = r.MinX; x < r.MaxX; x += b)
            {
                var cell = new IntRect(x, y, Math.Min(b, r.MaxX - x), bh);
                if (ImageAnalysis.AverageColor(buf, cell) is { } avg)
                {
                    byte J(byte v) => (byte)Math.Clamp(v + (int)(rng.SignedUnit() * 10), 0, 255);
                    buf.FillRect(cell, new RGB8(J(avg.R), J(avg.G), J(avg.B)));
                }
            }
        }
    }

    static RGB8 Lerp(RGB8 a, RGB8 b, double t)
    {
        static byte M(byte x, byte y, double t) => (byte)Math.Round(x * (1 - t) + y * t, MidpointRounding.AwayFromZero);
        return new RGB8(M(a.R, b.R, t), M(a.G, b.G, t), M(a.B, b.B, t));
    }

    /// Removes the content of `rect` by filling it from its surroundings:
    /// uniform border = flat fill; smooth gradient = linear interpolation; otherwise onion-peel inpainting.
    public static void Erase(PixelBuffer buf, IntRect rect, int tolerance = 6)
    {
        var r = rect.Clamped(buf.Width, buf.Height);
        if (r.IsEmpty) return;
        var ring = BorderRing(buf, r);
        if (ring.Count == 0) return;
        if (ring.All(c => c.Matches(ring[0], tolerance)))
        {
            buf.FillRect(r, Mode(ring));
            return;
        }
        bool hasLeft = r.MinX > 0, hasRight = r.MaxX < buf.Width, hasTop = r.MinY > 0, hasBottom = r.MaxY < buf.Height;

        // Error of each interpolation direction, measured on the other pair of borders.
        int? HorizontalError()
        {
            if (!(hasLeft && hasRight && (hasTop || hasBottom))) return null;
            int err = 0;
            foreach (int y in new[] { r.MinY - 1, r.MaxY }.Where(v => v >= 0 && v < buf.Height))
            {
                RGB8 a = buf.Pixel(r.MinX - 1, y), b = buf.Pixel(r.MaxX, y);
                for (int x = r.MinX; x < r.MaxX; x++)
                    err = Math.Max(err, Lerp(a, b, (double)(x - r.MinX + 1) / (r.Width + 1)).DistanceTo(buf.Pixel(x, y)));
            }
            return err;
        }
        int? VerticalError()
        {
            if (!(hasTop && hasBottom && (hasLeft || hasRight))) return null;
            int err = 0;
            foreach (int x in new[] { r.MinX - 1, r.MaxX }.Where(v => v >= 0 && v < buf.Width))
            {
                RGB8 a = buf.Pixel(x, r.MinY - 1), b = buf.Pixel(x, r.MaxY);
                for (int y = r.MinY; y < r.MaxY; y++)
                    err = Math.Max(err, Lerp(a, b, (double)(y - r.MinY + 1) / (r.Height + 1)).DistanceTo(buf.Pixel(x, y)));
            }
            return err;
        }
        int? he = HorizontalError(), ve = VerticalError();
        int smooth = 3 * tolerance;
        if (he is { } h && h <= smooth && h <= (ve ?? int.MaxValue))
        {
            for (int y = r.MinY; y < r.MaxY; y++)
            {
                RGB8 a = buf.Pixel(r.MinX - 1, y), b = buf.Pixel(r.MaxX, y);
                for (int x = r.MinX; x < r.MaxX; x++) buf.SetPixel(x, y, Lerp(a, b, (double)(x - r.MinX + 1) / (r.Width + 1)));
            }
            return;
        }
        if (ve is { } v && v <= smooth)
        {
            for (int x = r.MinX; x < r.MaxX; x++)
            {
                RGB8 a = buf.Pixel(x, r.MinY - 1), b = buf.Pixel(x, r.MaxY);
                for (int y = r.MinY; y < r.MaxY; y++) buf.SetPixel(x, y, Lerp(a, b, (double)(y - r.MinY + 1) / (r.Height + 1)));
            }
            return;
        }
        Inpaint(buf, r);
    }

    /// Fills `rect` with the most frequent colour of its 3-px surrounding (used for "erase text only").
    public static void FillWithSurrounding(PixelBuffer buf, IntRect rect)
    {
        var r = rect.Clamped(buf.Width, buf.Height);
        if (r.IsEmpty) return;
        var ring = new List<RGB8>();
        var outer = r.Inset(-3).Clamped(buf.Width, buf.Height);
        for (int y = outer.MinY; y < outer.MaxY; y++)
            for (int x = outer.MinX; x < outer.MaxX; x++)
                if (!(x >= r.MinX && x < r.MaxX && y >= r.MinY && y < r.MaxY)) ring.Add(buf.Pixel(x, y));
        if (ring.Count == 0) return;
        buf.FillRect(r, Mode(ring));
    }

    /// Telea-like onion peel: each unknown pixel becomes the mean of its known 8-neighbours, outside in.
    static void Inpaint(PixelBuffer buf, IntRect r)
    {
        int w = buf.Width;
        var known = new bool[w * buf.Height];
        Array.Fill(known, true);
        for (int y = r.MinY; y < r.MaxY; y++) for (int x = r.MinX; x < r.MaxX; x++) known[y * w + x] = false;
        bool IsFront(int x, int y)
        {
            for (int dy = -1; dy <= 1; dy++)
                for (int dx = -1; dx <= 1; dx++)
                    if ((dx != 0 || dy != 0) && buf.Contains(x + dx, y + dy) && known[(y + dy) * w + x + dx]) return true;
            return false;
        }
        var frontier = new List<(int, int)>();
        for (int y = r.MinY; y < r.MaxY; y++) for (int x = r.MinX; x < r.MaxX; x++) if (IsFront(x, y)) frontier.Add((x, y));
        int remaining = r.Width * r.Height;
        while (frontier.Count > 0 && remaining > 0)
        {
            var fills = new List<(int x, int y, RGB8 c)>();
            foreach (var (x, y) in frontier)
            {
                if (known[y * w + x]) continue;
                int sr = 0, sg = 0, sb = 0, n = 0;
                for (int dy = -1; dy <= 1; dy++)
                    for (int dx = -1; dx <= 1; dx++)
                        if (buf.Contains(x + dx, y + dy) && known[(y + dy) * w + x + dx])
                        {
                            var c = buf.Pixel(x + dx, y + dy);
                            sr += c.R; sg += c.G; sb += c.B; n++;
                        }
                if (n > 0) fills.Add((x, y, new RGB8((byte)(sr / n), (byte)(sg / n), (byte)(sb / n))));
            }
            var next = new List<(int, int)>();
            foreach (var (x, y, c) in fills)
            {
                if (known[y * w + x]) continue;
                buf.SetPixel(x, y, c);
                known[y * w + x] = true;
                remaining--;
            }
            foreach (var (x, y, _) in fills)
                for (int dy = -1; dy <= 1; dy++)
                    for (int dx = -1; dx <= 1; dx++)
                        if (buf.Contains(x + dx, y + dy) && !known[(y + dy) * w + x + dx]) next.Add((x + dx, y + dy));
            frontier = next;
        }
    }

    static List<RGB8> BorderRing(PixelBuffer buf, IntRect r)
    {
        var o = new List<RGB8>();
        for (int x = r.MinX - 1; x <= r.MaxX; x++)
        {
            if (buf.Contains(x, r.MinY - 1)) o.Add(buf.Pixel(x, r.MinY - 1));
            if (buf.Contains(x, r.MaxY)) o.Add(buf.Pixel(x, r.MaxY));
        }
        for (int y = r.MinY; y < r.MaxY; y++)
        {
            if (buf.Contains(r.MinX - 1, y)) o.Add(buf.Pixel(r.MinX - 1, y));
            if (buf.Contains(r.MaxX, y)) o.Add(buf.Pixel(r.MaxX, y));
        }
        return o;
    }

    static RGB8 Mode(List<RGB8> colors) =>
        colors.GroupBy(c => c).MaxBy(g => g.Count())!.Key;
}
