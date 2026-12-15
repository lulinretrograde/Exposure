using System.Text.Json;
using System.Text.Json.Serialization;

namespace Exposure.Core;

public readonly record struct RGBAColor(double R, double G, double B, double A = 1)
{
    public static RGBAColor From(RGB8 c) => new(c.R / 255.0, c.G / 255.0, c.B / 255.0);
    public RGB8 Rgb8 => new((byte)Math.Round(R * 255, MidpointRounding.AwayFromZero), (byte)Math.Round(G * 255, MidpointRounding.AwayFromZero),
                            (byte)Math.Round(B * 255, MidpointRounding.AwayFromZero));
    public RGBAColor WithAlpha(double a) => this with { A = a };

    /// The eight default annotation colours.
    public static readonly RGBAColor[] Palette =
    [
        new(0.92, 0.22, 0.20), new(0.98, 0.58, 0.12), new(0.99, 0.80, 0.18), new(0.25, 0.70, 0.33),
        new(0.13, 0.47, 0.90), new(0.55, 0.55, 0.57), new(0.08, 0.08, 0.08), new(1, 1, 1),
    ];
    public static readonly string[] PaletteNames = ["Red", "Orange", "Yellow", "Green", "Blue", "Grey", "Black", "White"];
}

[JsonConverter(typeof(JsonStringEnumConverter))] public enum FillMode { Outline, Filled, Translucent }
[JsonConverter(typeof(JsonStringEnumConverter))] public enum ArrowHead { Solid, Open, Thin, Round }

/// What an annotation is. Immutable: edits replace the kind, so undo snapshots can share instances.
[JsonPolymorphic(TypeDiscriminatorPropertyName = "type")]
[JsonDerivedType(typeof(ArrowKind), "arrow")]
[JsonDerivedType(typeof(LineKind), "line")]
[JsonDerivedType(typeof(RectKind), "rect")]
[JsonDerivedType(typeof(OvalKind), "oval")]
[JsonDerivedType(typeof(TextKind), "text")]
[JsonDerivedType(typeof(FreehandKind), "freehand")]
[JsonDerivedType(typeof(HighlighterKind), "highlighter")]
[JsonDerivedType(typeof(SpotlightKind), "spotlight")]
[JsonDerivedType(typeof(CounterKind), "counter")]
[JsonDerivedType(typeof(RulerKind), "ruler")]
[JsonDerivedType(typeof(SizeImprintKind), "sizeImprint")]
[JsonDerivedType(typeof(GuideKind), "guide")]
[JsonDerivedType(typeof(MagnifierKind), "magnifier")]
[JsonDerivedType(typeof(OverlayKind), "overlay")]
public abstract record AnnotationKind;

public sealed record ArrowKind(PointD Start, PointD End, PointD? Control, ArrowHead Head, bool Double) : AnnotationKind;
public sealed record LineKind(PointD Start, PointD End) : AnnotationKind;
public sealed record RectKind(RectD Rect) : AnnotationKind;
public sealed record OvalKind(RectD Rect) : AnnotationKind;
/// Speech bubble: `Frame` is the bubble, `Pointer` the optional tip.
public sealed record TextKind(RectD Frame, string Text, double FontSize, PointD? Pointer) : AnnotationKind;
public sealed record FreehandKind(PointD[] Points, bool Variability, double Smoothing) : AnnotationKind;
public sealed record HighlighterKind(PointD[] Points, bool SquareCap) : AnnotationKind;
public sealed record SpotlightKind(RectD Rect, bool Oval, int Darkness) : AnnotationKind;
public sealed record CounterKind(PointD Center, int Value, PointD? Pointer) : AnnotationKind;
public sealed record RulerKind(PointD Start, PointD End, string Label) : AnnotationKind;
public sealed record SizeImprintKind(RectD Rect, string Label) : AnnotationKind;
public sealed record GuideKind(bool Vertical, double Position) : AnnotationKind;
public sealed record MagnifierKind(RectD Source, PointD Center, double Radius) : AnnotationKind;
public sealed record OverlayKind(Guid ImageID, RectD Frame, double Opacity) : AnnotationKind;

public sealed record Annotation
{
    public Guid Id { get; init; } = Guid.NewGuid();
    public required AnnotationKind Kind { get; init; }
    public RGBAColor Color { get; init; }
    public double StrokeWidth { get; init; }
    public FillMode Fill { get; init; } = FillMode.Outline;
    public bool Dashed { get; init; }
    /// Non-null = hand-drawn style; the seed keeps the wobble identical across launches. Ctrl+H re-rolls it.
    public ulong? HandDrawnSeed { get; init; }

