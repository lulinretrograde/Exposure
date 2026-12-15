using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using Exposure.Core;
using SkiaSharp;

namespace Exposure;

enum Tool { Select, Arrow, Line, Rect, Oval, Text, Freehand, Highlighter, Spotlight, Counter, Magnifier }

enum EditorAction { Copy, Save, SaveAs, Escape, Ocr, Pin, Upload, Help, Crop, Pixelate, PixelateText, Erase, EraseText }

interface ICanvasDelegate
{
    void CanvasStatusChanged(CanvasView c);
    void CanvasSelectionChanged(CanvasView c);
    void CanvasPerform(CanvasView c, EditorAction action);
    void CanvasToast(CanvasView c, string text);
}

/// The editor surface. The document is rendered with Skia into a bitmap at device pixels; selection,
/// handles and measurements are drawn on top in WPF. View = origin + image * zoom (zoom in DIPs per image pixel).
sealed class CanvasView : Canvas
{
    public ICanvasDelegate? Delegate;
    ShotSession? session;
    public ShotSession? Session
    {
        get => session;
        set
        {
            if (editingID != null) CommitText();
            session = value;
            if (session != null) session.OnChange = SessionChanged;
            marquee = null; selectedID = null; drag = null; Tool = Tool.Select;
            InvalidateVisual();
        }
    }

    public double Zoom { get; private set; } = 1;
    Point origin;

    Tool tool = Tool.Select;
    public Tool Tool
    {
        get => tool;
        set
        {
            tool = value;
            if (tool != Tool.Select) activeCorner = null;
            UpdateCursor();
            Delegate?.CanvasSelectionChanged(this);
        }
    }

    IntRect? marquee;
    public IntRect? Marquee
    {
        get => marquee;
        set
        {
            if (marquee == value) return;
            marquee = value;
            contrastCache = null;
            Delegate?.CanvasSelectionChanged(this);
            LayoutMarqueeBar();
            InvalidateVisual();
        }
    }

    Guid? selectedID;
    public Guid? SelectedID
    {
        get => selectedID;
        set
        {
            if (selectedID == value) return;
            selectedID = value;
            Delegate?.CanvasSelectionChanged(this);
            InvalidateVisual();
        }
    }

    public PointD? CursorImage { get; private set; }

    abstract record DragState;
    sealed record PanDrag(Point Start, Point Origin0) : DragState;
    sealed record ZoomRectDrag(PointD Start, PointD Current) : DragState;
    sealed record MarqueeNewDrag(PointD Start) : DragState;
    sealed record MarqueeHandleDrag(int Handle, IntRect Original, PointD Start, bool Moved) : DragState;
    sealed record MoveDrag(Guid Id, PointD Start, Annotation Original) : DragState;
    sealed record HandleDrag(Guid Id, int Handle) : DragState;
    sealed record CreateDrag(Guid Id, PointD Start) : DragState;

    DragState? drag;
    readonly HashSet<Key> held = [];
    int? activeCorner;   // 0 = top-left, 1 = bottom-right (Q / W)
    Axis? rulerAxis;
    (int x, int y)? rulerPoint;
    (bool vertical, int pos)? guidePreview;
    string counterBuffer = "";
    readonly DispatcherTimer counterTimer = new() { Interval = TimeSpan.FromSeconds(0.6) };
    TextBox? textBox;
    Guid? editingID;
    (IntRect rect, string text)? contrastCache;
    readonly Border marqueeBar;
    WriteableBitmap? bitmap;
    public RGBAColor? CustomColor;

    static readonly Typeface HudFace = new(new FontFamily("Segoe UI"), FontStyles.Normal, FontWeights.Medium, FontStretches.Normal);
    static Color Accent => SystemColors.AccentColor;

    public CanvasView()
    {
        Focusable = true;
        FocusVisualStyle = null;
        ClipToBounds = true;
        SnapsToDevicePixels = true;
        Cursor = Cursors.Cross;
        counterTimer.Tick += (_, _) => { counterBuffer = ""; counterTimer.Stop(); };
        marqueeBar = BuildMarqueeBar();
        marqueeBar.Visibility = Visibility.Collapsed;
        Children.Add(marqueeBar);
    }

    double Backing => VisualTreeHelper.GetDpi(this).DpiScaleX;
    /// Zoom as users think of it: 100 % = one image pixel per device pixel.
    public double ZoomPercent => Zoom * Backing * 100;
    double Ppp => session?.Document.PixelsPerPoint ?? 1;

    public Annotation? SelectedAnnotation => session?.Find(selectedID);

    // Coordinates

    public PointD ToImage(Point v) => new((v.X - origin.X) / Zoom, (v.Y - origin.Y) / Zoom);
    public Point ToView(PointD p) => new(origin.X + p.X * Zoom, origin.Y + p.Y * Zoom);
    public Rect ToView(RectD r) => new(origin.X + r.X * Zoom, origin.Y + r.Y * Zoom, Math.Max(0, r.Width * Zoom), Math.Max(0, r.Height * Zoom));
    static PointD Snapped(PointD p) => new(Math.Round(p.X), Math.Round(p.Y));
    Rect Bounds => new(0, 0, ActualWidth, ActualHeight);

    // Zoom and pan

    public void SetZoom(double z, Point? anchor = null)
    {
        double minZ = Math.Min(FitZoom * 0.5, 0.05), maxZ = 32 / Backing;
        double nz = Math.Clamp(z, minZ, maxZ);
        var a = anchor ?? new Point(ActualWidth / 2, ActualHeight / 2);
        var img = ToImage(a);
        Zoom = nz;
        origin = new Point(a.X - img.X * nz, a.Y - img.Y * nz);
        AfterViewChange();
    }

    double FitZoom
    {
        get
        {
            if (session == null) return 1;
            var r = Renderer.OutputRect(session, true);
            return Math.Min((ActualWidth - 48) / Math.Max(r.Width, 1), (ActualHeight - 48) / Math.Max(r.Height, 1));
        }
    }

    public void ZoomToFit()
    {
        if (session == null) return;
        var r = Renderer.OutputRect(session, true);
        Zoom = Math.Max(0.01, Math.Min(FitZoom, 2 / Backing));   // never blow tiny images up past 200 %
        Center(r.Center);
    }

    public void ZoomActual() => SetZoom(1 / Backing);

    public void ZoomToDefault()
    {
        if (session == null) return;
        if (Prefs.DefaultZoom == DefaultZoom.Actual)
        {
            Zoom = 1 / Backing;
            var r = session.Document.ImageRect;
            if (r.Width * Zoom > ActualWidth || r.Height * Zoom > ActualHeight)
            {
                origin = new Point(12, 12);
                AfterViewChange();
            }
            else Center(r.Center);
        }
        else ZoomToFit();
    }

    public void ZoomTo(RectD rect, double margin = 0.1)
    {
        if (rect.Width <= 0 || rect.Height <= 0) return;
        var r = rect.Inset(-rect.Width * margin, -rect.Height * margin);
        Zoom = Math.Min(Math.Min(ActualWidth / r.Width, ActualHeight / r.Height), 32 / Backing);
        Center(r.Center);
    }

    public void ZoomToSelection()
    {
        if (marquee is { } m) ZoomTo(m.ToRect());
        else if (SelectedAnnotation is { } a && !a.Bounds.IsNull) ZoomTo(a.Bounds);
        else ZoomToFit();
    }

