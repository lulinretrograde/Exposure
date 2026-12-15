using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using Exposure.Core;
using SkiaSharp;
using static Exposure.Native;

namespace Exposure;

abstract record SelectionResult
{
    /// `Rect` is in monitor-local physical pixels. `Frozen` is set when the screen was frozen.
    public sealed record Area(IntRect Rect, Monitor Monitor, SKImage? Frozen) : SelectionResult;
    public sealed record Window(WindowInfo Info, Monitor Monitor, SKImage? Frozen) : SelectionResult;
    public sealed record Cancelled : SelectionResult;
    internal sealed record ToggleLive : SelectionResult;
}

enum SelectorMode { Area, Window }

/// Full-screen overlay for picking an area or a window on the monitor under the cursor.
/// By default the screen is frozen first (menus and tooltips stay put); Space twice switches to the live mode.
static class AreaSelector
{
    static SelectorWindow? active;
    public static bool IsActive => active != null;

    public static async Task<SelectionResult> Select(SelectorMode mode, string? hint = null)
    {
        if (active != null) return new SelectionResult.Cancelled();
        var monitor = Screens.UnderCursor();
        bool live = mode == SelectorMode.Area && Prefs.LegacyArea;
        while (true)
        {
            SKImage? frozen = null;
            if (!live)
            {
                try { frozen = Screens.CaptureRect(monitor.Bounds); } catch { live = mode == SelectorMode.Area; }
            }
            var windows = mode == SelectorMode.Window ? Screens.Windows(monitor) : [];
            var tcs = new TaskCompletionSource<SelectionResult>();
            var w = new SelectorWindow(monitor, mode, frozen, windows, hint, r => tcs.TrySetResult(r));
            active = w;
            w.Show();
            var result = await tcs.Task;
            w.Close();
            active = null;
            if (result is SelectionResult.ToggleLive) { live = !live; continue; }
            return result;
        }
    }
}

sealed class SelectorWindow : System.Windows.Window
{
    readonly Monitor monitor;
    readonly SelectorMode mode;
    readonly SKImage? frozen;
    readonly PixelBuffer? frozenPixels;
    readonly List<WindowInfo> windows;
    readonly string? hint;
    readonly Action<SelectionResult> done;
    readonly SelectorOverlay overlay;
    readonly Image? image;
    bool finished;

    // State in monitor-local physical pixels.
    internal Point cursor;
    internal Point? anchor;
    internal Rect? rect;
    internal bool loupe = true;
    internal Point? zoomAnchor;   // set while Z is held
    internal int? hovered;
    Point? decoupledAt;           // real cursor parked here while the virtual one moves slowly
    double lastSpace;

    public SelectorWindow(Monitor monitor, SelectorMode mode, SKImage? frozen, List<WindowInfo> windows, string? hint, Action<SelectionResult> done)
    {
        this.monitor = monitor;
        this.mode = mode;
        this.frozen = frozen;
        this.windows = windows;
        this.hint = hint;
        this.done = done;
        frozenPixels = frozen != null ? ImageUtil.ToPixels(frozen) : null;
        WindowStyle = WindowStyle.None;
        ResizeMode = ResizeMode.NoResize;
        ShowInTaskbar = false;
        Topmost = true;
        AllowsTransparency = frozen == null;
        Background = frozen == null ? new SolidColorBrush(Color.FromArgb(1, 0, 0, 0)) : Brushes.Black;
        Left = -32000; Top = -32000; Width = 10; Height = 10;
        Cursor = mode == SelectorMode.Area ? Cursors.None : Cursors.Arrow;
        var grid = new Grid();
        if (frozen != null)
        {
            image = new Image { Source = ImageUtil.ToBitmapSource(frozen), Stretch = Stretch.Fill };
            RenderOptions.SetBitmapScalingMode(image, BitmapScalingMode.NearestNeighbor);
            grid.Children.Add(image);
        }
        overlay = new SelectorOverlay(this);
        grid.Children.Add(overlay);
        Content = grid;
        var (cx, cy) = CursorPosition();
        cursor = new Point(cx - monitor.Bounds.Left, cy - monitor.Bounds.Top);
        UpdateHover();
    }

