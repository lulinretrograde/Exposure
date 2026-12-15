namespace Exposure.Core;

/// Point in image pixels (y down).
public readonly record struct PointD(double X, double Y)
{
    public static readonly PointD Zero = new(0, 0);
    public PointD Apply(Affine t) => new(t.A * X + t.C * Y + t.Tx, t.B * X + t.D * Y + t.Ty);
    public double DistanceTo(PointD o) => Math.Sqrt((X - o.X) * (X - o.X) + (Y - o.Y) * (Y - o.Y));
}

/// Rectangle with the CoreGraphics semantics the shared code relies on: a null rect for "nothing",
/// union with null is the other rect, an inset past zero size becomes null.
public readonly record struct RectD(double X, double Y, double Width, double Height)
{
    public static readonly RectD Null = new(double.PositiveInfinity, double.PositiveInfinity, 0, 0);
    public static readonly RectD Empty = new(0, 0, 0, 0);

    public bool IsNull => double.IsPositiveInfinity(X) || double.IsPositiveInfinity(Y);
    public bool IsEmpty => IsNull || Width <= 0 || Height <= 0;
    public double MinX => X;
    public double MinY => Y;
    public double MaxX => X + Width;
    public double MaxY => Y + Height;
    public double MidX => X + Width / 2;
    public double MidY => Y + Height / 2;
    public PointD Origin => new(X, Y);
    public PointD Center => new(MidX, MidY);

    // The generated record printer would walk computed RectD properties forever.
    public override string ToString() => IsNull ? "null" : $"({X}, {Y}, {Width} x {Height})";

    public static RectD FromPoints(PointD a, PointD b) =>
        new(Math.Min(a.X, b.X), Math.Min(a.Y, b.Y), Math.Abs(a.X - b.X), Math.Abs(a.Y - b.Y));

    public RectD Standardized => new(Math.Min(X, X + Width), Math.Min(Y, Y + Height), Math.Abs(Width), Math.Abs(Height));

    public bool Contains(PointD p) => !IsNull && p.X >= MinX && p.X < MaxX && p.Y >= MinY && p.Y < MaxY;

    public bool Intersects(RectD o) => !IsNull && !o.IsNull && MinX < o.MaxX && o.MinX < MaxX && MinY < o.MaxY && o.MinY < MaxY;

    public RectD Inset(double dx, double dy)
    {
        if (IsNull) return Null;
        var r = new RectD(X + dx, Y + dy, Width - 2 * dx, Height - 2 * dy);
        return r.Width < 0 || r.Height < 0 ? Null : r;
    }

    public RectD Offset(double dx, double dy) => IsNull ? Null : new(X + dx, Y + dy, Width, Height);

    public RectD Union(RectD o)
    {
        if (IsNull) return o;
        if (o.IsNull) return this;
        double x0 = Math.Min(MinX, o.MinX), y0 = Math.Min(MinY, o.MinY);
        return new(x0, y0, Math.Max(MaxX, o.MaxX) - x0, Math.Max(MaxY, o.MaxY) - y0);
    }

    public RectD Union(PointD p) => Union(new RectD(p.X, p.Y, 0, 0));

    public RectD Intersection(RectD o)
    {
        if (IsNull || o.IsNull) return Null;
        double x0 = Math.Max(MinX, o.MinX), y0 = Math.Max(MinY, o.MinY);
        double x1 = Math.Min(MaxX, o.MaxX), y1 = Math.Min(MaxY, o.MaxY);
        return x1 < x0 || y1 < y0 ? Null : new(x0, y0, x1 - x0, y1 - y0);
    }

    public RectD Integral
    {
        get
        {
            if (IsNull) return Null;
            double x0 = Math.Floor(MinX), y0 = Math.Floor(MinY);
            return new(x0, y0, Math.Ceiling(MaxX) - x0, Math.Ceiling(MaxY) - y0);
        }
    }

    /// Bounding box of the transformed corners.
    public RectD Apply(Affine t)
    {
        if (IsNull) return Null;
        var r = Null;
        foreach (var p in new[] { new PointD(MinX, MinY), new PointD(MaxX, MinY), new PointD(MaxX, MaxY), new PointD(MinX, MaxY) })
            r = r.Union(p.Apply(t));
        return r;
    }
}