    public void ZoomStep(int dir, Point? anchor = null) => SetZoom(Zoom * (dir > 0 ? 1.25 : 0.8), anchor);

    void Center(PointD p)
    {
        origin = new Point(ActualWidth / 2 - p.X * Zoom, ActualHeight / 2 - p.Y * Zoom);
        AfterViewChange();
    }

    void AfterViewChange()
    {
        LayoutMarqueeBar();
        LayoutTextBox();
        InvalidateVisual();
        Delegate?.CanvasStatusChanged(this);
    }

    protected override void OnRenderSizeChanged(SizeChangedInfo info)
    {
        base.OnRenderSizeChanged(info);
        if (session == null) return;
        var old = info.PreviousSize;
        var c = ToImage(new Point(old.Width / 2, old.Height / 2));
        Center(c);
    }

    // Drawing

    protected override void OnRender(DrawingContext dc)
    {
        double b = Backing;
        int pw = Math.Max(1, (int)Math.Ceiling(ActualWidth * b)), ph = Math.Max(1, (int)Math.Ceiling(ActualHeight * b));
        if (bitmap == null || bitmap.PixelWidth != pw || bitmap.PixelHeight != ph)
            bitmap = new WriteableBitmap(pw, ph, 96 * b, 96 * b, PixelFormats.Pbgra32, null);
        bitmap.Lock();
        using (var surface = SKSurface.Create(new SKImageInfo(pw, ph, SKColorType.Bgra8888, SKAlphaType.Premul), bitmap.BackBuffer, bitmap.BackBufferStride))
        {
            var c = surface.Canvas;
            c.Clear(new SKColor(33, 33, 33));
            if (session is { } s)
            {
                c.Scale((float)b);
                c.Translate((float)origin.X, (float)origin.Y);
                c.Scale((float)Zoom);
                if (s.Document.Backdrop == null)
                    using (var p = new SKPaint { Color = new SKColor(51, 51, 51) }) c.DrawRect(Renderer.Sk(s.Document.ContentRect), p);
                var opts = new Renderer.Options();
                if (editingID is { } id) opts.Excluding.Add(id);
                Renderer.Draw(s, c, opts, Zoom * b >= 1 ? ImageUtil.Nearest : ImageUtil.Smooth);
            }
        }
        bitmap.AddDirtyRect(new Int32Rect(0, 0, pw, ph));
        bitmap.Unlock();
        dc.DrawImage(bitmap, new Rect(0, 0, pw / b, ph / b));
        if (session == null) return;

        if (Zoom * b >= 8) DrawPixelGrid(dc);
        DrawMarquee(dc);
        DrawSelectionHandles(dc);
        DrawRuler(dc);
        DrawGuidePreview(dc);
        if (drag is ZoomRectDrag z)
        {
            var r = ToView(RectD.FromPoints(z.Start, z.Current));
            var pen = new Pen(Brushes.White, 1) { DashStyle = new DashStyle([4, 4], 0) };
            dc.DrawRectangle(null, pen, r);
        }
    }

    void DrawPixelGrid(DrawingContext dc)
    {
        var r = session!.Document.ImageRect;
        var vis = ToImage(new Point(0, 0));
        var vis2 = ToImage(new Point(ActualWidth, ActualHeight));
        int x0 = Math.Max((int)r.MinX, (int)Math.Floor(vis.X)), x1 = Math.Min((int)r.MaxX, (int)Math.Ceiling(vis2.X));
        int y0 = Math.Max((int)r.MinY, (int)Math.Floor(vis.Y)), y1 = Math.Min((int)r.MaxY, (int)Math.Ceiling(vis2.Y));
        if (x1 <= x0 || y1 <= y0) return;
        var pen = new Pen(new SolidColorBrush(Color.FromArgb(64, 128, 128, 128)), 1 / Backing);
        pen.Freeze();
        var geo = new StreamGeometry();
        using (var g = geo.Open())
        {
            double top = ToView(new PointD(0, y0)).Y, bottom = ToView(new PointD(0, y1)).Y;
            double left = ToView(new PointD(x0, 0)).X, right = ToView(new PointD(x1, 0)).X;
            for (int x = x0; x <= x1; x++) { double v = ToView(new PointD(x, 0)).X; g.BeginFigure(new Point(v, top), false, false); g.LineTo(new Point(v, bottom), true, false); }
            for (int y = y0; y <= y1; y++) { double v = ToView(new PointD(0, y)).Y; g.BeginFigure(new Point(left, v), false, false); g.LineTo(new Point(right, v), true, false); }
        }
        geo.Freeze();
        dc.DrawGeometry(null, pen, geo);
    }

    static Rect[] MarqueeHandleRects(Rect r)
    {
        var pts = new[]
        {
            new Point(r.Left, r.Top), new Point(r.Left + r.Width / 2, r.Top), new Point(r.Right, r.Top), new Point(r.Right, r.Top + r.Height / 2),
            new Point(r.Right, r.Bottom), new Point(r.Left + r.Width / 2, r.Bottom), new Point(r.Left, r.Bottom), new Point(r.Left, r.Top + r.Height / 2),
        };
        return pts.Select(p => new Rect(p.X - 4, p.Y - 4, 8, 8)).ToArray();
    }

    void DrawMarquee(DrawingContext dc)
    {
        if (marquee is not { IsEmpty: false } m) return;
        var r = ToView(m.ToRect());
        // Dim outside the selection.
        var content = ToView(Renderer.OutputRect(session!, true));
        var dim = new GeometryGroup { FillRule = FillRule.EvenOdd };
        dim.Children.Add(new RectangleGeometry(content));
        dim.Children.Add(new RectangleGeometry(r));
        dc.DrawGeometry(new SolidColorBrush(Color.FromArgb(89, 0, 0, 0)), null, dim);

        var outline = new Rect(r.X - 0.5, r.Y - 0.5, r.Width + 1, r.Height + 1);
        dc.DrawRectangle(null, new Pen(Brushes.Black, 1), outline);
        dc.DrawRectangle(null, new Pen(Brushes.White, 1) { DashStyle = new DashStyle([5, 5], 0) }, outline);
        var handles = MarqueeHandleRects(r);
        for (int i = 0; i < handles.Length; i++)
        {
            bool active = (activeCorner == 0 && i == 0) || (activeCorner == 1 && i == 4);
            dc.DrawRectangle(active ? Brushes.Gold : Brushes.White, new Pen(Brushes.Black, 1), handles[i]);
        }
        // Size and contrast above the marquee.
        var label = SizeLabel(m.Width, m.Height);
        if (ContrastText(m) is { } c) label += "   " + c;
        HudText(dc, label, new Point(r.X, r.Y - 6), above: true);
    }

    public string SizeLabel(int w, int h) =>
        Prefs.ShowPoints ? string.Format(CultureInfo.CurrentCulture, "{0:0.##} × {1:0.##} pt", w / Ppp, h / Ppp) : $"{w} × {h}";

    public string? ContrastText(IntRect m)
    {
        if (contrastCache is { } c && c.rect == m) return c.text;
        if ((long)m.Width * m.Height >= 4_000_000 || session == null) return null;
        if (ImageAnalysis.ContrastPair(session.Pixels, m) is not { } pair) return null;
        var s = ColorMath.ContrastLabel(pair.text, pair.background, Prefs.ContrastMode);
        contrastCache = (m, s);
        return s;
    }

