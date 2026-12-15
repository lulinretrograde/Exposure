using System;
using System.Collections.Generic;
using System.Linq;
using Exposure.Core;
using SkiaSharp;

namespace Exposure;

/// Draws a session into any Skia canvas in image-pixel coordinates (y down). The editor canvas and
/// every export share this code, so what you see is what you save.
static class Renderer
{
    public sealed class Options
    {
        public bool IncludeBackdrop = true;
        public bool ShowOverlays = true;
        public double? OverlayOpacityOverride;
        /// For example the text bubble being edited.
        public HashSet<Guid> Excluding = [];
    }

    public static SKRect Sk(RectD r) => new((float)r.MinX, (float)r.MinY, (float)r.MaxX, (float)r.MaxY);
    public static SKPoint Sk(PointD p) => new((float)p.X, (float)p.Y);

    /// Size of the final image (content rect, or backdrop canvas around it).
    public static RectD OutputRect(ShotSession s, bool includeBackdrop)
    {
        var content = s.Document.ContentRect;
        if (!includeBackdrop || s.Document.Backdrop is not { } b) return content;
        var (w, h) = b.CanvasSize(content.Width, content.Height);
        return new RectD(content.MidX - w / 2, content.MidY - h / 2, w, h).Integral;
    }

    public static void Draw(ShotSession s, SKCanvas c, Options? options = null, SKSamplingOptions? sampling = null)
    {
        var opts = options ?? new Options();
        var smp = sampling ?? ImageUtil.Nearest;
        var doc = s.Document;
        var content = doc.ContentRect;
        if (opts.IncludeBackdrop && doc.Backdrop is { } b)
        {
            using (var bg = new SKPaint { Color = ImageUtil.Sk(b.Color) }) c.DrawRect(Sk(OutputRect(s, true)), bg);
            float radius = (float)(b.CornerRadius * doc.PixelsPerPoint);
            var shape = new SKRoundRect(Sk(content), radius);
            float blur = (float)(b.ShadowRadius * doc.PixelsPerPoint);
            using (var card = new SKPaint
            {
                Color = SKColors.White,
                IsAntialias = true,
                ImageFilter = SKImageFilter.CreateDropShadow(0, (float)(b.ShadowOffsetY * doc.PixelsPerPoint), blur / 2, blur / 2,
                                                             new SKColor(0, 0, 0, (byte)Math.Round(b.ShadowOpacity * 255))),
            }) c.DrawRoundRect(shape, card);
            c.Save();
            c.ClipRoundRect(shape, SKClipOperation.Intersect, true);
            DrawContent(s, c, content, opts, smp);
            c.Restore();
        }
        else DrawContent(s, c, content, opts, smp);
    }

    static void DrawContent(ShotSession s, SKCanvas c, RectD content, Options opts, SKSamplingOptions smp)
    {
        var imageRect = s.Document.ImageRect;
        if (content != imageRect && s.Document.Backdrop != null)
        {
            // Canvas grown past the image: fill with white under the backdrop's rounded card.
            using var white = new SKPaint { Color = SKColors.White };
            c.DrawRect(Sk(content), white);
        }
        c.DrawImage(s.Base, Sk(imageRect), smp);
        var drawer = new AnnotationDrawer(s, c, content);
        foreach (var a in s.Document.Annotations)
        {
            if (opts.Excluding.Contains(a.Id)) continue;
            if (a.Kind is OverlayKind o)
            {
                if (!opts.ShowOverlays || !s.Overlays.TryGetValue(o.ImageID, out var img)) continue;
                using var p = new SKPaint { Color = SKColors.White.WithAlpha((byte)Math.Round((opts.OverlayOpacityOverride ?? o.Opacity) * 255)) };
                c.DrawImage(img, Sk(o.Frame), smp, p);
                continue;
            }
            drawer.Draw(a);
        }
    }

    /// Full-resolution render, independent of the editor zoom.
    public static SKImage Render(ShotSession s, bool includeBackdrop = true, Options? options = null)
    {
        var opts = options ?? new Options();
        opts.IncludeBackdrop = includeBackdrop;
        var o = OutputRect(s, includeBackdrop);
        using var surface = ImageUtil.NewSurface((int)o.Width, (int)o.Height);
        surface.Canvas.Translate((float)-o.MinX, (float)-o.MinY);
        Draw(s, surface.Canvas, opts, ImageUtil.Nearest);
        return surface.Snapshot();
    }

