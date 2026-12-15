using System;
using System.IO;
using System.Runtime.InteropServices;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using Exposure.Core;
using SkiaSharp;
using static Exposure.Native;

namespace Exposure;

/// Scrolling capture: sends wheel events (automatic) or watches the user scroll (manual),
/// matches consecutive frames and stitches them into one tall image.
sealed class ScrollCapture
{
    /// Set by Esc, the Done button, or (automatic mode) any user input. What was captured so far is kept.
    bool stop;
    InputWatcher? watcher;
    FloatingWindow? hud;
    TextBlock? hudLabel;

    public async Task<Capture?> Run(bool upwards)
    {
        bool manual = Prefs.ScrollMode == ScrollMode.Manual;
        var hint = manual ? "Select the area, then scroll it yourself" : "Select the area to scroll";
        if (await AreaSelector.Select(SelectorMode.Area, hint) is not SelectionResult.Area(var rect, var monitor, _)) return null;
        await Task.Delay(120);

        ShowHUD(manual ? "Scroll slowly. Stops after 3 seconds without movement." : "Capturing. Press Esc or move the mouse to stop.", rect, monitor);
        try
        {
            Watch(manual);
            var acc = new StitchAccumulator(upwards ? StitchAccumulator.Direction.Up : StitchAccumulator.Direction.Down, Prefs.ScrollMaxHeight);
            if (Frame(monitor, rect) is not { } prev) return null;
            acc.Start(prev.px);

            if (manual)
            {
                var idleSince = DateTime.Now;
                while (!stop && !acc.ReachedLimit)
                {
                    await Task.Delay(120);
                    if (Frame(monitor, rect) is not { } f) break;
                    var off = upwards ? Stitcher.FindOffset(f.gray, prev.gray) : Stitcher.FindOffset(prev.gray, f.gray);
                    if (off is not { Dy: > 0 } o)
                    {
                        if ((DateTime.Now - idleSince).TotalSeconds > 3) break;
                        continue;
                    }
                    int band = f.px.Height - o.StaticTop - o.StaticBottom;
                    if (o.Dy > (int)(band * 0.8))
                    {
                        SetHUD("You're scrolling too fast. Scroll back a little.");
                        continue;
                    }
                    SetHUD("Scroll slowly. Stops after 3 seconds without movement.");
                    acc.Append(f.px, o);
                    prev = f;
                    idleSince = DateTime.Now;
                }
            }
            else
            {
                int cx = monitor.Bounds.Left + rect.X + rect.Width / 2, cy = monitor.Bounds.Top + rect.Y + rect.Height / 2;
                SetCursorPos(cx, cy);
                await Task.Delay(150);
                watcher?.ResetMovement();
                // A wheel notch scrolls a different distance in every app; measure it instead of guessing.
                int notches = Math.Max(1, (int)Math.Round(3 * Prefs.ScrollSpeed));
                int? pxPerNotch = null;
                int zeroRuns = 0;
                while (!stop && !acc.ReachedLimit)
                {
                    PostScroll(notches, upwards);
                    if (await StableFrame(monitor, rect) is not { } f) break;
                    int? expected = pxPerNotch is { } p ? p * notches : null;
                    var off = upwards ? Stitcher.FindOffset(f.gray, prev.gray, expected) : Stitcher.FindOffset(prev.gray, f.gray, expected);
                    if (off is not { } o) break;
                    if (o.Dy == 0)
                    {
                        if (++zeroRuns >= 2) break;
                        continue;
                    }
                    zeroRuns = 0;
                    pxPerNotch ??= Math.Max(1, o.Dy / notches);
                    // Keep the step under the visible band so every frame overlaps the last one.
                    int band = f.px.Height - o.StaticTop - o.StaticBottom;
                    if (o.Dy > band * 0.7 && notches > 1) notches--;
                    acc.Append(f.px, o);
                    prev = f;
                    SetHUD($"Capturing, {acc.Height} px. Press Esc or move the mouse to stop.");
                }
            }
            if (acc.Assemble() is not { } output) return null;
            return new Capture
            {
                Image = ImageUtil.FromPixels(output), Scale = monitor.Scale, Monitor = monitor.Name, Rect = rect, Mode = "scrolling",
            };
        }
        finally { Teardown(); }
    }

    void PostScroll(int notches, bool up)
    {
        int amount = 120 * notches * (up ? 1 : -1);
        if (Prefs.ScrollReverse) amount = -amount;
        var inputs = new INPUT[notches];
        for (int i = 0; i < notches; i++)
            inputs[i] = new INPUT { type = INPUT_MOUSE, mi = new MOUSEINPUT { dwFlags = MOUSEEVENTF_WHEEL, mouseData = amount / notches } };
        SendInput((uint)inputs.Length, inputs, Marshal.SizeOf<INPUT>());
    }

    static (PixelBuffer px, GrayFrame gray)? Frame(Monitor m, IntRect r)
    {
        try
        {
            using var c = Screens.Capture(m, r, "scrolling").Image;
            var px = ImageUtil.ToPixels(c);
            return (px, new GrayFrame(px));
        }
        catch { return null; }
    }

    /// Waits until two consecutive frames match, so smooth-scroll animations have settled.
    async Task<(PixelBuffer px, GrayFrame gray)?> StableFrame(Monitor m, IntRect r)
    {
        int wait = (int)(60 / Prefs.ScrollSpeed);
        await Task.Delay(wait);
        if (Frame(m, r) is not { } last) return null;
        for (int i = 0; i < 10; i++)
        {
            await Task.Delay(wait);
            if (Frame(m, r) is not { } f) return last;
            if (Stitcher.FindOffset(last.gray, f.gray) is { Dy: 0 }) return f;
            last = f;
        }
        return last;
    }