    void HudText(DrawingContext dc, string s, Point p, bool above = false)
    {
        var ft = new FormattedText(s, CultureInfo.CurrentUICulture, FlowDirection.LeftToRight, HudFace, 11.5, Brushes.White, Backing);
        var r = new Rect(p.X, above ? p.Y - ft.Height - 4 : p.Y, ft.Width + 10, ft.Height + 4);
        r.X = Math.Clamp(r.X, 4, Math.Max(4, ActualWidth - r.Width - 4));
        r.Y = Math.Clamp(r.Y, 4, Math.Max(4, ActualHeight - r.Height - 4));
        dc.DrawRoundedRectangle(new SolidColorBrush(Color.FromArgb(191, 0, 0, 0)), null, r, 4, 4);
        dc.DrawText(ft, new Point(r.X + 5, r.Y + 2));
    }

    void DrawSelectionHandles(DrawingContext dc)
    {
        if (SelectedAnnotation is not { } a) return;
        var accent = new SolidColorBrush(Accent);
        if (!a.Bounds.IsNull)
            dc.DrawRectangle(null, new Pen(accent, 1) { DashStyle = new DashStyle([3, 3], 0) }, ToView(a.Bounds));
        var ring = new Pen(accent, 2);
        foreach (var h in a.Handles) dc.DrawEllipse(Brushes.White, ring, ToView(h), 5, 5);
    }

    (PointD a, PointD b, int length)? CurrentMeasurement()
    {
        if (rulerAxis is not { } axis || rulerPoint is not var (x, y) || session == null) return null;
        bool outer = Keyboard.Modifiers.HasFlag(ModifierKeys.Alt);
        if (ImageAnalysis.Measure(session.Pixels, x, y, axis, Prefs.RulerSensitivity, outer) is not { } m) return null;
        return axis == Axis.Vertical
            ? (new PointD(x + 0.5, m.Start), new PointD(x + 0.5, m.End), m.Length)
            : (new PointD(m.Start, y + 0.5), new PointD(m.End, y + 0.5), m.Length);
    }

    string LengthLabel(int px) => Prefs.ShowPoints ? string.Format(CultureInfo.CurrentCulture, "{0:0.##} pt", px / Ppp) : $"{px} px";

    void DrawRuler(DrawingContext dc)
    {
        if (CurrentMeasurement() is not var (a, b, len)) return;
        Point va = ToView(a), vb = ToView(b);
        var pen = new Pen(new SolidColorBrush(Color.FromRgb(236, 46, 115)), 1.5);
        dc.DrawLine(pen, va, vb);
        bool vertical = rulerAxis == Axis.Vertical;
        foreach (var p in new[] { va, vb })
        {
            if (vertical) dc.DrawLine(pen, new Point(p.X - 5, p.Y), new Point(p.X + 5, p.Y));
            else dc.DrawLine(pen, new Point(p.X, p.Y - 5), new Point(p.X, p.Y + 5));
        }
        var mid = new Point((va.X + vb.X) / 2 + (vertical ? 8 : 0), (va.Y + vb.Y) / 2 + (vertical ? 0 : 8));
        HudText(dc, $"{LengthLabel(len)}  (sens. {Prefs.RulerSensitivity})", mid);
    }

    void DrawGuidePreview(DrawingContext dc)
    {
        if (guidePreview is not var (vertical, pos)) return;
        var pen = new Pen(new SolidColorBrush(Color.FromRgb(26, 191, 217)), 1);
        if (vertical)
        {
            double x = ToView(new PointD(pos + 0.5, 0)).X;
            dc.DrawLine(pen, new Point(x, 0), new Point(x, ActualHeight));
        }
        else
        {
            double y = ToView(new PointD(0, pos + 0.5)).Y;
            dc.DrawLine(pen, new Point(0, y), new Point(ActualWidth, y));
        }
    }

    // Cursor

    void UpdateCursor()
    {
        if (held.Contains(Key.Space) || drag is PanDrag) Cursor = Cursors.SizeAll;
        else if (tool == Tool.Text) Cursor = Cursors.IBeam;
        else Cursor = Cursors.Cross;
    }

    protected override void OnMouseMove(MouseEventArgs e)
    {
        var v = e.GetPosition(this);
        var p = ToImage(v);
        CursorImage = p;
        if (drag != null && (e.LeftButton == MouseButtonState.Pressed || e.RightButton == MouseButtonState.Pressed || e.MiddleButton == MouseButtonState.Pressed))
        {
            Dragged(v, p);
            return;
        }
        int ix = (int)Math.Floor(p.X), iy = (int)Math.Floor(p.Y);
        if (rulerAxis != null) { rulerPoint = (ix, iy); InvalidateVisual(); }
        if (guidePreview is var (vert, _)) { guidePreview = (vert, vert ? ix : iy); InvalidateVisual(); }
        Delegate?.CanvasStatusChanged(this);
    }

    protected override void OnMouseLeave(MouseEventArgs e)
    {
        CursorImage = null;
        Delegate?.CanvasStatusChanged(this);
    }

    // Mouse

    RGBAColor DefaultColor => RGBAColor.Palette[Prefs.ColorIndex];

    Annotation NewAnnotation(AnnotationKind kind)
    {
        var a = Annotation.Make(kind, CustomColor ?? DefaultColor, Prefs.StrokeWidth);
        return Prefs.HandDrawn ? a with { HandDrawnSeed = SeededRandom.RandomSeed() } : a;
    }

    Annotation? AnnotationAt(PointD p)
    {
        double slop = 5 / Zoom;
        for (int i = session!.Document.Annotations.Count - 1; i >= 0; i--)
            if (session.Document.Annotations[i].HitTest(p, slop)) return session.Document.Annotations[i];
        return null;
    }

    int? HandleIndex(Point v, Annotation a)
    {
        var hs = a.Handles;
        for (int i = 0; i < hs.Length; i++)
        {
            var h = ToView(hs[i]);
            if (Math.Abs(h.X - v.X) <= 8 && Math.Abs(h.Y - v.Y) <= 8 && (h - v).Length <= 8) return i;
        }
        return null;
    }

    int? MarqueeHandle(Point v)
    {
        if (marquee is not { } m) return null;
        var r = ToView(m.ToRect());
        var hs = MarqueeHandleRects(r);
        for (int i = 0; i < hs.Length; i++) { var h = hs[i]; h.Inflate(3, 3); if (h.Contains(v)) return i; }
        // Edges (click = adjust this edge, drag = resize).
        const double t = 4;
        if (Math.Abs(v.Y - r.Top) < t && v.X > r.Left && v.X < r.Right) return 1;
        if (Math.Abs(v.X - r.Right) < t && v.Y > r.Top && v.Y < r.Bottom) return 3;
        if (Math.Abs(v.Y - r.Bottom) < t && v.X > r.Left && v.X < r.Right) return 5;
        if (Math.Abs(v.X - r.Left) < t && v.Y > r.Top && v.Y < r.Bottom) return 7;
        return null;
    }

    protected override void OnMouseRightButtonDown(MouseButtonEventArgs e)
    {
        Focus();
        drag = new PanDrag(e.GetPosition(this), origin);
        CaptureMouse();
        UpdateCursor();
        e.Handled = true;
    }