    internal double Scale => monitor.Scale;
    internal Monitor Monitor => monitor;
    internal PixelBuffer? FrozenPixels => frozenPixels;
    internal SelectorMode Mode => mode;
    internal List<WindowInfo> Windows => windows;
    internal string? Hint => hint;
    internal bool IsFrozen => frozen != null;
    internal double WidthPx => monitor.Bounds.Width;
    internal double HeightPx => monitor.Bounds.Height;

    protected override void OnSourceInitialized(EventArgs e)
    {
        base.OnSourceInitialized(e);
        var hwnd = new WindowInteropHelper(this).Handle;
        MakeToolWindow(hwnd, false);
        ExcludeFromCapture(hwnd);
        var b = monitor.Bounds;
        SetWindowPos(hwnd, HWND_TOPMOST, b.Left, b.Top, b.Width, b.Height, SWP_SHOWWINDOW);
    }

    protected override void OnContentRendered(EventArgs e)
    {
        base.OnContentRendered(e);
        Activate();
        SetForegroundWindow(new WindowInteropHelper(this).Handle);
        Keyboard.Focus(this);
    }

    protected override void OnDeactivated(EventArgs e)
    {
        base.OnDeactivated(e);
        // Another app took the foreground (for example a notification): give up rather than trap the user.
        Dispatcher.BeginInvoke(() => { if (!IsActive) Finish(new SelectionResult.Cancelled()); });
    }

    void Finish(SelectionResult r)
    {
        if (finished) return;
        finished = true;
        Recouple();
        done(r);
    }

    // Cursor handling

    static Point Snap(Point p) => new(Math.Round(p.X), Math.Round(p.Y));

    Point Clamp(Point p) => new(Math.Clamp(p.X, 0, WidthPx), Math.Clamp(p.Y, 0, HeightPx));

    void MoveCursor()
    {
        var (x, y) = CursorPosition();
        bool slow = Keyboard.Modifiers.HasFlag(ModifierKeys.Control);
        double? factor = zoomAnchor != null ? 0.1 : slow ? 0.2 : null;
        if (factor is { } f)
        {
            if (decoupledAt is not { } park)
            {
                decoupledAt = new Point(x, y);
                return;
            }
            double dx = x - park.X, dy = y - park.Y;
            if (dx == 0 && dy == 0) return;
            cursor = Clamp(new Point(cursor.X + dx * f, cursor.Y + dy * f));
            SetCursorPos((int)park.X, (int)park.Y);
        }
        else
        {
            if (decoupledAt != null) { Recouple(); return; }
            cursor = Clamp(new Point(x - monitor.Bounds.Left, y - monitor.Bounds.Top));
        }
    }

    /// Puts the system cursor back at the virtual cursor's position.
    void Recouple()
    {
        if (decoupledAt == null) return;
        decoupledAt = null;
        var p = Snap(cursor);
        SetCursorPos(monitor.Bounds.Left + (int)p.X, monitor.Bounds.Top + (int)p.Y);
    }

    internal Point CursorPx => Snap(cursor);

    void UpdateRect(bool shift)
    {
        if (anchor is not { } a) return;
        var c = CursorPx;
        double w = c.X - a.X, h = c.Y - a.Y;
        if (shift) { double s = Math.Max(Math.Abs(w), Math.Abs(h)); w = s * Math.Sign(w == 0 ? 1 : w); h = s * Math.Sign(h == 0 ? 1 : h); }
        rect = new Rect(new Point(a.X, a.Y), new Point(a.X + w, a.Y + h));
    }

    void UpdateHover()
    {
        if (mode != SelectorMode.Window) return;
        var c = CursorPx;
        int ax = monitor.Bounds.Left + (int)c.X, ay = monitor.Bounds.Top + (int)c.Y;
        int i = windows.FindIndex(w => ax >= w.Frame.Left && ax < w.Frame.Right && ay >= w.Frame.Top && ay < w.Frame.Bottom);
        hovered = i >= 0 ? i : null;
    }