    public static Annotation Make(AnnotationKind kind, RGBAColor color, double strokeWidth) =>
        new() { Kind = kind, Color = color, StrokeWidth = strokeWidth };

    // Geometry

    static PointD[] Corners(RectD r) => [new(r.MinX, r.MinY), new(r.MaxX, r.MinY), new(r.MaxX, r.MaxY), new(r.MinX, r.MaxY)];

    /// Draggable control points, in image pixels.
    [JsonIgnore]
    public PointD[] Handles => Kind switch
    {
        ArrowKind a => [a.Start, a.End, a.Control ?? new PointD((a.Start.X + a.End.X) / 2, (a.Start.Y + a.End.Y) / 2)],
        LineKind l => [l.Start, l.End],
        RulerKind r => [r.Start, r.End],
        RectKind r => Corners(r.Rect),
        OvalKind o => Corners(o.Rect),
        SpotlightKind s => Corners(s.Rect),
        SizeImprintKind s => Corners(s.Rect),
        OverlayKind o => Corners(o.Frame),
        TextKind t => [t.Pointer ?? new PointD(t.Frame.MidX, t.Frame.MaxY + 30)],
        CounterKind c => [c.Pointer ?? new PointD(c.Center.X + 40, c.Center.Y + 40)],
        MagnifierKind m => [m.Source.Center, new PointD(m.Center.X + m.Radius, m.Center.Y)],
        _ => [],
    };

    static RectD MoveCorner(RectD r, int i, PointD p)
    {
        var opp = i switch
        {
            0 => new PointD(r.MaxX, r.MaxY),
            1 => new PointD(r.MinX, r.MaxY),
            2 => new PointD(r.MinX, r.MinY),
            _ => new PointD(r.MaxX, r.MinY),
        };
        return RectD.FromPoints(p, opp);
    }

    public Annotation MoveHandle(int i, PointD p) => this with
    {
        Kind = Kind switch
        {
            ArrowKind a => a with { Start = i == 0 ? p : a.Start, End = i == 1 ? p : a.End, Control = i == 2 ? p : a.Control },
            LineKind l => new LineKind(i == 0 ? p : l.Start, i == 1 ? p : l.End),
            RulerKind r => r with { Start = i == 0 ? p : r.Start, End = i == 1 ? p : r.End },
            RectKind r => new RectKind(MoveCorner(r.Rect, i, p)),
            OvalKind o => new OvalKind(MoveCorner(o.Rect, i, p)),
            SpotlightKind s => s with { Rect = MoveCorner(s.Rect, i, p) },
            SizeImprintKind s => s with { Rect = MoveCorner(s.Rect, i, p) },
            OverlayKind o => o with { Frame = MoveCorner(o.Frame, i, p) },
            TextKind t => t with { Pointer = p },
            CounterKind c => c with { Pointer = p },
            MagnifierKind m => i == 0
                ? m with { Source = new RectD(p.X - m.Source.Width / 2, p.Y - m.Source.Height / 2, m.Source.Width, m.Source.Height) }
                : m with { Radius = Math.Max(12, p.DistanceTo(m.Center)) },
            var k => k,
        },
    };

    /// Applies an affine transform to the geometry. Text stays upright (only its position moves).
    public Annotation Apply(Affine t)
    {
        PointD P(PointD p) => p.Apply(t);
        RectD R(RectD r) => r.Apply(t).Standardized;
        double scale = Math.Sqrt(Math.Abs(t.A * t.D - t.B * t.C));
        AnnotationKind k = Kind switch
        {
            ArrowKind a => a with { Start = P(a.Start), End = P(a.End), Control = a.Control is { } c ? P(c) : null },
            LineKind l => new LineKind(P(l.Start), P(l.End)),
            RulerKind r => r with { Start = P(r.Start), End = P(r.End) },
            RectKind r => new RectKind(R(r.Rect)),
            OvalKind o => new OvalKind(R(o.Rect)),
            SpotlightKind s => s with { Rect = R(s.Rect) },
            SizeImprintKind s => s with { Rect = R(s.Rect) },
            OverlayKind o => o with { Frame = R(o.Frame) },
            TextKind tx => TransformText(tx),
            CounterKind c => c with { Center = P(c.Center), Pointer = c.Pointer is { } p ? P(p) : null },
            FreehandKind f => f with { Points = f.Points.Select(P).ToArray() },
            HighlighterKind h => h with { Points = h.Points.Select(P).ToArray() },
            MagnifierKind m => new MagnifierKind(R(m.Source), P(m.Center), m.Radius * scale),
            GuideKind g => TransformGuide(g),
            var other => other,
        };
        var o2 = this with { Kind = k };
        if (scale != 1 && scale > 0) o2 = o2 with { StrokeWidth = StrokeWidth * scale };
        return o2;

        AnnotationKind TransformText(TextKind tx)
        {
            var c = P(tx.Frame.Center);
            double w = tx.Frame.Width * scale, h = tx.Frame.Height * scale;
            return new TextKind(new RectD(c.X - w / 2, c.Y - h / 2, w, h), tx.Text, tx.FontSize * scale, tx.Pointer is { } p ? P(p) : null);
        }
        AnnotationKind TransformGuide(GuideKind g)
        {
            var p = P(g.Vertical ? new PointD(g.Position, 0) : new PointD(0, g.Position));
            // A 90 degree rotation turns a vertical guide horizontal.
            bool rotated = Math.Abs(t.B) > Math.Abs(t.A);
            bool nv = rotated ? !g.Vertical : g.Vertical;
            return new GuideKind(nv, nv ? p.X : p.Y);
        }
    }