    /// Final image for output; optionally downscaled from a high-DPI capture to 100 %.
    public static SKImage Export(ShotSession s, bool downscale = false)
    {
        var img = Render(s);
        double ppp = s.Document.PixelsPerPoint;
        if (!downscale || ppp <= 1) return img;
        return ImageUtil.Scaled(img, (int)Math.Round(img.Width / ppp), (int)Math.Round(img.Height / ppp));
    }

    /// Two-frame before/after GIF: base image, then with overlays at full opacity.
    public static bool BeforeAfterGif(ShotSession s, string path)
    {
        try
        {
            using var a = Render(s, false, new Options { ShowOverlays = false });
            using var b = Render(s, false, new Options { OverlayOpacityOverride = 1 });
            GifWriter.Write(path, [a, b], 100);
            return true;
        }
        catch { return false; }
    }
}

/// Fonts shared by the drawer and the text editor, so the bubble and its edit box line up.
static class Fonts
{
    public const string Family = "Segoe UI";
    public static readonly SKTypeface Semibold = SKTypeface.FromFamilyName(Family, SKFontStyleWeight.SemiBold, SKFontStyleWidth.Normal, SKFontStyleSlant.Upright);
    public static readonly SKTypeface Regular = SKTypeface.FromFamilyName(Family, SKFontStyleWeight.Normal, SKFontStyleWidth.Normal, SKFontStyleSlant.Upright);
    public static SKFont Font(double size, bool semibold = true) =>
        new(semibold ? Semibold : Regular, (float)size) { Subpixel = true, Edging = SKFontEdging.Antialias };
}

/// Vector drawing of a single annotation (image-pixel coordinates, y-down canvas).
sealed class AnnotationDrawer(ShotSession session, SKCanvas c, RectD content)
{
    double Ppp => session.Document.PixelsPerPoint;

    static SKPaint Stroke(SKColor color, double width, bool dashed = false, SKStrokeCap cap = SKStrokeCap.Round)
    {
        var p = new SKPaint
        {
            Color = color, IsAntialias = true, Style = SKPaintStyle.Stroke, StrokeWidth = (float)width,
            StrokeCap = cap, StrokeJoin = SKStrokeJoin.Round,
        };
        if (dashed) p.PathEffect = SKPathEffect.CreateDash([(float)(width * 2), (float)(width * 1.6)], 0);
        return p;
    }

    static SKPaint FillPaint(SKColor color) => new() { Color = color, IsAntialias = true, Style = SKPaintStyle.Fill };