    static bool Shift => Keyboard.Modifiers.HasFlag(ModifierKeys.Shift);

    // Events

    protected override void OnMouseMove(MouseEventArgs e)
    {
        MoveCursor();
        UpdateHover();
        if (anchor != null && e.LeftButton == MouseButtonState.Pressed && mode == SelectorMode.Area) UpdateRect(Shift);
        overlay.InvalidateVisual();
    }

    protected override void OnMouseLeftButtonDown(MouseButtonEventArgs e)
    {
        MoveCursor();
        if (mode == SelectorMode.Area) { anchor = CursorPx; rect = null; }
        CaptureMouse();
        overlay.InvalidateVisual();
    }

    protected override void OnMouseLeftButtonUp(MouseButtonEventArgs e)
    {
        ReleaseMouseCapture();
        MoveCursor();
        if (mode == SelectorMode.Window)
        {
            if (hovered is int i) Finish(new SelectionResult.Window(windows[i], monitor, frozen));
            return;
        }
        if (rect is { } r && r.Width >= 2 && r.Height >= 2) Finish(new SelectionResult.Area(ToInt(r), monitor, frozen));
        // A click without dragging takes the whole screen.
        else Finish(new SelectionResult.Area(new IntRect(0, 0, monitor.Bounds.Width, monitor.Bounds.Height), monitor, frozen));
    }

    static IntRect ToInt(Rect r) => IntRect.From(new RectD(r.X, r.Y, r.Width, r.Height));

    protected override void OnMouseRightButtonDown(MouseButtonEventArgs e) => Finish(new SelectionResult.Cancelled());

    protected override void OnKeyDown(KeyEventArgs e)
    {
        var key = e.Key == Key.System ? e.SystemKey : e.Key;
        e.Handled = true;
        int step = Shift ? 10 : 1;
        switch (key)
        {
            case Key.Escape: Finish(new SelectionResult.Cancelled()); return;
            case Key.Enter:
                if (rect is { } r && r.Width >= 1) Finish(new SelectionResult.Area(ToInt(r), monitor, frozen));
                return;
            case Key.Left or Key.A: Nudge(-step, 0); return;
            case Key.Right or Key.D: Nudge(step, 0); return;
            case Key.Down or Key.S: Nudge(0, step); return;
            case Key.Up or Key.W: Nudge(0, -step); return;
            case Key.L: loupe = !loupe; overlay.InvalidateVisual(); return;
            case Key.Z:
                if (!e.IsRepeat && frozen != null) { zoomAnchor = CursorPx; ApplyZoom(); }
                return;
            case Key.Space:
                if (e.IsRepeat || mode != SelectorMode.Area) return;
                double now = Environment.TickCount64 / 1000.0;
                if (now - lastSpace < 0.4) { lastSpace = 0; Finish(new SelectionResult.ToggleLive()); }
                else lastSpace = now;
                return;
            case Key.LeftShift or Key.RightShift:
                if (anchor != null) { UpdateRect(true); overlay.InvalidateVisual(); }
                return;
        }
    }

    protected override void OnKeyUp(KeyEventArgs e)
    {
        var key = e.Key == Key.System ? e.SystemKey : e.Key;
        if (key == Key.Z) { zoomAnchor = null; Recouple(); ApplyZoom(); }
        if (key is Key.LeftCtrl or Key.RightCtrl && zoomAnchor == null) Recouple();
        if (key is Key.LeftShift or Key.RightShift && anchor != null) { UpdateRect(false); overlay.InvalidateVisual(); }
    }

