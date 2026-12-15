namespace Exposure.Core;

/// Luminance rows of a frame, horizontally downsampled by 4 (vertical resolution stays exact: dy must be pixel-accurate).
public sealed class GrayFrame
{
    public int Width { get; }
    public int Height { get; }
    public float[] Values { get; }   // width * height
    readonly float[][] signatures;   // per-row horizontal profile (16 bins)

    public GrayFrame(PixelBuffer buf, int downsample = 4)
    {
        int w = Math.Max(1, buf.Width / downsample);
        Width = w;
        Height = buf.Height;
        var v = new float[w * buf.Height];
        for (int y = 0; y < buf.Height; y++)
            for (int gx = 0; gx < w; gx++)
            {
                float s = 0;
                for (int k = 0; k < downsample; k++)
                {
                    int x = Math.Min(buf.Width - 1, gx * downsample + k);
                    int i = (y * buf.Width + x) * 4;
                    s += 0.299f * buf.Data[i] + 0.587f * buf.Data[i + 1] + 0.114f * buf.Data[i + 2];
                }
                v[y * w + gx] = s / downsample;
            }
        Values = v;
        const int bins = 16;
        signatures = new float[buf.Height][];
        for (int y = 0; y < buf.Height; y++)
        {
            var sig = new float[bins];
            for (int b = 0; b < bins; b++)
            {
                int a = b * w / bins, e = Math.Max(a + 1, (b + 1) * w / bins);
                float s = 0;
                int end = Math.Min(e, w);
                for (int x = a; x < end; x++) s += v[y * w + x];
                sig[b] = s / Math.Max(1, end - a);
            }
            signatures[y] = sig;
        }
    }

    internal float RowDiff(int y, GrayFrame other, int oy)
    {
        float s = 0;
        int a = y * Width, b = oy * other.Width;
        for (int x = 0; x < Width; x++) s += Math.Abs(Values[a + x] - other.Values[b + x]);
        return s / Width;
    }

    internal float SigDiff(int y, GrayFrame other, int oy)
    {
        float s = 0;
        var p = signatures[y];
        var q = other.signatures[oy];
        for (int i = 0; i < p.Length; i++) s += Math.Abs(p[i] - q[i]);
        return s / p.Length;
    }

    /// Horizontal detail in row `y` (rows without detail match anything and carry no evidence).
    internal float RowDetail(int y)
    {
        float s = 0;
        int a = y * Width;
        for (int x = 1; x < Width; x++) s += Math.Abs(Values[a + x] - Values[a + x - 1]);
        return s / Math.Max(1, Width - 1);
    }
}

public readonly record struct StitchOffset(int Dy, int StaticTop, int StaticBottom, float Score, bool Ambiguous);

public static class Stitcher
{
    const float IdenticalRow = 0.5f;