    public void Draw(Annotation a)
    {
        var color = ImageUtil.Sk(a.Color);
        double w = a.StrokeWidth * Ppp;
        switch (a.Kind)
        {
            case ArrowKind k:
                DrawArrow(k.Start, k.End, k.Control, k.Head, k.Double, w, a.HandDrawnSeed, color, a.Dashed);
                break;

            case LineKind k:
            {
                using var p = Stroke(color, w, a.Dashed);
                if (a.HandDrawnSeed is { } seed) StrokeSegments(Rough.Line(k.Start, k.End, seed), p);
                else c.DrawLine(Renderer.Sk(k.Start), Renderer.Sk(k.End), p);
                break;
            }

            case RectKind k:
            {
                var r = k.Rect;
                double radius = Math.Min(w * 1.5, Math.Min(r.Width, r.Height) / 4);
                var rr = new SKRoundRect(Renderer.Sk(r), (float)Math.Max(0, radius));
                FillShape(p => c.DrawRoundRect(rr, p), a.Fill, a.Color);
                if (a.Fill != FillMode.Filled || a.HandDrawnSeed != null)
                {
                    using var p = Stroke(color, w, a.Dashed);
                    if (a.HandDrawnSeed is { } seed) StrokeSegments(Rough.Rect(r, seed), p);
                    else c.DrawRoundRect(rr, p);
                }
                break;
            }

            case OvalKind k:
            {
                var r = Renderer.Sk(k.Rect);
                FillShape(p => c.DrawOval(r, p), a.Fill, a.Color);
                if (a.Fill != FillMode.Filled || a.HandDrawnSeed != null)
                {
                    using var p = Stroke(color, w, a.Dashed);
                    if (a.HandDrawnSeed is { } seed) foreach (var pts in Rough.Ellipse(k.Rect, seed)) StrokePolyline(pts, p);
                    else c.DrawOval(r, p);
                }
                break;
            }

            case TextKind k:
                DrawBubble(k.Frame, k.Text, k.FontSize, k.Pointer, a.Color, a.HandDrawnSeed);
                break;

            case FreehandKind k:
                DrawFreehand(k.Points, w, k.Variability, k.Smoothing, color, a.Dashed);
                break;

            case HighlighterKind k:
            {
                if (k.Points.Length == 0) break;
                using var p = Stroke(ImageUtil.Sk(a.Color.WithAlpha(0.45)), w * 4, cap: k.SquareCap ? SKStrokeCap.Butt : SKStrokeCap.Round);
                p.BlendMode = SKBlendMode.Multiply;
                using var path = new SKPath();
                path.MoveTo(Renderer.Sk(k.Points[0]));
                foreach (var pt in k.Points.Skip(1)) path.LineTo(Renderer.Sk(pt));
                if (k.Points.Length == 1) path.LineTo((float)k.Points[0].X + 0.1f, (float)k.Points[0].Y);
                c.DrawPath(path, p);
                break;
            }

            case SpotlightKind k:
            {
                using var path = new SKPath { FillType = SKPathFillType.EvenOdd };
                path.AddRect(Renderer.Sk(content.Inset(-1, -1)));
                if (k.Oval) path.AddOval(Renderer.Sk(k.Rect));
                else path.AddRoundRect(new SKRoundRect(Renderer.Sk(k.Rect), (float)(4 * Ppp)));
                using var p = FillPaint(new SKColor(0, 0, 0, (byte)Math.Round(Math.Clamp(k.Darkness, 1, 9) * 0.1 * 255)));
                c.DrawPath(path, p);
                break;
            }

            case CounterKind k:
                DrawCounter(k.Center, k.Value, k.Pointer, a.Color, w);
                break;

            case RulerKind k:
                DrawRuler(k.Start, k.End, k.Label, a.Color);
                break;

            case SizeImprintKind k:
            {
                using var p = Stroke(color, Math.Max(1, Ppp), cap: SKStrokeCap.Butt);
                p.StrokeJoin = SKStrokeJoin.Miter;
                c.DrawRect(Renderer.Sk(k.Rect.Inset(Ppp / 2, Ppp / 2)), p);
                DrawLabel(k.Label, new PointD(k.Rect.MidX, k.Rect.MaxY + 4 * Ppp), a.Color, anchorTop: true);
                break;
            }

            case GuideKind k:
            {
                using var p = Stroke(color, 1, cap: SKStrokeCap.Butt);
                float pos = (float)(k.Position + 0.5);
                if (k.Vertical) c.DrawLine(pos, (float)content.MinY, pos, (float)content.MaxY, p);
                else c.DrawLine((float)content.MinX, pos, (float)content.MaxX, pos, p);
                break;
            }

            case MagnifierKind k:
            {
                var circle = new SKRect((float)(k.Center.X - k.Radius), (float)(k.Center.Y - k.Radius), (float)(k.Center.X + k.Radius), (float)(k.Center.Y + k.Radius));
                using (var shadow = FillPaint(color))
                {
                    shadow.ImageFilter = SKImageFilter.CreateDropShadow(0, (float)(3 * Ppp), (float)(5 * Ppp), (float)(5 * Ppp), new SKColor(0, 0, 0, 102));
                    c.DrawOval(circle, shadow);
                }
                c.Save();
                using (var clip = new SKPath()) { clip.AddOval(circle); c.ClipPath(clip, SKClipOperation.Intersect, true); }
                var src = IntRect.From(k.Source.Intersection(session.Document.ImageRect).Integral);
                if (!src.IsEmpty)
                    c.DrawImage(session.Base, new SKRect(src.MinX, src.MinY, src.MaxX, src.MaxY), circle, ImageUtil.Nearest);
                c.Restore();
                using var ring = Stroke(color, Math.Max(2, w / 2));
                c.DrawOval(circle, ring);
                break;
            }
        }
    }

    // Pieces

    void FillShape(Action<SKPaint> draw, FillMode mode, RGBAColor color)
    {
        if (mode == FillMode.Outline) return;
        using var p = FillPaint(ImageUtil.Sk(mode == FillMode.Filled ? color : color.WithAlpha(0.3)));
        draw(p);
    }