    protected override void OnMouseRightButtonUp(MouseButtonEventArgs e)
    {
        if (drag is PanDrag) { drag = null; ReleaseMouseCapture(); UpdateCursor(); }
        e.Handled = true;
    }

    protected override void OnMouseDown(MouseButtonEventArgs e)
    {
        base.OnMouseDown(e);
        if (e.ChangedButton == MouseButton.Middle)
        {
            drag = new PanDrag(e.GetPosition(this), origin);
            CaptureMouse();
            UpdateCursor();
        }
    }

    protected override void OnMouseUp(MouseButtonEventArgs e)
    {
        base.OnMouseUp(e);
        if (e.ChangedButton == MouseButton.Middle && drag is PanDrag) { drag = null; ReleaseMouseCapture(); UpdateCursor(); }
    }

    protected override void OnMouseLeftButtonDown(MouseButtonEventArgs e)
    {
        if (session is not { } s) return;
        Focus();
        if (editingID != null) CommitText();
        var v = e.GetPosition(this);
        var p = ToImage(v);
        var mods = Keyboard.Modifiers;
        bool ctrl = mods.HasFlag(ModifierKeys.Control), alt = mods.HasFlag(ModifierKeys.Alt);
        CaptureMouse();
        e.Handled = true;

        if (held.Contains(Key.Space)) { drag = new PanDrag(v, origin); UpdateCursor(); return; }
        if (held.Contains(Key.Z)) { drag = new ZoomRectDrag(p, p); return; }
        if (CurrentMeasurement() is var (ma, mb, len))
        {
            s.Edit(x => x.Document.Annotations.Add(Annotation.Make(new RulerKind(ma, mb, LengthLabel(len)), new RGBAColor(0.93, 0.18, 0.45), 1)));
            return;
        }
        if (guidePreview is var (gv, gp))
        {
            s.Edit(x => x.Document.Annotations.Add(Annotation.Make(new GuideKind(gv, gp), new RGBAColor(0.1, 0.75, 0.85), 1)));
            return;
        }

        // Handles of the selected annotation always win.
        if (SelectedAnnotation is { } sel && HandleIndex(v, sel) is int h)
        {
            s.Checkpoint();
            drag = new HandleDrag(sel.Id, h);
            return;
        }

        if (tool == Tool.Select || ctrl)
        {
            if (e.ClickCount == 2 && AnnotationAt(p) is { } dbl) { DoubleClick(dbl); return; }
            if (AnnotationAt(p) is { } hit && !ctrl)
            {
                s.Checkpoint();
                var target = hit;
                if (alt)
                {
                    target = hit with { Id = Guid.NewGuid() };
                    s.Document.Annotations.Add(target);
                }
                SelectedID = target.Id;
                Marquee = null;
                drag = new MoveDrag(target.Id, p, target);
                return;
            }
            SelectedID = null;
            if (MarqueeHandle(v) is int mh && marquee is { } m0)
            {
                drag = new MarqueeHandleDrag(mh, m0, p, false);
                return;
            }
            if (activeCorner is int corner && marquee is { } m1)
            {
                drag = new MarqueeHandleDrag(corner == 0 ? 0 : 4, m1, p, true);
                return;
            }
            if (ctrl)
            {
                if (ImageAnalysis.ObjectBounds(s.Pixels, (int)p.X, (int)p.Y) is { } r) Marquee = r;
                return;
            }
            drag = new MarqueeNewDrag(Snapped(p));
            Marquee = null;
            return;
        }

        // Drawing tools.
        SelectedID = null;
        s.Checkpoint();
        var zero = new RectD(p.X, p.Y, 0, 0);
        Annotation a;
        switch (tool)
        {
            case Tool.Arrow: a = NewAnnotation(new ArrowKind(p, p, null, ArrowHead.Solid, false)); break;
            case Tool.Line: a = NewAnnotation(new LineKind(p, p)); break;
            case Tool.Rect: a = NewAnnotation(new RectKind(zero)); break;
            case Tool.Oval: a = NewAnnotation(new OvalKind(zero)); break;
            case Tool.Spotlight: a = NewAnnotation(new SpotlightKind(zero, false, 5)); break;
            case Tool.Freehand: a = NewAnnotation(new FreehandKind([p], false, 1)); break;
            case Tool.Highlighter: a = NewAnnotation(new HighlighterKind([p], false)); break;
            case Tool.Counter:
                int n = s.Document.CounterNext;
                s.Document.CounterNext = Math.Min(99, n + 1);
                a = NewAnnotation(new CounterKind(p, n, null));
                break;
            case Tool.Magnifier:
                double rad = 60 * Ppp;
                var src = new RectD(p.X - rad / 3, p.Y - rad / 3, rad * 2 / 3, rad * 2 / 3);
                a = NewAnnotation(new MagnifierKind(src, p, rad)) with { Color = new RGBAColor(1, 1, 1) };
                break;
            case Tool.Text:
                double fs = FontSizeFor(Prefs.StrokeWidth);
                var (bw, bh) = AnnotationDrawer.BubbleSize("", fs);
                a = NewAnnotation(new TextKind(new RectD(p.X, p.Y - bh / 2, bw, bh), "", fs, null));
                break;
            default: return;
        }
        s.Document.Annotations.Add(a);
        SelectedID = a.Id;
        drag = new CreateDrag(a.Id, p);
        if (tool == Tool.Text)
        {
            drag = null;
            ReleaseMouseCapture();
            BeginEditing(a.Id);
        }
        InvalidateVisual();
    }

    double FontSizeFor(double width) => 14 * Ppp * Math.Max(1, width / 4);

    void Dragged(Point v, PointD p)
    {
        if (session is not { } s) return;
        var mods = Keyboard.Modifiers;
        bool shift = mods.HasFlag(ModifierKeys.Shift);
        switch (drag)
        {
            case PanDrag pd:
                origin = new Point(pd.Origin0.X + v.X - pd.Start.X, pd.Origin0.Y + v.Y - pd.Start.Y);
                AfterViewChange();
                return;
            case ZoomRectDrag z:
                drag = z with { Current = p };
                break;
            case MarqueeNewDrag mn:
            {
                p = Snapped(p);
                double w = p.X - mn.Start.X, h = p.Y - mn.Start.Y;
                if (shift) { double sq = Math.Max(Math.Abs(w), Math.Abs(h)); w = sq * (w < 0 ? -1 : 1); h = sq * (h < 0 ? -1 : 1); }
                marquee = IntRect.From(new RectD(mn.Start.X, mn.Start.Y, w, h).Standardized).Clamped(s.Base.Width, s.Base.Height);
                contrastCache = null;
                break;
            }
            case MarqueeHandleDrag mh:
            {
                p = Snapped(p);
                var o = mh.Original;
                double x0 = o.MinX, y0 = o.MinY, x1 = o.MaxX, y1 = o.MaxY;
                int i = mh.Handle;
                if (i is 0 or 6 or 7) x0 = p.X;
                if (i is 2 or 3 or 4) x1 = p.X;
                if (i is 0 or 1 or 2) y0 = p.Y;
                if (i is 4 or 5 or 6) y1 = p.Y;
                marquee = IntRect.From(new RectD(Math.Min(x0, x1), Math.Min(y0, y1), Math.Abs(x1 - x0), Math.Abs(y1 - y0))).Clamped(s.Base.Width, s.Base.Height);
                contrastCache = null;
                if (p.DistanceTo(mh.Start) * Zoom > 2) drag = mh with { Moved = true };
                break;
            }
            case MoveDrag md:
            {
                double dx = p.X - md.Start.X, dy = p.Y - md.Start.Y;
                if (shift) { if (Math.Abs(dx) > Math.Abs(dy)) dy = 0; else dx = 0; }
                var moved = md.Original.Translate(dx, dy);
                if (Prefs.Snapping) moved = SnapMove(moved);
                s.Replace(md.Id, _ => moved);
                break;
            }
            case HandleDrag hd:
                s.Replace(hd.Id, a =>
                {
                    var q = p;
                    if ((shift || Prefs.Snapping) && a.Kind is ArrowKind ak && hd.Handle < 2)
                        q = Snap45(hd.Handle == 0 ? ak.End : ak.Start, p, shift);
                    return a.MoveHandle(hd.Handle, q);
                });
                break;
            case CreateDrag cd:
                s.Replace(cd.Id, a => UpdateCreation(a, cd.Start, p, mods));
                break;
        }
        LayoutMarqueeBar();
        InvalidateVisual();
        Delegate?.CanvasStatusChanged(this);
    }