/// 2D affine transform, same layout as CGAffineTransform: x' = a x + c y + tx, y' = b x + d y + ty.
public readonly record struct Affine(double A, double B, double C, double D, double Tx, double Ty)
{
    public static readonly Affine Identity = new(1, 0, 0, 1, 0, 0);
    public static Affine Translation(double x, double y) => new(1, 0, 0, 1, x, y);
    public static Affine Scale(double x, double y) => new(x, 0, 0, y, 0, 0);
}

public readonly record struct CubicSegment(PointD P0, PointD C1, PointD C2, PointD P3);

public static class Geometry
{
    public static double Distance(PointD p, PointD a, PointD b)
    {
        double dx = b.X - a.X, dy = b.Y - a.Y;
        double len2 = dx * dx + dy * dy;
        if (len2 <= 0) return p.DistanceTo(a);
        double t = Math.Max(0, Math.Min(1, ((p.X - a.X) * dx + (p.Y - a.Y) * dy) / len2));
        return p.DistanceTo(new PointD(a.X + t * dx, a.Y + t * dy));
    }

    public static List<PointD> QuadSamples(PointD a, PointD c, PointD b, int count)
    {
        var o = new List<PointD>(count + 1);
        for (int i = 0; i <= count; i++)
        {
            double t = (double)i / count, u = 1 - t;
            o.Add(new PointD(u * u * a.X + 2 * u * t * c.X + t * t * b.X, u * u * a.Y + 2 * u * t * c.Y + t * t * b.Y));
        }
        return o;
    }

    /// Quadratic control point such that the curve passes through `mid` at t = 0.5 (the dragged bend handle).
    public static PointD QuadControl(PointD mid, PointD a, PointD b) =>
        new(2 * mid.X - (a.X + b.X) / 2, 2 * mid.Y - (a.Y + b.Y) / 2);

    /// Ramer-Douglas-Peucker simplification.
    public static List<PointD> Simplify(IReadOnlyList<PointD> pts, double epsilon)
    {
        if (pts.Count <= 2) return pts.ToList();
        double maxD = 0;
        int idx = 0;
        for (int i = 1; i < pts.Count - 1; i++)
        {
            double d = Distance(pts[i], pts[0], pts[^1]);
            if (d > maxD) { maxD = d; idx = i; }
        }
        if (maxD > epsilon)
        {
            var left = Simplify(pts.Take(idx + 1).ToList(), epsilon);
            var right = Simplify(pts.Skip(idx).ToList(), epsilon);
            left.RemoveAt(left.Count - 1);
            left.AddRange(right);
            return left;
        }
        return [pts[0], pts[^1]];
    }

    /// Catmull-Rom spline through `pts` as cubic Bezier segments.
    public static List<CubicSegment> CatmullRom(IReadOnlyList<PointD> pts, double tension = 0.5)
    {
        var o = new List<CubicSegment>();
        if (pts.Count < 2) return o;
        double k = tension / 3;
        for (int i = 0; i < pts.Count - 1; i++)
        {
            PointD p0 = pts[Math.Max(0, i - 1)], p1 = pts[i], p2 = pts[i + 1], p3 = pts[Math.Min(pts.Count - 1, i + 2)];
            var c1 = new PointD(p1.X + (p2.X - p0.X) * k, p1.Y + (p2.Y - p0.Y) * k);
            var c2 = new PointD(p2.X - (p3.X - p1.X) * k, p2.Y - (p3.Y - p1.Y) * k);
            o.Add(new CubicSegment(p1, c1, c2, p2));
        }
        return o;
    }