    void Nudge(double dx, double dy)
    {
        cursor = Clamp(new Point(CursorPx.X + dx, CursorPx.Y + dy));
        if (decoupledAt == null) SetCursorPos(monitor.Bounds.Left + (int)cursor.X, monitor.Bounds.Top + (int)cursor.Y);
        if (anchor != null && Mouse.LeftButton == MouseButtonState.Pressed) UpdateRect(Shift);
        UpdateHover();
        overlay.InvalidateVisual();
    }

    /// While Z is held the frozen image is drawn 10x around the anchor.
    void ApplyZoom()
    {
        if (image != null)
        {
            double s = DpiScale;
            image.RenderTransform = zoomAnchor is { } a ? new ScaleTransform(10, 10, a.X / s, a.Y / s) : Transform.Identity;
        }
        overlay.InvalidateVisual();
    }

    internal double DpiScale => VisualTreeHelper.GetDpi(this).DpiScaleX;
}

/// Everything drawn over the frozen screen: dimming, crosshair, size label, loupe and hint.
sealed class SelectorOverlay(SelectorWindow w) : FrameworkElement
{
    static readonly Typeface LabelFace = new(new FontFamily("Segoe UI"), FontStyles.Normal, FontWeights.SemiBold, FontStretches.Normal);

    /// Physical pixel to DIP, magnified around the zoom anchor while Z is held.
    Point D(Point p)
    {
        if (w.zoomAnchor is { } a) p = new Point(a.X + (p.X - a.X) * 10, a.Y + (p.Y - a.Y) * 10);
        double s = w.DpiScale;
        return new Point(p.X / s, p.Y / s);
    }

    Rect D(Rect r) => new(D(r.TopLeft), D(r.BottomRight));

    protected override void OnRender(DrawingContext dc)
    {
        double s = w.DpiScale;
        var bounds = new Rect(0, 0, ActualWidth, ActualHeight);
        double px = 1 / s;

        Rect? hole = null;
        string? holeLabel = null;
        if (w.Mode == SelectorMode.Window && w.hovered is int i)
        {
            var info = w.Windows[i];
            var f = info.Frame;
            var local = new Rect(f.Left - w.Monitor.Bounds.Left, f.Top - w.Monitor.Bounds.Top, f.Width, f.Height);
            hole = D(local);
            holeLabel = $"{(info.App.Length > 0 ? info.App : info.Title)}  {f.Width} × {f.Height}";
        }
        else if (w.rect is { } r)
        {
            hole = D(r);
            holeLabel = $"{(int)Math.Round(r.Width)} × {(int)Math.Round(r.Height)}";
        }

        var dim = new GeometryGroup { FillRule = FillRule.EvenOdd };
        dim.Children.Add(new RectangleGeometry(bounds));
        if (hole is { } h) dim.Children.Add(new RectangleGeometry(h));
        dc.DrawGeometry(new SolidColorBrush(Color.FromArgb((byte)(w.IsFrozen ? 77 : 38), 0, 0, 0)), null, dim);

        if (hole is { } hh)
        {
            dc.DrawRectangle(null, new Pen(Brushes.White, px), new Rect(hh.X - px / 2, hh.Y - px / 2, hh.Width + px, hh.Height + px));
            if (holeLabel != null) Label(dc, holeLabel, new Point(hh.X, hh.Y - 8), above: true);
        }

        var c = D(w.CursorPx);
        if (w.Mode == SelectorMode.Area)
        {
            // Hairline on the pixel grid with a dark halo so it shows on any background.
            double x = Math.Round(c.X * s) / s + px / 2, y = Math.Round(c.Y * s) / s + px / 2;
            var halo = new Pen(new SolidColorBrush(Color.FromArgb(110, 0, 0, 0)), 3 * px);
            var line = new Pen(new SolidColorBrush(Color.FromArgb(230, 255, 255, 255)), px);
            dc.DrawLine(halo, new Point(x, 0), new Point(x, ActualHeight));
            dc.DrawLine(halo, new Point(0, y), new Point(ActualWidth, y));
            dc.DrawLine(line, new Point(x, 0), new Point(x, ActualHeight));
            dc.DrawLine(line, new Point(0, y), new Point(ActualWidth, y));
            if (w.loupe && w.zoomAnchor == null && w.FrozenPixels is { } pixels) DrawLoupe(dc, pixels);
        }
        if (w.Hint is { } hint && w.anchor == null) Label(dc, hint, new Point(ActualWidth / 2 - 120, 40), above: false);
    }