    protected override void OnMouseLeftButtonUp(MouseButtonEventArgs e)
    {
        ReleaseMouseCapture();
        if (session is not { } s) return;
        var p = ToImage(e.GetPosition(this));
        var d = drag;
        drag = null;
        switch (d)
        {
            case ZoomRectDrag z:
            {
                var r = RectD.FromPoints(z.Start, p);
                if (r.Width * Zoom < 4) SetZoom(Zoom * 2, e.GetPosition(this)); else ZoomTo(r, 0);
                break;
            }
            case MarqueeNewDrag:
                if (marquee is not { } m || (m.Width <= 1 && m.Height <= 1)) { Marquee = null; break; }
                if (Keyboard.Modifiers.HasFlag(ModifierKeys.Alt)) Marquee = ImageAnalysis.Balanced(s.Pixels, m);
                Delegate?.CanvasSelectionChanged(this);
                break;
            case MarqueeHandleDrag mh:
                if (!mh.Moved && mh.Handle is 1 or 3 or 5 or 7)
                {
                    var edge = mh.Handle == 1 ? Edge.Top : mh.Handle == 3 ? Edge.Right : mh.Handle == 5 ? Edge.Bottom : Edge.Left;
                    Marquee = ImageAnalysis.AdjustEdge(s.Pixels, mh.Original, edge);
                }
                activeCorner = null;
                Delegate?.CanvasSelectionChanged(this);
                break;
            case MoveDrag or HandleDrag:
                s.DiscardCheckpointIfUnchanged();
                SessionChanged();
                break;
            case CreateDrag cd:
                FinishCreation(cd.Id, cd.Start, p);
                SessionChanged();
                break;
        }
        UpdateCursor();
        LayoutMarqueeBar();
        InvalidateVisual();
    }

    protected override void OnMouseWheel(MouseWheelEventArgs e)
    {
        e.Handled = true;
        if (rulerAxis != null)
        {
            Prefs.RulerSensitivity += Math.Sign(e.Delta);
            InvalidateVisual();
            return;
        }
        var v = e.GetPosition(this);
        var mods = Keyboard.Modifiers;
        // Precision touchpads send small deltas: two-finger scrolling pans, as on a Mac trackpad.
        bool touchpad = e.Delta % 120 != 0;
        if ((touchpad || mods.HasFlag(ModifierKeys.Shift)) && !mods.HasFlag(ModifierKeys.Control))
        {
            if (mods.HasFlag(ModifierKeys.Shift)) origin.X += e.Delta / 2.0; else origin.Y += e.Delta / 2.0;
            AfterViewChange();
            return;
        }
        SetZoom(Zoom * Math.Pow(1.25, e.Delta / 120.0), v);
    }

    /// Horizontal touchpad scrolling arrives as WM_MOUSEHWHEEL, forwarded by the editor window.
    public void HorizontalWheel(int delta)
    {
        origin.X -= delta / 2.0;
        AfterViewChange();
    }

    void DoubleClick(Annotation a)
    {
        switch (a.Kind)
        {
            case ArrowKind k:
                var all = Enum.GetValues<ArrowHead>();
                int i = Array.IndexOf(all, k.Head);
                // Cycle: each head single, then each head double.
                var next = i + 1 < all.Length ? (all[i + 1], k.Double) : (all[0], !k.Double);
                session!.Edit(s => s.Replace(a.Id, x => x with { Kind = k with { Head = next.Item1, Double = next.Item2 } }));
                break;
            case TextKind:
                BeginEditing(a.Id);
                break;
        }
    }

    PointD Snap45(PointD a, PointD b, bool force)
    {
        var s = Core.Geometry.Snap45(a, b);
        if (force) return s;
        // Soft snap: only when within a few screen points.
        return s.DistanceTo(b) * Zoom < 6 ? s : b;
    }

    /// Snaps an object's centre and edges to the image's centre lines and edges.
    Annotation SnapMove(Annotation a)
    {
        var b = a.Bounds;
        if (b.IsNull) return a;
        var img = session!.Document.ImageRect;
        double t = 6 / Zoom, dx = 0, dy = 0;
        foreach (var (v, target) in new[] { (b.MidX, img.MidX), (b.MinX, img.MinX), (b.MaxX, img.MaxX) })
            if (Math.Abs(v - target) < t) { dx = target - v; break; }
        foreach (var (v, target) in new[] { (b.MidY, img.MidY), (b.MinY, img.MinY), (b.MaxY, img.MaxY) })
            if (Math.Abs(v - target) < t) { dy = target - v; break; }
        return dx != 0 || dy != 0 ? a.Translate(dx, dy) : a;
    }

    Annotation UpdateCreation(Annotation a, PointD start, PointD p, ModifierKeys mods)
    {
        bool shift = mods.HasFlag(ModifierKeys.Shift), alt = mods.HasFlag(ModifierKeys.Alt);
        RectD Rect()
        {
            double w = p.X - start.X, h = p.Y - start.Y;
            if (shift) { double s = Math.Max(Math.Abs(w), Math.Abs(h)); w = s * (w < 0 ? -1 : 1); h = s * (h < 0 ? -1 : 1); }
            if (alt) return new RectD(start.X - Math.Abs(w), start.Y - Math.Abs(h), Math.Abs(w) * 2, Math.Abs(h) * 2);
            return new RectD(start.X, start.Y, w, h).Standardized;
        }
        AnnotationKind kind = a.Kind switch
        {
            ArrowKind k => k with { Start = start, End = Snap45(start, p, shift), Control = null },
            LineKind => new LineKind(start, Snap45(start, p, shift)),
            RectKind => new RectKind(Rect()),
            OvalKind => new OvalKind(Rect()),
            SpotlightKind k => k with { Rect = Rect() },
            FreehandKind k => k with { Points = [.. k.Points, p] },
            HighlighterKind k => k with { Points = shift ? [k.Points[0], new PointD(p.X, k.Points[0].Y)] : [.. k.Points, p] },
            CounterKind k => k with { Pointer = p.DistanceTo(k.Center) > 4 ? p : null },
            MagnifierKind k => k with { Center = p },
            var k => k,
        };
        return a with { Kind = kind };
    }