    void StrokeSegments(List<CubicSegment> segs, SKPaint p)
    {
        using var path = new SKPath();
        foreach (var s in segs)
        {
            path.MoveTo(Renderer.Sk(s.P0));
            path.CubicTo(Renderer.Sk(s.C1), Renderer.Sk(s.C2), Renderer.Sk(s.P3));
        }
        c.DrawPath(path, p);
    }

    void StrokePolyline(List<PointD> pts, SKPaint p)
    {
        if (pts.Count < 2) return;
        using var path = new SKPath();
        path.MoveTo(Renderer.Sk(pts[0]));
        foreach (var s in Geometry.CatmullRom(pts)) path.CubicTo(Renderer.Sk(s.C1), Renderer.Sk(s.C2), Renderer.Sk(s.P3));
        c.DrawPath(path, p);
    }

    /// Longer arrows get relatively slimmer; short ones never get a head bigger than the arrow.
    public static double ArrowWidth(double w, double length)
    {
        double slim = w * (0.75 + 0.5 * Math.Min(1, 120 / Math.Max(length, 1)));
        return Math.Min(slim, Math.Max(1, length / 5));
    }

    void DrawArrow(PointD s, PointD e, PointD? control, ArrowHead head, bool dbl, double w0, ulong? seed, SKColor color, bool dashed)
    {
        double len = s.DistanceTo(e);
        if (len <= 0.5) return;
        double w = ArrowWidth(w0, len);
        // Curve control: the stored handle is the point the curve passes through at t = 0.5.
        PointD? ctrl = control is { } cp ? Geometry.QuadControl(cp, s, e) : null;
        double Tangent(bool atEnd)
        {
            if (ctrl is { } q) return atEnd ? Math.Atan2(e.Y - q.Y, e.X - q.X) : Math.Atan2(s.Y - q.Y, s.X - q.X);
            return atEnd ? Math.Atan2(e.Y - s.Y, e.X - s.X) : Math.Atan2(s.Y - e.Y, s.X - e.X);
        }
        double headLen = head == ArrowHead.Thin ? w * 4 : w * 3.2;
        double headHalf = head == ArrowHead.Thin ? w * 1.4 : w * 1.9;
        // Shorten the shaft so its round cap does not poke through a solid head.
        PointD Inset(PointD p, double angle) => head is ArrowHead.Solid or ArrowHead.Thin
            ? new PointD(p.X - Math.Cos(angle) * headLen * 0.8, p.Y - Math.Sin(angle) * headLen * 0.8) : p;
        double aEnd = Tangent(true), aStart = Tangent(false);
        var shaftEnd = Inset(e, aEnd);
        var shaftStart = dbl ? Inset(s, aStart) : s;
        using (var p = Stroke(color, w, dashed))
        {
            if (seed is { } sd && ctrl == null) StrokeSegments(Rough.Line(shaftStart, shaftEnd, sd), p);
            else
            {
                using var path = new SKPath();
                path.MoveTo(Renderer.Sk(shaftStart));
                if (ctrl is { } q) path.QuadTo(Renderer.Sk(q), Renderer.Sk(shaftEnd)); else path.LineTo(Renderer.Sk(shaftEnd));
                c.DrawPath(path, p);
            }
        }
        var canvas = c;
        void DrawHead(PointD tip, double angle)
        {
            var back = new PointD(tip.X - Math.Cos(angle) * headLen, tip.Y - Math.Sin(angle) * headLen);
            double nx = -Math.Sin(angle) * headHalf, ny = Math.Cos(angle) * headHalf;
            var l = new PointD(back.X + nx, back.Y + ny);
            var r = new PointD(back.X - nx, back.Y - ny);
            switch (head)
            {
                case ArrowHead.Solid or ArrowHead.Thin:
                {
                    using var path = new SKPath();
                    path.MoveTo(Renderer.Sk(tip)); path.LineTo(Renderer.Sk(l)); path.LineTo(Renderer.Sk(r)); path.Close();
                    using var f = FillPaint(color);
                    canvas.DrawPath(path, f);
                    using var st = Stroke(color, w * 0.5);
                    canvas.DrawPath(path, st);
                    break;
                }
                case ArrowHead.Open:
                {
                    using var path = new SKPath();
                    path.MoveTo(Renderer.Sk(l)); path.LineTo(Renderer.Sk(tip)); path.LineTo(Renderer.Sk(r));
                    using var st = Stroke(color, w);
                    canvas.DrawPath(path, st);
                    break;
                }
                case ArrowHead.Round:
                {
                    using var f = FillPaint(color);
                    canvas.DrawCircle(Renderer.Sk(tip), (float)(w * 1.3), f);
                    break;
                }
            }
        }
        DrawHead(e, aEnd);
        if (dbl) DrawHead(s, aStart);
    }