    public Annotation Translate(double dx, double dy) => Apply(Affine.Translation(dx, dy)) with { StrokeWidth = StrokeWidth };

    static RectD Box(IEnumerable<PointD> pts)
    {
        var r = RectD.Null;
        foreach (var p in pts) r = r.Union(p);
        return r;
    }

    /// Approximate bounds (including stroke) for hit-testing and canvas growth.
    [JsonIgnore]
    public RectD Bounds
    {
        get
        {
            double pad = StrokeWidth * 2 + 4;
            RectD b = Kind switch
            {
                ArrowKind a => Box(a.Control is { } c ? [a.Start, a.End, c] : [a.Start, a.End]),
                LineKind l => Box([l.Start, l.End]),
                RulerKind r => Box([r.Start, r.End]),
                RectKind r => r.Rect,
                OvalKind o => o.Rect,
                SpotlightKind s => s.Rect,
                SizeImprintKind s => s.Rect,
                OverlayKind o => o.Frame,
                TextKind t => t.Pointer is { } p ? t.Frame.Union(p) : t.Frame,
                CounterKind c => CounterBox(c),
                FreehandKind f => Box(f.Points),
                HighlighterKind h => Box(h.Points),
                MagnifierKind m => new RectD(m.Center.X - m.Radius, m.Center.Y - m.Radius, m.Radius * 2, m.Radius * 2),
                _ => RectD.Null,
            };
            return b.IsNull ? b : b.Inset(-pad, -pad);
        }
    }

    RectD CounterBox(CounterKind c)
    {
        double rad = Math.Max(12, StrokeWidth * 4);
        var circle = new RectD(c.Center.X - rad, c.Center.Y - rad, rad * 2, rad * 2);
        return c.Pointer is { } p ? circle.Union(p) : circle;
    }

    static bool NearPolyline(IReadOnlyList<PointD> pts, PointD p, double tol)
    {
        if (pts.Count == 1) return p.DistanceTo(pts[0]) <= tol;
        for (int i = 0; i + 1 < pts.Count; i++) if (Geometry.Distance(p, pts[i], pts[i + 1]) <= tol) return true;
        return false;
    }

    /// Hit test in image pixels with a tolerance (`slop`, already converted from screen units).
    public bool HitTest(PointD p, double slop)
    {
        double tol = slop + StrokeWidth;
        switch (Kind)
        {
            case LineKind l: return Geometry.Distance(p, l.Start, l.End) <= tol;
            case RulerKind r: return Geometry.Distance(p, r.Start, r.End) <= tol;
            case ArrowKind a:
                if (a.Control is { } c) return NearPolyline(Geometry.QuadSamples(a.Start, c, a.End, 24), p, tol);
                return Geometry.Distance(p, a.Start, a.End) <= tol;
            case FreehandKind f: return NearPolyline(f.Points, p, tol);
            case HighlighterKind h: return NearPolyline(h.Points, p, tol);
            case RectKind or SpotlightKind:
            {
                var r = Kind is RectKind rk ? rk.Rect : ((SpotlightKind)Kind).Rect;
                if (Fill != FillMode.Outline && Kind is RectKind) return r.Inset(-slop, -slop).Contains(p);
                var outer = r.Inset(-tol, -tol);
                var inner = r.Inset(tol, tol);
                return outer.Contains(p) && (inner.IsNull || inner.IsEmpty || !inner.Contains(p));
            }
            case OvalKind o:
            {
                var r = o.Rect;
                if (r.Width <= 0 || r.Height <= 0) return false;
                double nx = (p.X - r.MidX) / (r.Width / 2), ny = (p.Y - r.MidY) / (r.Height / 2);
                double d = Math.Sqrt(nx * nx + ny * ny);
                if (Fill != FillMode.Outline) return d <= 1 + slop / Math.Max(r.Width, r.Height);
                return Math.Abs(d - 1) * Math.Min(r.Width, r.Height) / 2 <= tol;
            }
            case GuideKind g: return Math.Abs((g.Vertical ? p.X : p.Y) - g.Position) <= slop;
            default: return Bounds.Contains(p);
        }
    }
}