    void Watch(bool manual)
    {
        watcher = new InputWatcher(e =>
        {
            if (e.Kind == InputWatcher.Kind.Key) { if (e.Key == 0x1B || !manual) stop = true; return; }
            if (manual) return;
            if (e.Kind == InputWatcher.Kind.MouseDown && hud != null && OverHUD(e.X, e.Y)) return;
            stop = true;
        }, keys: true, mouse: !manual);
    }

    bool OverHUD(int x, int y)
    {
        var h = new System.Windows.Interop.WindowInteropHelper(hud!).Handle;
        return GetWindowRect(h, out var r) && x >= r.Left && x < r.Right && y >= r.Top && y < r.Bottom;
    }

    void ShowHUD(string text, IntRect rect, Monitor m)
    {
        hudLabel = new TextBlock { Text = text, FontWeight = FontWeights.Medium, VerticalAlignment = VerticalAlignment.Center, MinWidth = 300 };
        var done = new Button { Content = "Done", Padding = new Thickness(10, 2, 10, 2), Margin = new Thickness(12, 0, 0, 0) };
        done.Click += (_, _) => stop = true;
        var row = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(12, 8, 8, 8) };
        row.Children.Add(hudLabel);
        row.Children.Add(done);
        hud = new FloatingWindow { Content = FloatingWindow.Panel(row) };
        double s = m.Scale;
        // Below the area if there is room, else above; never over the captured region.
        double areaTop = (m.Bounds.Top + rect.Y) / s, areaBottom = (m.Bounds.Top + rect.MaxY) / s, mid = (m.Bounds.Left + rect.X + rect.Width / 2.0) / s;
        double screenBottom = m.Work.Bottom / s;
        hud.Loaded += (_, _) =>
        {
            hud.Left = mid - hud.ActualWidth / 2;
            hud.Top = areaBottom + hud.ActualHeight + 4 < screenBottom ? areaBottom : Math.Max(m.Work.Top / s, areaTop - hud.ActualHeight);
        };
        hud.Left = mid - 200;
        hud.Top = areaBottom;
        hud.Show();
    }

    void SetHUD(string s) { if (hudLabel != null) hudLabel.Text = s; }

    void Teardown()
    {
        watcher?.Dispose();
        watcher = null;
        hud?.Close();
        hud = null;
    }
}

/// Window captures: the four background styles.
static class WindowCompositor
{
    public static SKImage Compose(SKImage image, WindowBackground style, double scale)
    {
        switch (style)
        {
            case WindowBackground.TrimShadow: return image;
            case WindowBackground.Transparent:
            {
                // Windows draws no shadow into captures, so add one the way a desktop would show it.
                float blur = (float)(18 * scale), dy = (float)(8 * scale);
                int pad = (int)Math.Ceiling(blur * 2.2);
                using var s = ImageUtil.NewSurface(image.Width + pad * 2, image.Height + pad * 2);
                using var p = new SKPaint { ImageFilter = SKImageFilter.CreateDropShadow(0, dy, blur / 2, blur / 2, new SKColor(0, 0, 0, 110)) };
                s.Canvas.DrawImage(image, pad, pad - dy / 2, p);
                return s.Snapshot();
            }
            default:
            {
                int w = image.Width, h = image.Height;
                int padX = (int)Math.Round(Math.Max(w, h) * 0.06), padY = (int)Math.Round(padX * 0.9);
                int cw = w + padX * 2, ch = h + padY * 2;
                using var s = ImageUtil.NewSurface(cw, ch);
                var c = s.Canvas;
                SKImage? wallpaper = null;
                if (style == WindowBackground.Wallpaper && Screens.WallpaperPath() is { } path)
                    try { wallpaper = ImageUtil.Load(File.ReadAllBytes(path))?.image; } catch { }
                if (wallpaper != null)
                {
                    // Aspect-fill the wallpaper.
                    float f = Math.Max((float)cw / wallpaper.Width, (float)ch / wallpaper.Height);
                    float dw = wallpaper.Width * f, dh = wallpaper.Height * f;
                    c.DrawImage(wallpaper, new SKRect((cw - dw) / 2, (ch - dh) / 2, (cw + dw) / 2, (ch + dh) / 2), ImageUtil.Best);
                    wallpaper.Dispose();
                }
                else c.Clear(ImageUtil.Sk(RGBAColor.From(Prefs.WindowSolidColor)));
                float blur = (float)(14 * scale);
                using var p = new SKPaint { ImageFilter = SKImageFilter.CreateDropShadow(0, (float)(6 * scale), blur / 2, blur / 2, new SKColor(0, 0, 0, 90)) };
                if (Native.IsWindows11)
                {
                    // Windows 11 windows have rounded corners; keep them rounded on the backdrop.
                    float r = (float)(8 * scale);
                    var rr = new SKRoundRect(new SKRect(padX, padY, padX + w, padY + h), r);
                    using (var shadow = new SKPaint { Color = SKColors.Black, IsAntialias = true, ImageFilter = p.ImageFilter }) c.DrawRoundRect(rr, shadow);
                    c.Save();
                    c.ClipRoundRect(rr, SKClipOperation.Intersect, true);
                    c.DrawImage(image, padX, padY);
                    c.Restore();
                }
                else c.DrawImage(image, padX, padY, p);
                return s.Snapshot();
            }
        }
    }
}