    void FinishCreation(Guid id, PointD start, PointD end)
    {
        var s = session!;
        int i = s.IndexOf(id);
        if (i < 0) return;
        var a = s.Document.Annotations[i];
        bool tiny = start.DistanceTo(end) * Zoom < 3;
        switch (a.Kind)
        {
            case ArrowKind or LineKind or RectKind or OvalKind or SpotlightKind when tiny:
                s.Document.Annotations.RemoveAt(i);
                SelectedID = null;
                s.DiscardCheckpointIfUnchanged();
                break;
            case MagnifierKind m when tiny:
                s.Document.Annotations[i] = a with { Kind = m with { Center = new PointD(m.Center.X + m.Radius * 1.4, m.Center.Y - m.Radius * 1.4) } };
                break;
        }
    }

    // Text editing

    public void BeginEditing(Guid id)
    {
        if (session?.Find(id) is not { Kind: TextKind t } a) return;
        editingID = id;
        SelectedID = id;
        var fg = AnnotationDrawer.TextColor(a.Color);
        textBox = new TextBox
        {
            Text = t.Text,
            AcceptsReturn = true,
            BorderThickness = new Thickness(0),
            Background = new SolidColorBrush(ImageUtil.Wpf(a.Color)),
            Foreground = new SolidColorBrush(Color.FromArgb(fg.Alpha, fg.Red, fg.Green, fg.Blue)),
            CaretBrush = new SolidColorBrush(Color.FromArgb(fg.Alpha, fg.Red, fg.Green, fg.Blue)),
            FontFamily = new FontFamily(Fonts.Family),
            FontWeight = FontWeights.SemiBold,
            TextWrapping = TextWrapping.NoWrap,
            MinWidth = 10,
            MinHeight = 0,
            VerticalContentAlignment = VerticalAlignment.Top,
        };
        textBox.TextChanged += (_, _) => LayoutTextBox();
        textBox.PreviewKeyDown += (_, e) =>
        {
            if (e.Key == Key.Escape || (e.Key == Key.Return && !Keyboard.Modifiers.HasFlag(ModifierKeys.Shift)))
            {
                e.Handled = true;
                CommitText();
            }
        };
        Children.Add(textBox);
        LayoutTextBox();
        InvalidateVisual();
        Dispatcher.BeginInvoke(() => { textBox?.Focus(); textBox?.SelectAll(); }, DispatcherPriority.Input);
    }

    void LayoutTextBox()
    {
        if (textBox == null || session?.Find(editingID) is not { Kind: TextKind t }) return;
        var (w, h) = AnnotationDrawer.BubbleSize(textBox.Text, t.FontSize);
        var r = ToView(new RectD(t.Frame.X, t.Frame.Y, w, h));
        double fs = t.FontSize * Zoom;
        textBox.FontSize = Math.Max(1, fs);
        textBox.Padding = new Thickness(Math.Max(0, fs * 0.55 - 2), Math.Max(0, fs * 0.35 - 1), 0, 0);
        textBox.Width = r.Width + fs;
        textBox.Height = r.Height + 2;
        SetLeft(textBox, r.X);
        SetTop(textBox, r.Y);
    }

    public void CommitText()
    {
        if (textBox is not { } tb || editingID is not { } id || session is not { } s) return;
        var text = tb.Text.Replace("\r\n", "\n");
        Children.Remove(tb);
        textBox = null;
        editingID = null;
        int i = s.IndexOf(id);
        if (i >= 0 && s.Document.Annotations[i].Kind is TextKind t)
        {
            if (string.IsNullOrWhiteSpace(text))
            {
                s.Document.Annotations.RemoveAt(i);
                SelectedID = null;
                s.DiscardCheckpointIfUnchanged();
            }
            else
            {
                var (w, h) = AnnotationDrawer.BubbleSize(text, t.FontSize);
                s.Document.Annotations[i] = s.Document.Annotations[i] with { Kind = t with { Frame = new RectD(t.Frame.X, t.Frame.Y, w, h), Text = text } };
            }
        }
        Focus();
        SessionChanged();
    }

    public bool IsEditingText => editingID != null;

    // Keyboard

    static Key Real(KeyEventArgs e) => e.Key == Key.System ? e.SystemKey : e.Key;

    static int? Digit(Key k) => k switch
    {
        >= Key.D0 and <= Key.D9 => k - Key.D0,
        >= Key.NumPad0 and <= Key.NumPad9 => k - Key.NumPad0,
        _ => null,
    };

    protected override void OnPreviewKeyDown(KeyEventArgs e)
    {
        // Tab would move focus away; here it is the pipette.
        if (e.Key == Key.Tab && editingID == null && !Keyboard.Modifiers.HasFlag(ModifierKeys.Control))
        {
            e.Handled = true;
            Pipette(Keyboard.Modifiers.HasFlag(ModifierKeys.Shift));
        }
        base.OnPreviewKeyDown(e);
    }