    /// Finds how far the content of `next` moved up compared with `prev`:
    /// `next` row r shows what `prev` showed at row r + dy (inside the non-static content band).
    /// `expected` is the distance actually scrolled; it breaks ties for repetitive content like tables.
    public static StitchOffset? FindOffset(GrayFrame prev, GrayFrame next, int? expected = null, double minOverlapFraction = 0.12)
    {
        if (prev.Width != next.Width || prev.Height != next.Height || prev.Height <= 8) return null;
        int h = prev.Height;
        int top = 0;
        while (top < h && prev.RowDiff(top, next, top) < IdenticalRow) top++;
        if (top == h) return new StitchOffset(0, 0, 0, 0, false);
        int bottom = 0;
        while (bottom < h - top && prev.RowDiff(h - 1 - bottom, next, h - 1 - bottom) < IdenticalRow) bottom++;
        // A plain band at the edge looks static even when it scrolls; cap sticky zones at 30 %.
        top = Math.Min(top, (int)(h * 0.3));
        bottom = Math.Min(bottom, (int)(h * 0.3));

        int c0 = top, c1 = h - bottom;  // content band [c0, c1)
        int band = c1 - c0;
        int minOverlap = Math.Max(4, (int)(band * minOverlapFraction));
        if (band <= minOverlap + 1) return null;

        var detail = new float[h];
        for (int i = 0; i < h; i++) detail[i] = next.RowDetail(i);

        // Coarse pass on row signatures.
        var coarse = new List<(int dy, float score)>();
        for (int dy = 1; dy <= band - minOverlap; dy++)
        {
            float s = 0, wsum = 0;
            int stride = Math.Max(1, (band - dy) / 160);
            for (int r = c0; r + dy < c1; r += stride)
            {
                float w = 0.2f + Math.Min(detail[r], 8);
                s += next.SigDiff(r, prev, r + dy) * w;
                wsum += w;
            }
            coarse.Add((dy, s / Math.Max(wsum, 1e-3f)));
        }
        coarse.Sort((a, b) => a.score.CompareTo(b.score));

        // Refine the best candidates with full-row SAD.
        float Sad(int dy)
        {
            float s = 0, wsum = 0;
            for (int r = c0; r < c1 - dy; r++)
            {
                float w = 0.2f + Math.Min(detail[r], 8);
                s += next.RowDiff(r, prev, r + dy) * w;
                wsum += w;
            }
            return s / Math.Max(wsum, 1e-3f);
        }
        var refined = coarse.Take(5).Select(c => (c.dy, score: Sad(c.dy))).ToList();
        if (expected is { } e && e > 0 && e <= band - minOverlap && !refined.Any(x => x.dy == e)) refined.Add((e, Sad(e)));
        refined.Sort((a, b) => a.score.CompareTo(b.score));
        if (refined.Count == 0) return null;
        var best = refined[0];
        bool ambiguous = false;
        if (refined.Count > 1)
        {
            ambiguous = refined[1].score - best.score < 0.5f;
            if (ambiguous && expected is { } ex)
            {
                var b0 = best;
                best = refined.Where(x => x.score - b0.score < 0.5f).MinBy(x => Math.Abs(x.dy - ex));
            }
        }
        return new StitchOffset(best.dy, top, bottom, best.score, ambiguous);
    }
}

/// Accumulates scroll frames into one tall image as strips (no reallocation per step).
public sealed class StitchAccumulator
{
    public enum Direction { Down, Up }
    public Direction Dir { get; }
    readonly List<PixelBuffer> strips = [];
    PixelBuffer header = new(0, 0), footer = new(0, 0);
    PixelBuffer? lastFrame;
    int staticTop, staticBottom;
    public int Height { get; private set; }
    public int MaxHeight { get; }

    public StitchAccumulator(Direction direction = Direction.Down, int maxHeight = 400_000)
    {
        Dir = direction;
        MaxHeight = maxHeight;
    }

    public bool ReachedLimit => Height >= MaxHeight;

    public void Start(PixelBuffer frame)
    {
        lastFrame = frame;
        strips.Clear();
        strips.Add(frame);
        Height = frame.Height;
    }

    /// Adds `frame`, given the offset found against the previous frame.
    /// For Up, the offset must be computed with the roles swapped (FindOffset(prev: frame, next: previous)).
    public void Append(PixelBuffer frame, StitchOffset offset)
    {
        if (lastFrame is not { } last || offset.Dy <= 0) return;
        if (strips.Count == 1 && header.Height == 0 && footer.Height == 0)
        {
            // First pair: split the first frame into sticky header, body and footer.
            staticTop = offset.StaticTop;
            staticBottom = offset.StaticBottom;
            header = last.Rows(0, staticTop);
            footer = last.Rows(last.Height - staticBottom, last.Height);
            strips[0] = last.Rows(staticTop, last.Height - staticBottom);
        }
        int h = frame.Height;
        int band0 = staticTop, band1 = h - staticBottom;
        int dy = Math.Min(offset.Dy, band1 - band0);
        if (Dir == Direction.Down)
        {
            strips.Add(frame.Rows(band1 - dy, band1));
            footer = frame.Rows(band1, h);
        }
        else
        {
            strips.Insert(0, frame.Rows(band0, band0 + dy));
            header = frame.Rows(0, band0);
        }
        Height += dy;
        lastFrame = frame;
    }

    public PixelBuffer? Assemble()
    {
        var parts = new List<PixelBuffer>();
        if (header.Height > 0) parts.Add(header);
        parts.AddRange(strips.Where(s => s.Height > 0));
        if (footer.Height > 0) parts.Add(footer);
        var o = PixelBuffer.VStack(parts);
        if (o != null && o.Height > MaxHeight) o = o.Rows(0, MaxHeight);
        return o;
    }
}