    void DrawFreehand(PointD[] points, double w, bool variability, double smoothing, SKColor color, bool dashed)
    {
        if (points.Length == 0) return;
        if (points.Length == 1)
        {
            using var f = FillPaint(color);
            c.DrawCircle(Renderer.Sk(points[0]), (float)(w / 2), f);
            return;
        }
        var simplified = Geometry.Simplify(points, Math.Max(0.3, smoothing) * Ppp);
        var segs = Geometry.CatmullRom(simplified);
        if (!variability)
        {
            using var p = Stroke(color, w, dashed);
            using var path = new SKPath();
            path.MoveTo(Renderer.Sk(points[0]));
            foreach (var s in segs) path.CubicTo(Renderer.Sk(s.C1), Renderer.Sk(s.C2), Renderer.Sk(s.P3));
            c.DrawPath(path, p);
            return;
        }
        // Width follows "speed": long segments are fast strokes and get thinner.
        foreach (var s in segs)
        {
            double len = s.P0.DistanceTo(s.P3);
            using var p = Stroke(color, w * (0.55 + 0.9 * Math.Max(0, 1 - len / (w * 12))), dashed);
            using var path = new SKPath();
            path.MoveTo(Renderer.Sk(s.P0));
            path.CubicTo(Renderer.Sk(s.C1), Renderer.Sk(s.C2), Renderer.Sk(s.P3));
            c.DrawPath(path, p);
        }
    }

    public static SKColor TextColor(RGBAColor on) => ColorMath.PrefersDarkText(on.Rgb8) ? SKColors.Black : SKColors.White;

    /// Bubble size for `text` (padding included).
    public static (double w, double h) BubbleSize(string text, double fontSize)
    {
        using var font = Fonts.Font(fontSize);
        var lines = (text.Length == 0 ? " " : text).Replace("\r\n", "\n").Split('\n');
        double width = lines.Max(l => (double)font.MeasureText(l.Length == 0 ? " " : l));
        double height = lines.Length * font.Spacing;
        return (Math.Ceiling(width) + fontSize * 1.1, Math.Ceiling(height) + fontSize * 0.7);
    }

    void DrawBubble(RectD frame, string text, double fontSize, PointD? pointer, RGBAColor color, ulong? seed)
    {
        double radius = Math.Min(frame.Height / 2, fontSize * 0.5);
        using var path = new SKPath();
        path.AddRoundRect(new SKRoundRect(Renderer.Sk(frame), (float)radius));
        if (pointer is { } p && !frame.Contains(p))
        {
            // Wedge from the bubble centre towards the pointer tip.
            var ctr = frame.Center;
            double ang = Math.Atan2(p.Y - ctr.Y, p.X - ctr.X);
            double half = Math.Min(frame.Width, frame.Height) * 0.22;
            double nx = -Math.Sin(ang) * half, ny = Math.Cos(ang) * half;
            using var wedge = new SKPath();
            wedge.MoveTo((float)(ctr.X + nx), (float)(ctr.Y + ny));
            wedge.LineTo(Renderer.Sk(p));
            wedge.LineTo((float)(ctr.X - nx), (float)(ctr.Y - ny));
            wedge.Close();
            using var union = path.Op(wedge, SKPathOp.Union);
            if (union != null) { path.Reset(); path.AddPath(union); }
        }
        using (var fill = FillPaint(ImageUtil.Sk(color)))
        {
            fill.ImageFilter = SKImageFilter.CreateDropShadow(0, (float)(1 * Ppp), (float)(2 * Ppp), (float)(2 * Ppp), new SKColor(0, 0, 0, 64));
            c.DrawPath(path, fill);
        }
        if (seed is { } sd)
        {
            var sc = ColorMath.PrefersDarkText(color.Rgb8) ? new SKColor(0, 0, 0, 153) : new SKColor(255, 255, 255, 178);
            using var st = Stroke(sc, Math.Max(1, fontSize / 12));
            StrokeSegments(Rough.Rect(frame.Inset(2, 2), sd), st);
        }
        using var font = Fonts.Font(fontSize);
        using var tp = FillPaint(TextColor(color));
        double x = frame.MinX + fontSize * 0.55;
        double y = frame.MinY + fontSize * 0.35 - font.Metrics.Ascent;
        foreach (var line in text.Replace("\r\n", "\n").Split('\n'))
        {
            c.DrawText(line, (float)x, (float)y, SKTextAlign.Left, font, tp);
            y += font.Spacing;
        }
    }