    protected override void OnKeyDown(KeyEventArgs e)
    {
        if (session is not { } s || editingID != null) return;
        var key = Real(e);
        var mods = Keyboard.Modifiers;
        bool shift = mods.HasFlag(ModifierKeys.Shift), ctrl = mods.HasFlag(ModifierKeys.Control), alt = mods.HasFlag(ModifierKeys.Alt);
        // Ctrl+Alt is AltGr: those keys type characters, handled in OnTextInput.
        if (ctrl && alt) return;

        switch (key)
        {
            case Key.Left or Key.Right or Key.Up or Key.Down:
                ArrowKey(key, shift, ctrl, alt);
                e.Handled = true;
                return;
            case Key.Return:
                if (ctrl) CommandReturn();
                else if (marquee != null) Delegate?.CanvasPerform(this, EditorAction.Crop);
                e.Handled = true;
                return;
            case Key.Delete or Key.Back:
                if (selectedID is { } id)
                {
                    s.Edit(x => x.Document.Annotations.RemoveAll(a => a.Id == id));
                    SelectedID = null;
                }
                else if (marquee != null) Delegate?.CanvasPerform(this, shift ? EditorAction.EraseText : EditorAction.Erase);
                e.Handled = true;
                return;
            case Key.Escape:
                Escape();
                e.Handled = true;
                return;
            case Key.F2:
                Delegate?.CanvasPerform(this, EditorAction.Upload);
                e.Handled = true;
                return;
        }
        if (e.IsRepeat && key is Key.D1 or Key.D2 or Key.Z or Key.Space or Key.S or Key.D) { e.Handled = true; return; }

        if (alt && !ctrl && key is Key.S or Key.D)
        {
            held.Add(key);
            var p = CursorImage ?? PointD.Zero;
            guidePreview = (key == Key.S, key == Key.S ? (int)p.X : (int)p.Y);
            InvalidateVisual();
            e.Handled = true;
            return;
        }
        if (ctrl || alt) return;

        // Digits go to the selected object first.
        if (!shift && Digit(key) is int d && SelectedAnnotation is { } sel)
        {
            switch (sel.Kind)
            {
                case SpotlightKind sp when d >= 1:
                    s.Edit(x => x.Replace(sel.Id, a => a with { Kind = sp with { Darkness = d } }));
                    e.Handled = true;
                    return;
                case CounterKind ck:
                    counterBuffer += d.ToString();
                    if (counterBuffer.Length > 2) counterBuffer = counterBuffer[^1..];
                    int v = Math.Min(99, int.TryParse(counterBuffer, out var parsed) ? parsed : d);
                    s.Edit(x =>
                    {
                        x.Replace(sel.Id, a => a with { Kind = ck with { Value = v } });
                        x.Document.CounterNext = Math.Min(99, v + 1);
                    });
                    counterTimer.Stop();
                    counterTimer.Start();
                    e.Handled = true;
                    return;
                case OverlayKind ok when d == 5:
                    s.Edit(x => x.Replace(sel.Id, a => a with { Kind = ok with { Opacity = ok.Opacity < 0.99 ? 1 : 0.5 } }));
                    e.Handled = true;
                    return;
            }
        }

        e.Handled = true;
        switch (key)
        {
            case Key.D1 or Key.D2 when !shift:
                held.Add(key);
                rulerAxis = key == Key.D1 ? Axis.Vertical : Axis.Horizontal;
                if (CursorImage is { } cp) rulerPoint = ((int)Math.Floor(cp.X), (int)Math.Floor(cp.Y));
                InvalidateVisual();
                break;
            case Key.Z: held.Add(Key.Z); break;
            case Key.Space:
                held.Add(Key.Space);
                UpdateCursor();
                break;
            case Key.A:
                if (marquee is { } m) Marquee = ImageAnalysis.AutoAdjust(s.Pixels, m); else { Tool = Tool.Arrow; SelectedID = null; }
                break;
            case Key.B when marquee != null:
                Delegate?.CanvasPerform(this, shift ? EditorAction.PixelateText : EditorAction.Pixelate);
                break;
            case Key.Q or Key.W:
                if (marquee is not { } mq) break;
                activeCorner = key == Key.Q ? 0 : 1;
                var corner = key == Key.Q ? new PointD(mq.MinX, mq.MinY) : new PointD(mq.MaxX, mq.MaxY);
                Zoom = 8 / Backing;
                Center(corner);
                break;
            case Key.C:
                if (marquee is { } mc && ImageAnalysis.AverageColor(s.Pixels, mc) is { } avg) CopyColor(avg, "Average");
                else { Tool = Tool.Counter; SelectedID = null; }
                break;
            case Key.I:
                if (marquee is { } mi) s.Edit(x => x.Document.Annotations.Add(Annotation.Make(new SizeImprintKind(mi.ToRect(), SizeLabel(mi.Width, mi.Height)), new RGBAColor(0.93, 0.2, 0.2), 1)));
                break;
            case Key.P: Delegate?.CanvasPerform(this, EditorAction.Pin); break;
            default:
                if (!shift && KeyBindings.ToolFor(key) is { } t) { Tool = t; SelectedID = null; }
                else e.Handled = false;
                break;
        }
    }

    /// Characters whose keys differ between layouts ([ ] { } ? on a German keyboard need AltGr or Shift).
    protected override void OnTextInput(TextCompositionEventArgs e)
    {
        base.OnTextInput(e);
        if (session is not { } s || editingID != null || e.Handled) return;
        switch (e.Text)
        {
            case "?":
                Delegate?.CanvasPerform(this, EditorAction.Help);
                e.Handled = true;
                break;
            case "[" or "]" or "{" or "}":
                if (marquee is not { } m) return;
                int step = e.Text is "{" or "}" || Keyboard.Modifiers.HasFlag(ModifierKeys.Shift) && !Keyboard.Modifiers.HasFlag(ModifierKeys.Alt) ? 10 : 1;
                bool grow = e.Text is "]" or "}";
                Marquee = m.Inset(grow ? -step : step).Clamped(s.Base.Width, s.Base.Height);
                e.Handled = true;
                break;
        }
    }

    protected override void OnKeyUp(KeyEventArgs e)
    {
        var key = Real(e);
        held.Remove(key);
        switch (key)
        {
            case Key.D1 or Key.D2:
                if (!held.Contains(Key.D1) && !held.Contains(Key.D2)) { rulerAxis = null; rulerPoint = null; }
                break;
            case Key.S or Key.D:
                if (!held.Contains(Key.S) && !held.Contains(Key.D)) guidePreview = null;
                break;
            case Key.LeftAlt or Key.RightAlt:
                if (guidePreview != null) { guidePreview = null; held.Remove(Key.S); held.Remove(Key.D); }
                e.Handled = true;   // keep Alt from activating the menu bar
                break;
            case Key.Space:
                UpdateCursor();
                break;
        }
        if (rulerAxis != null && key is Key.LeftAlt or Key.RightAlt) InvalidateVisual();
        InvalidateVisual();
    }

    protected override void OnLostKeyboardFocus(KeyboardFocusChangedEventArgs e)
    {
        base.OnLostKeyboardFocus(e);
        if (textBox != null && e.NewFocus == textBox) return;
        held.Clear();
        rulerAxis = null; rulerPoint = null; guidePreview = null;
        UpdateCursor();
        InvalidateVisual();
    }

    void ArrowKey(Key key, bool shift, bool ctrl, bool alt)
    {
        int step = shift ? 10 : 1;
        var (dx, dy) = key switch { Key.Left => (-1, 0), Key.Right => (1, 0), Key.Down => (0, 1), _ => (0, -1) };
        var s = session!;
        if (rulerPoint is var (rx, ry) && rulerAxis != null)
        {
            rulerPoint = (rx + dx * step, ry + dy * step);
            InvalidateVisual();
            return;
        }
        if (SelectedAnnotation is { } a)
        {
            if (alt && a.Kind is FreehandKind f && dx == 0)
            {
                double ns = Math.Clamp(f.Smoothing + (dy < 0 ? 1 : -1), 0, 12);
                s.Edit(x => x.Replace(a.Id, y => y with { Kind = f with { Smoothing = ns } }));
                Delegate?.CanvasToast(this, $"Smoothing {(int)ns}");
                return;
            }
            s.Edit(x => x.Replace(a.Id, y => y.Translate(dx * step, dy * step)));
            return;
        }
        if (marquee is not { } m) return;
        m = ctrl ? m with { Width = Math.Max(1, m.Width + dx * step), Height = Math.Max(1, m.Height + dy * step) }
                 : m with { X = m.X + dx * step, Y = m.Y + dy * step };
        Marquee = m.Clamped(s.Base.Width, s.Base.Height);
    }

    void CommandReturn()
    {
        if (SelectedAnnotation is not { } a) return;
        var s = session!;
        switch (a.Kind)
        {
            case RulerKind r:
                s.Edit(x => x.Replace(a.Id, y => y with { Kind = new ArrowKind(r.Start, r.End, null, ArrowHead.Solid, true), StrokeWidth = 2 }));
                break;
            case FreehandKind f:
                s.Edit(x => x.Replace(a.Id, y => y with { Kind = f with { Variability = !f.Variability } }));
                Delegate?.CanvasToast(this, f.Variability ? "Uniform stroke" : "Variable stroke");
                break;
            case HighlighterKind h:
                s.Edit(x => x.Replace(a.Id, y => y with { Kind = h with { SquareCap = !h.SquareCap } }));
                break;
        }
    }