/// Plain background behind the shot: solid colour, padding, rounded corners and a soft shadow.
public sealed record Backdrop
{
    [JsonConverter(typeof(JsonStringEnumConverter))]
    public enum AspectRatio { Free, Wide, Classic, Square }

    public RGBAColor Color { get; init; }
    public double Padding { get; init; } = 48;
    public double CornerRadius { get; init; } = 10;
    public double ShadowRadius { get; init; } = 24;
    public double ShadowOpacity { get; init; } = 0.3;
    public double ShadowOffsetY { get; init; } = 8;
    public AspectRatio Aspect { get; init; } = AspectRatio.Free;

    public static double? Ratio(AspectRatio a) => a switch
    {
        AspectRatio.Wide => 16.0 / 9,
        AspectRatio.Classic => 4.0 / 3,
        AspectRatio.Square => 1,
        _ => null,
    };

    public static string Title(AspectRatio a) => a switch
    {
        AspectRatio.Wide => "16:9",
        AspectRatio.Classic => "4:3",
        AspectRatio.Square => "1:1",
        _ => "Fit to image",
    };

    public static readonly Backdrop[] Presets =
    [
        new() { Color = new(0.93, 0.93, 0.94) },
        new() { Color = new(1, 1, 1) },
        new() { Color = new(0.16, 0.17, 0.18) },
        new() { Color = new(0.85, 0.89, 0.84) },
        new() { Color = new(0.95, 0.90, 0.82) },
        new() { Color = new(0.83, 0.88, 0.93) },
    ];

    /// Outer canvas size for an image of `w` x `h`: padding on all sides, then widened to the aspect ratio.
    public (double w, double h) CanvasSize(double width, double height)
    {
        double w = width + 2 * Padding, h = height + 2 * Padding;
        if (Ratio(Aspect) is { } r) { if (w / h > r) h = w / r; else w = h * r; }
        return (Math.Round(w, MidpointRounding.AwayFromZero), Math.Round(h, MidpointRounding.AwayFromZero));
    }
}

/// Everything about a shot except its pixels. Annotations live apart from the bitmap so they stay
/// editable after rotation and when restored from history.
public sealed class ShotDocument
{
    public Guid Id { get; set; } = Guid.NewGuid();
    public DateTime Created { get; set; } = DateTime.Now;
    /// Device pixels per DIP (the monitor scale factor at capture time).
    public double PixelsPerPoint { get; set; } = 1;
    public string ColorSpaceName { get; set; } = "sRGB";
    public double ImageWidth { get; set; }
    public double ImageHeight { get; set; }
    public Backdrop? Backdrop { get; set; }
    public List<Annotation> Annotations { get; set; } = [];
    public int CounterNext { get; set; } = 1;
    public string SourceApp { get; set; } = "";
    public string SourceWindow { get; set; } = "";
    public string Mode { get; set; } = "area";

    /// Drawing past the image edge grows the canvas up to this many DIPs on each side.
    public const double MaxExtensionPoints = 6000;

    public ShotDocument() { }

    public ShotDocument(double pixelsPerPoint, double width, double height)
    {
        PixelsPerPoint = pixelsPerPoint;
        ImageWidth = width;
        ImageHeight = height;
    }

    /// Copy for undo snapshots: the annotation records themselves are immutable and shared.
    public ShotDocument Clone()
    {
        var d = (ShotDocument)MemberwiseClone();
        d.Annotations = [.. Annotations];
        return d;
    }

    [JsonIgnore] public RectD ImageRect => new(0, 0, ImageWidth, ImageHeight);

    /// Image rect grown to include annotations (capped at the maximum extension), integral.
    [JsonIgnore]
    public RectD ContentRect
    {
        get
        {
            var r = ImageRect;
            double limit = MaxExtensionPoints * PixelsPerPoint;
            var maxRect = ImageRect.Inset(-limit, -limit);
            foreach (var a in Annotations)
            {
                if (a.Kind is SpotlightKind) continue;
                var b = a.Bounds;
                if (b.IsNull) continue;
                r = r.Union(b.Intersection(maxRect));
            }
            return r.Integral;
        }
    }

    public static readonly JsonSerializerOptions Json = new() { WriteIndented = false };

    public string ToJson() => JsonSerializer.Serialize(this, Json);
    public static ShotDocument? FromJson(string s) => JsonSerializer.Deserialize<ShotDocument>(s, Json);
}