    void Label(DrawingContext dc, string text, Point p, bool above)
    {
        double s = w.DpiScale;
        var ft = new FormattedText(text, CultureInfo.CurrentUICulture, FlowDirection.LeftToRight, LabelFace, 12, Brushes.White, s);
        var r = new Rect(p.X, above ? p.Y - ft.Height - 4 : p.Y, ft.Width + 12, ft.Height + 4);
        r.X = Math.Clamp(r.X, 4, Math.Max(4, ActualWidth - r.Width - 4));
        r.Y = Math.Clamp(r.Y, 4, Math.Max(4, ActualHeight - r.Height - 4));
        dc.DrawRoundedRectangle(new SolidColorBrush(Color.FromArgb(191, 0, 0, 0)), null, r, 4, 4);
        dc.DrawText(ft, new Point(r.X + 6, r.Y + 2));
    }

    /// 15 x 15 device pixels around the cursor, nearest-neighbour, with grid, centre pixel and its hex value.
    void DrawLoupe(DrawingContext dc, PixelBuffer pixels)
    {
        const int n = 15;
        const double cell = 8, size = n * cell;
        var cur = D(w.CursorPx);
        double ox = cur.X + 24, oy = cur.Y + 24;
        if (ox + size > ActualWidth) ox = cur.X - 24 - size;
        if (oy + size + 26 > ActualHeight) oy = cur.Y - 24 - size - 26;
        var box = new Rect(ox, oy, size, size);
        int cx = (int)w.CursorPx.X, cy = (int)w.CursorPx.Y;
        var center = new Point(box.X + size / 2, box.Y + size / 2);

        var shadow = new SolidColorBrush(Color.FromArgb(60, 0, 0, 0));
        dc.DrawEllipse(shadow, null, new Point(center.X, center.Y + 2), size / 2 + 2, size / 2 + 2);
        dc.DrawEllipse(new SolidColorBrush(Color.FromRgb(26, 26, 26)), null, center, size / 2, size / 2);
        dc.PushClip(new EllipseGeometry(center, size / 2, size / 2));
        for (int j = 0; j < n; j++)
            for (int i = 0; i < n; i++)
            {
                int x = cx - n / 2 + i, y = cy - n / 2 + j;
                if (!pixels.Contains(x, y)) continue;
                var p = pixels.Pixel(x, y);
                var b = new SolidColorBrush(Color.FromRgb(p.R, p.G, p.B));
                dc.DrawRectangle(b, null, new Rect(box.X + i * cell, box.Y + j * cell, cell + 0.5, cell + 0.5));
            }
        var grid = new Pen(new SolidColorBrush(Color.FromArgb(64, 128, 128, 128)), 0.5);
        for (int k = 0; k <= n; k++)
        {
            dc.DrawLine(grid, new Point(box.X + k * cell, box.Y), new Point(box.X + k * cell, box.Bottom));
            dc.DrawLine(grid, new Point(box.X, box.Y + k * cell), new Point(box.Right, box.Y + k * cell));
        }
        dc.DrawRectangle(null, new Pen(Brushes.White, 1.5), new Rect(box.X + n / 2 * cell, box.Y + n / 2 * cell, cell, cell));
        dc.Pop();
        dc.DrawEllipse(null, new Pen(new SolidColorBrush(Color.FromArgb(204, 255, 255, 255)), 1.5), center, size / 2, size / 2);
        string hex = pixels.Contains(cx, cy) ? ColorMath.Hex(pixels.Pixel(cx, cy)) : "";
        Label(dc, $"{cx}, {cy}  {hex}", new Point(box.X + 10, box.Bottom + 4), above: false);
    }
}