    public static double CounterRadius(double w) => Math.Max(10, w * 3.2);

    void DrawCounter(PointD ctr, int value, PointD? pointer, RGBAColor color, double w)
    {
        double r = CounterRadius(w);
        var col = ImageUtil.Sk(color);
        if (pointer is { } p && p.DistanceTo(ctr) > r * 1.2)
        {
            double ang = Math.Atan2(p.Y - ctr.Y, p.X - ctr.X);
            double half = r * 0.75;
            using var path = new SKPath();
            path.MoveTo((float)(ctr.X - Math.Sin(ang) * half), (float)(ctr.Y + Math.Cos(ang) * half));
            path.LineTo(Renderer.Sk(p));
            path.LineTo((float)(ctr.X + Math.Sin(ang) * half), (float)(ctr.Y - Math.Cos(ang) * half));
            path.Close();
            using var f = FillPaint(col);
            c.DrawPath(path, f);
        }
        using (var f = FillPaint(col))
        {
            f.ImageFilter = SKImageFilter.CreateDropShadow(0, (float)(1 * Ppp), (float)(1.5 * Ppp), (float)(1.5 * Ppp), new SKColor(0, 0, 0, 77));
            c.DrawCircle(Renderer.Sk(ctr), (float)r, f);
        }
        using var font = Fonts.Font(r * 1.15);
        using var tp = FillPaint(TextColor(color));
        var m = font.Metrics;
        c.DrawText(value.ToString(), (float)ctr.X, (float)(ctr.Y - (m.Ascent + m.Descent) / 2), SKTextAlign.Center, font, tp);
    }

    void DrawRuler(PointD s, PointD e, string label, RGBAColor color)
    {
        using var p = Stroke(ImageUtil.Sk(color), Math.Max(1, Ppp), cap: SKStrokeCap.Butt);
        c.DrawLine(Renderer.Sk(s), Renderer.Sk(e), p);
        double ang = Math.Atan2(e.Y - s.Y, e.X - s.X);
        double t = 5 * Ppp;
        foreach (var q in new[] { s, e })
            c.DrawLine((float)(q.X - Math.Sin(ang) * t), (float)(q.Y + Math.Cos(ang) * t), (float)(q.X + Math.Sin(ang) * t), (float)(q.Y - Math.Cos(ang) * t), p);
        var mid = new PointD((s.X + e.X) / 2, (s.Y + e.Y) / 2);
        bool vertical = Math.Abs(e.Y - s.Y) > Math.Abs(e.X - s.X);
        DrawLabel(label, vertical ? new PointD(mid.X + 8 * Ppp, mid.Y) : new PointD(mid.X, mid.Y + 6 * Ppp), color, anchorTop: !vertical, anchorLeft: vertical);
    }

    /// Small coloured pill with contrasting text.
    public void DrawLabel(string text, PointD p, RGBAColor color, bool anchorTop = false, bool anchorLeft = false)
    {
        using var font = Fonts.Font(10.5 * Ppp);
        double tw = font.MeasureText(text);
        var m = font.Metrics;
        double th = m.Descent - m.Ascent;
        double padW = 4 * Ppp, padH = 1.5 * Ppp;
        var r = new RectD(p.X - tw / 2 - padW, p.Y - th / 2 - padH, tw + padW * 2, th + padH * 2);
        if (anchorTop) r = r with { Y = p.Y };
        if (anchorLeft) r = r with { X = p.X };
        using var f = FillPaint(ImageUtil.Sk(color));
        c.DrawRoundRect(new SKRoundRect(Renderer.Sk(r), (float)(3 * Ppp)), f);
        using var tp = FillPaint(TextColor(color));
        c.DrawText(text, (float)(r.MinX + padW), (float)(r.MinY + padH - m.Ascent), SKTextAlign.Left, font, tp);
    }
}