    void Escape()
    {
        if (editingID != null) { CommitText(); return; }
        if (drag != null) { drag = null; ReleaseMouseCapture(); InvalidateVisual(); return; }
        if (activeCorner != null) { activeCorner = null; InvalidateVisual(); return; }
        if (tool != Tool.Select) { Tool = Tool.Select; return; }
        if (selectedID != null) { SelectedID = null; return; }
        if (marquee != null) { Marquee = null; return; }
        Delegate?.CanvasPerform(this, EditorAction.Escape);
    }

    void Pipette(bool darkest)
    {
        if (CursorImage is not { } p || session is not { } s) return;
        int x = (int)Math.Floor(p.X), y = (int)Math.Floor(p.Y);
        var px = s.Pixels;
        if (!px.Contains(x, y)) return;
        var c = darkest ? ImageAnalysis.DarkestNear(px, x, y) ?? px.Pixel(x, y) : px.Pixel(x, y);
        CopyColor(c, darkest ? "Text colour" : "Colour");
    }

    public void CopyColor(RGB8 c, string what)
    {
        var hex = ColorMath.Hex(c);
        Output.CopyString(hex);
        Delegate?.CanvasToast(this, $"{what} {hex} copied · rgb({c.R}, {c.G}, {c.B}) · {ColorMath.Oklch(c).Css}");
    }

    // Editing helpers used by the window

    public void ApplyStyle(RGBAColor? color = null, double? width = null, FillMode? fill = null, bool? dashed = null, bool? handDrawn = null)
    {
        if (selectedID is not { } id || session is not { } s) return;
        s.Edit(x => x.Replace(id, a =>
        {
            if (color is { } c) a = a with { Color = c };
            if (width is { } w) a = a with { StrokeWidth = w };
            if (fill is { } f) a = a with { Fill = f };
            if (dashed is { } d) a = a with { Dashed = d };
            if (handDrawn is { } h) a = a with { HandDrawnSeed = h ? a.HandDrawnSeed ?? SeededRandom.RandomSeed() : null };
            if (width is { } w2 && a.Kind is TextKind t)
            {
                double fs = FontSizeFor(w2);
                var (bw, bh) = AnnotationDrawer.BubbleSize(t.Text, fs);
                a = a with { Kind = t with { FontSize = fs, Frame = new RectD(t.Frame.X, t.Frame.Y, bw, bh) } };
            }
            return a;
        }));
    }

    public void RerollHandDrawn()
    {
        if (selectedID is { } id) session?.Edit(x => x.Replace(id, a => a with { HandDrawnSeed = SeededRandom.RandomSeed() }));
    }

    public void DuplicateSelected()
    {
        if (SelectedAnnotation is not { } a || session is not { } s) return;
        var copy = a.Translate(16 * Ppp, 16 * Ppp) with { Id = Guid.NewGuid() };
        s.Edit(x => x.Document.Annotations.Add(copy));
        SelectedID = copy.Id;
    }

    public void DeleteSelected()
    {
        if (selectedID is { } id) session?.Edit(x => x.Document.Annotations.RemoveAll(a => a.Id == id));
    }

    public void PasteImage(SKImage image)
    {
        if (session is not { } s) return;
        var c = ToImage(new Point(ActualWidth / 2, ActualHeight / 2));
        var oid = Guid.NewGuid();
        var f = new RectD(Math.Round(c.X - image.Width / 2.0), Math.Round(c.Y - image.Height / 2.0), image.Width, image.Height);
        var a = Annotation.Make(new OverlayKind(oid, f, 1), RGBAColor.Palette[6], 0);
        s.Edit(x =>
        {
            x.Overlays[oid] = image;
            x.Document.Annotations.Add(a);
        });
        SelectedID = a.Id;
    }

    public void ToggleContrastMode()
    {
        Prefs.ContrastMode = Prefs.ContrastMode == ContrastMode.Wcag ? ContrastMode.Apca : ContrastMode.Wcag;
        contrastCache = null;
        InvalidateVisual();
    }

    public void Refresh()
    {
        contrastCache = null;
        InvalidateVisual();
    }

    void SessionChanged()
    {
        contrastCache = null;
        if (selectedID is { } id && session?.Find(id) == null) selectedID = null;
        LayoutMarqueeBar();
        InvalidateVisual();
        Delegate?.CanvasStatusChanged(this);
        Delegate?.CanvasSelectionChanged(this);
    }

    // Marquee action bar

    Border BuildMarqueeBar()
    {
        var stack = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(3) };
        void Add(string glyph, string tip, Action run)
        {
            var b = Icons.Button(glyph, tip, run, 14);
            b.Foreground = Brushes.White;
            b.Width = 30;
            b.Height = 28;
            b.Padding = new Thickness(0);
            stack.Children.Add(b);
        }
        Add(Icons.Crop, "Crop (Enter)", () => Delegate?.CanvasPerform(this, EditorAction.Crop));
        Add("", "Copy text (Ctrl+T)", () => Delegate?.CanvasPerform(this, EditorAction.Ocr));
        Add("", "Imprint size (I)", () =>
        {
            if (marquee is { } m) session?.Edit(x => x.Document.Annotations.Add(Annotation.Make(new SizeImprintKind(m.ToRect(), SizeLabel(m.Width, m.Height)), new RGBAColor(0.93, 0.2, 0.2), 1)));
        });
        Add("", "Pixelate (B)", () => Delegate?.CanvasPerform(this, EditorAction.Pixelate));
        Add("", "Pixelate text only (Shift+B)", () => Delegate?.CanvasPerform(this, EditorAction.PixelateText));
        Add("", "Erase (Delete)", () => Delegate?.CanvasPerform(this, EditorAction.Erase));
        Add("", "Erase text only (Shift+Delete)", () => Delegate?.CanvasPerform(this, EditorAction.EraseText));
        Add("", "Auto-adjust (A)", () => { if (marquee is { } m && session != null) Marquee = ImageAnalysis.AutoAdjust(session.Pixels, m); });
        Add("", "Add 8 px padding", () => { if (marquee is { } m && session != null) Marquee = ImageAnalysis.Pad(m, 8, session.Base.Width, session.Base.Height); });
        Add(Icons.Pin, "Pin selection (P)", () => Delegate?.CanvasPerform(this, EditorAction.Pin));
        return new Border
        {
            Child = stack,
            CornerRadius = new CornerRadius(7),
            Background = new SolidColorBrush(Color.FromArgb(230, 32, 32, 32)),
            BorderBrush = new SolidColorBrush(Color.FromArgb(60, 255, 255, 255)),
            BorderThickness = new Thickness(1),
        };
    }

    public void LayoutMarqueeBar()
    {
        if (marquee is not { IsEmpty: false } m || drag != null)
        {
            marqueeBar.Visibility = Visibility.Collapsed;
            return;
        }
        marqueeBar.Visibility = Visibility.Visible;
        marqueeBar.Measure(new Size(double.PositiveInfinity, double.PositiveInfinity));
        var size = marqueeBar.DesiredSize;
        var r = ToView(m.ToRect());
        double y = r.Bottom + 8;
        if (y + size.Height > ActualHeight - 4) y = r.Top - size.Height - 30;
        if (y < 4) y = r.Bottom - size.Height - 8;
        SetLeft(marqueeBar, Math.Min(Math.Max(4, r.X + r.Width / 2 - size.Width / 2), Math.Max(4, ActualWidth - size.Width - 4)));
        SetTop(marqueeBar, y);
    }
}