    /// Snaps the direction from `a` to `b` to the nearest 45 degrees.
    public static PointD Snap45(PointD a, PointD b)
    {
        double dx = b.X - a.X, dy = b.Y - a.Y;
        double len = Math.Sqrt(dx * dx + dy * dy);
        double ang = Math.Round(Math.Atan2(dy, dx) / (Math.PI / 4)) * (Math.PI / 4);
        return new PointD(a.X + Math.Cos(ang) * len, a.Y + Math.Sin(ang) * len);
    }
}

/// Deterministic RNG (SplitMix64) so hand-drawn shapes and pixelation noise are reproducible.
public struct SeededRandom
{
    private ulong state;
    public SeededRandom(ulong seed) { state = unchecked(seed + 0x9E3779B97F4A7C15UL); }

    public ulong Next()
    {
        unchecked
        {
            state += 0x9E3779B97F4A7C15UL;
            ulong z = state;
            z = (z ^ (z >> 30)) * 0xBF58476D1CE4E5B9UL;
            z = (z ^ (z >> 27)) * 0x94D049BB133111EBUL;
            return z ^ (z >> 31);
        }
    }

    /// Uniform in [-1, 1].
    public double SignedUnit() => (double)(Next() >> 11) / (1UL << 53) * 2 - 1;

    public static ulong RandomSeed() => (ulong)Random.Shared.NextInt64(1, long.MaxValue);
}

/// Hand-drawn ("sketchy") strokes, after the Rough.js approach: each edge is drawn twice as slightly
/// offset Bezier curves with seeded jitter, so the same seed always gives the same drawing.
public static class Rough
{
    public static List<CubicSegment> Line(PointD a, PointD b, ulong seed, double roughness = 1)
    {
        var rng = new SeededRandom(seed ^ unchecked((ulong)(long)(a.X * 31 + a.Y * 17 + b.X * 13 + b.Y * 7)));
        double len = a.DistanceTo(b);
        double offset = Math.Min(len * 0.05, 4) * roughness + 0.5;
        double J() => rng.SignedUnit() * offset;
        var o = new List<CubicSegment>(2);
        for (int pass = 0; pass < 2; pass++)
        {
            double k = pass == 0 ? 1 : 0.6;
            var p0 = new PointD(a.X + J() * k, a.Y + J() * k);
            var p3 = new PointD(b.X + J() * k, b.Y + J() * k);
            var c1 = new PointD(a.X + (b.X - a.X) * 0.35 + J() * 1.5, a.Y + (b.Y - a.Y) * 0.35 + J() * 1.5);
            var c2 = new PointD(a.X + (b.X - a.X) * 0.70 + J() * 1.5, a.Y + (b.Y - a.Y) * 0.70 + J() * 1.5);
            o.Add(new CubicSegment(p0, c1, c2, p3));
        }
        return o;
    }

    public static List<CubicSegment> Rect(RectD r, ulong seed)
    {
        PointD[] c = [new(r.MinX, r.MinY), new(r.MaxX, r.MinY), new(r.MaxX, r.MaxY), new(r.MinX, r.MaxY)];
        var o = new List<CubicSegment>();
        for (int i = 0; i < 4; i++) o.AddRange(Line(c[i], c[(i + 1) % 4], unchecked(seed + (ulong)i)));
        return o;
    }

    /// A wobbly ellipse that overshoots its start a little, drawn twice.
    public static List<List<PointD>> Ellipse(RectD r, ulong seed)
    {
        var rng = new SeededRandom(seed);
        var o = new List<List<PointD>>();
        for (int pass = 0; pass < 2; pass++)
        {
            const int n = 28;
            double start = rng.SignedUnit() * Math.PI;
            double overshoot = 0.15 + Math.Abs(rng.SignedUnit()) * 0.25;
            var pts = new List<PointD>();
            for (int i = 0; i <= n; i++)
            {
                double t = start + (2 * Math.PI + overshoot) * i / n;
                double wob = 1 + rng.SignedUnit() * 0.025;
                pts.Add(new PointD(r.MidX + Math.Cos(t) * r.Width / 2 * wob, r.MidY + Math.Sin(t) * r.Height / 2 * wob));
            }
            o.Add(pts);
        }
        return o;
    }
}
