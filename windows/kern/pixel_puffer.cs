namespace Exposure.Core;

/// An 8-bit RGB colour (alpha is ignored by the analysis code: screenshots are opaque).
public readonly record struct RGB8(byte R, byte G, byte B)
{
    /// Largest per-channel difference.
    public int DistanceTo(RGB8 o) => Math.Max(Math.Abs(R - o.R), Math.Max(Math.Abs(G - o.G), Math.Abs(B - o.B)));
    public bool Matches(RGB8 o, int tolerance) => DistanceTo(o) <= tolerance;
    public uint Packed => (uint)R << 16 | (uint)G << 8 | B;
    public static RGB8 FromPacked(uint v) => new((byte)(v >> 16), (byte)(v >> 8), (byte)v);
    public override string ToString() => ColorMath.Hex(this);
}

/// Integer rectangle in image pixels, top-left origin (rows grow downwards).
public readonly record struct IntRect(int X, int Y, int Width, int Height)
{
    public static IntRect From(RectD r)
    {
        var s = r.Standardized;
        int x0 = (int)Math.Round(s.MinX, MidpointRounding.AwayFromZero), y0 = (int)Math.Round(s.MinY, MidpointRounding.AwayFromZero);
        return new IntRect(x0, y0, (int)Math.Round(s.MaxX, MidpointRounding.AwayFromZero) - x0, (int)Math.Round(s.MaxY, MidpointRounding.AwayFromZero) - y0);
    }

    public int MinX => X;
    public int MinY => Y;
    public int MaxX => X + Width;   // exclusive
    public int MaxY => Y + Height;  // exclusive
    public bool IsEmpty => Width <= 0 || Height <= 0;
    public RectD ToRect() => new(X, Y, Width, Height);

    public IntRect Clamped(int w, int h)
    {
        int x0 = Math.Clamp(X, 0, w), y0 = Math.Clamp(Y, 0, h);
        int x1 = Math.Clamp(MaxX, 0, w), y1 = Math.Clamp(MaxY, 0, h);
        return new IntRect(x0, y0, Math.Max(0, x1 - x0), Math.Max(0, y1 - y0));
    }

    public IntRect Inset(int d) => new(X + d, Y + d, Width - 2 * d, Height - 2 * d);
    public override string ToString() => $"({X}, {Y}, {Width} x {Height})";
}

/// RGBA8 bitmap (premultiplied, top-left origin) used by every pixel algorithm in the core.
public sealed class PixelBuffer
{
    public int Width { get; }
    public int Height { get; }
    public byte[] Data;

    public PixelBuffer(int width, int height, RGB8? fill = null)
    {
        Width = width;
        Height = height;
        Data = new byte[width * height * 4];
        Array.Fill(Data, (byte)255);
        if (fill is { } f && f != new RGB8(255, 255, 255)) FillRect(new IntRect(0, 0, width, height), f);
    }

    public PixelBuffer(int width, int height, byte[] rgba)
    {
        Width = width;
        Height = height;
        Data = rgba;
    }

    public PixelBuffer Clone() => new(Width, Height, (byte[])Data.Clone());

    public RGB8 Pixel(int x, int y)
    {
        int i = (y * Width + x) * 4;
        return new RGB8(Data[i], Data[i + 1], Data[i + 2]);
    }

    public void SetPixel(int x, int y, RGB8 c)
    {
        int i = (y * Width + x) * 4;
        Data[i] = c.R; Data[i + 1] = c.G; Data[i + 2] = c.B; Data[i + 3] = 255;
    }

    public bool Contains(int x, int y) => x >= 0 && y >= 0 && x < Width && y < Height;

    public void FillRect(IntRect rect, RGB8 c)
    {
        var r = rect.Clamped(Width, Height);
        for (int y = r.MinY; y < r.MaxY; y++)
            for (int x = r.MinX; x < r.MaxX; x++) SetPixel(x, y, c);
    }

    /// Copies rows [from, to) into a new buffer.
    public PixelBuffer Rows(int from, int to)
    {
        int a = Math.Max(0, from), b = Math.Min(Height, to);
        if (b <= a) return new PixelBuffer(Width, 0);
        var d = new byte[(b - a) * Width * 4];
        Buffer.BlockCopy(Data, a * Width * 4, d, 0, d.Length);
        return new PixelBuffer(Width, b - a, d);
    }

    public PixelBuffer Cropped(IntRect rect)
    {
        var r = rect.Clamped(Width, Height);
        var o = new PixelBuffer(r.Width, r.Height);
        for (int y = 0; y < r.Height; y++)
            Buffer.BlockCopy(Data, ((r.MinY + y) * Width + r.MinX) * 4, o.Data, y * r.Width * 4, r.Width * 4);
        return o;
    }

    /// Stacks buffers of equal width vertically.
    public static PixelBuffer? VStack(IReadOnlyList<PixelBuffer> parts)
    {
        if (parts.Count == 0 || parts.Any(p => p.Width != parts[0].Width)) return null;
        var o = new PixelBuffer(parts[0].Width, parts.Sum(p => p.Height));
        int off = 0;
        foreach (var p in parts) { Buffer.BlockCopy(p.Data, 0, o.Data, off, p.Data.Length); off += p.Data.Length; }
        return o;
    }
}
