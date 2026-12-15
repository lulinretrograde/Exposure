using System;
using System.Collections.Generic;
using System.Collections.Specialized;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Threading;
using SkiaSharp;
using static Exposure.Native;

namespace Exposure;

/// Borderless topmost window that does not take focus, stays out of Alt+Tab and out of captures.
class FloatingWindow : Window
{
    readonly bool activates;

    public FloatingWindow(bool activates = false)
    {
        this.activates = activates;
        WindowStyle = WindowStyle.None;
        ResizeMode = ResizeMode.NoResize;
        AllowsTransparency = true;
        Background = Brushes.Transparent;
        ShowInTaskbar = false;
        Topmost = true;
        ShowActivated = activates;
        SizeToContent = SizeToContent.WidthAndHeight;
    }

    protected override void OnSourceInitialized(EventArgs e)
    {
        base.OnSourceInitialized(e);
        var h = new WindowInteropHelper(this).Handle;
        MakeToolWindow(h, !activates);
        ExcludeFromCapture(h);
    }

    /// Work area of the monitor under the cursor, in DIPs of that monitor.
    public static Rect WorkArea(out double scale)
    {
        var m = Screens.UnderCursor();
        scale = m.Scale;
        return new Rect(m.Work.Left / scale, m.Work.Top / scale, m.Work.Width / scale, m.Work.Height / scale);
    }

    /// The panel look: system window background, thin border, rounded corners, soft shadow.
    public static Border Panel(UIElement child, double radius = 8) => new()
    {
        Child = child,
        CornerRadius = new CornerRadius(radius),
        Background = SystemColors.WindowBrush,
        BorderBrush = new SolidColorBrush(Color.FromArgb(40, 128, 128, 128)),
        BorderThickness = new Thickness(1),
        Margin = new Thickness(12),
        Effect = new System.Windows.Media.Effects.DropShadowEffect { BlurRadius = 16, ShadowDepth = 3, Direction = 270, Opacity = 0.22 },
    };
}

static class Icons
{
    public static readonly FontFamily Fluent = new("Segoe Fluent Icons, Segoe MDL2 Assets");

    public static TextBlock Glyph(string code, double size = 16) => new()
    {
        Text = code, FontFamily = Fluent, FontSize = size,
        VerticalAlignment = VerticalAlignment.Center, HorizontalAlignment = HorizontalAlignment.Center,
    };

    public static Button Button(string glyph, string tip, Action click, double size = 16)
    {
        var b = new Button
        {
            Content = Glyph(glyph, size), ToolTip = tip, Padding = new Thickness(6),
            Background = Brushes.Transparent, BorderThickness = new Thickness(0), Focusable = false,
        };
        AutomationProperties(b, tip);
        b.Click += (_, _) => click();
        return b;
    }

    static void AutomationProperties(DependencyObject o, string name) => System.Windows.Automation.AutomationProperties.SetName(o, name);

    // Segoe Fluent Icons code points.
    public const string Copy = "", Save = "", Text = "", Pin = "", Upload = "", Edit = "",
        Close = "", Camera = "", Settings = "", History = "", Share = "", Print = "",
        Open = "", Undo = "", Redo = "", ZoomIn = "", ZoomOut = "", Fit = "",
        RotateLeft = "", RotateRight = "", Crop = "", Delete = "", Folder = "",
        Link = "", Help = "", Add = "", Background = "", Search = "";
}

/// Short status message at the top of the screen under the cursor, with an optional action button.
static class Toast
{
    static FloatingWindow? window;
    static DispatcherTimer? timer;

    public static void Show(string title, string? detail = null, (string title, Action run)? action = null, bool sticky = false)
    {
        timer?.Stop();
        window?.Close();
        var text = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
        text.Children.Add(new TextBlock { Text = title, FontWeight = FontWeights.SemiBold, FontSize = 13 });
        if (!string.IsNullOrEmpty(detail))
            text.Children.Add(new TextBlock
            {
                Text = detail, FontSize = 12, Foreground = SystemColors.GrayTextBrush, MaxWidth = 340,
                TextWrapping = TextWrapping.Wrap, TextTrimming = TextTrimming.CharacterEllipsis, MaxHeight = 52, Margin = new Thickness(0, 2, 0, 0),
            });
        var row = new DockPanel { Margin = new Thickness(14, 10, 12, 10), LastChildFill = true };
        FloatingWindow? w = null;
        if (action is { } a)
        {
            var b = new Button { Content = a.title, Margin = new Thickness(12, 0, 0, 0), Padding = new Thickness(10, 3, 10, 3), VerticalAlignment = VerticalAlignment.Center };
            b.Click += (_, _) => { Hide(); a.run(); };
            DockPanel.SetDock(b, Dock.Right);
            row.Children.Add(b);
        }
        row.Children.Add(text);
        w = new FloatingWindow { Content = FloatingWindow.Panel(row), Opacity = 0 };
        var area = FloatingWindow.WorkArea(out _);
        w.Loaded += (_, _) =>
        {
            w.Left = area.X + (area.Width - w.ActualWidth) / 2;
            w.Top = area.Y + 4;
            w.BeginAnimation(UIElement.OpacityProperty, new DoubleAnimation(1, TimeSpan.FromMilliseconds(150)));
        };
        w.Left = area.X + area.Width / 2 - 150;
        w.Top = area.Y + 4;
        w.Show();
        window = w;
        if (!sticky)
        {
            timer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(action == null ? 2.2 : 5) };
            timer.Tick += (_, _) => Hide();
            timer.Start();
        }
    }

    public static void Hide()
    {
        timer?.Stop();
        if (window is not { } w) return;
        window = null;
        var fade = new DoubleAnimation(0, TimeSpan.FromMilliseconds(200));
        fade.Completed += (_, _) => w.Close();
        w.BeginAnimation(UIElement.OpacityProperty, fade);
    }
}

/// Floating preview after a capture, bottom right, with quick actions. Drag the image into another app.
sealed class ThumbnailPanel : FloatingWindow
{
    public static ThumbnailPanel? Current;
    readonly ShotSession session;
    InputWatcher? watcher;
    Point? downAt;

    public static void Show(ShotSession s)
    {
        Current?.Dismiss();
        var p = new ThumbnailPanel(s);
        Current = p;
        p.Show();
    }

    ThumbnailPanel(ShotSession s) : base(false)
    {
        session = s;
        using var img = Renderer.Export(s);
        double maxW = 240, maxH = 170, ratio = (double)img.Width / Math.Max(img.Height, 1);
        double w = maxW, h = maxW / ratio;
        if (h > maxH) { h = maxH; w = maxH * ratio; }
        var picture = new Image { Source = ImageUtil.ToBitmapSource(img), Width = w, Height = h, Stretch = Stretch.Uniform, Cursor = Cursors.Hand, ToolTip = "Drag to another app, or click to edit" };
        RenderOptions.SetBitmapScalingMode(picture, BitmapScalingMode.HighQuality);
        picture.MouseLeftButtonDown += (_, e) => { downAt = e.GetPosition(this); picture.CaptureMouse(); };
        picture.MouseMove += (_, e) =>
        {
            if (downAt is not { } d || e.LeftButton != MouseButtonState.Pressed) return;
            var p = e.GetPosition(this);
            if (Math.Abs(p.X - d.X) + Math.Abs(p.Y - d.Y) < 5) return;
            downAt = null;
            picture.ReleaseMouseCapture();
            if (Output.TemporaryFile(session) is not { } file) return;
            var data = new DataObject(DataFormats.FileDrop, new[] { file });
            DragDrop.DoDragDrop(picture, data, DragDropEffects.Copy);
        };
        picture.MouseLeftButtonUp += (_, _) =>
        {
            picture.ReleaseMouseCapture();
            if (downAt != null) { downAt = null; Edit(); }
        };
        var bar = new UniformGrid { Rows = 1, Height = 34 };
        foreach (var (g, tip, run) in new (string, string, Action)[]
        {
            (Icons.Copy, "Copy", () => { Output.CopyImage(Renderer.Export(session)); Toast.Show("Copied"); Dismiss(); }),
            (Icons.Save, "Save", () => { if (Output.Save(session) is { } f) Toast.Show("Saved", System.IO.Path.GetFileName(f)); Dismiss(); }),
            (Icons.Text, "Copy text", () => { var img2 = Renderer.Export(session); Dismiss(); _ = TextRecognition.CopyText(img2); }),
            (Icons.Pin, "Pin", () => { PinWindow.Show(session); Dismiss(); }),
            (Icons.Upload, "Upload", () => { Output.Upload(session); Dismiss(); }),
            (Icons.Edit, "Edit", Edit),
            (Icons.Close, "Close", Dismiss),
        })
        {
            var b = Icons.Button(g, tip, run, 14);
            b.Foreground = SystemColors.GrayTextBrush;
            bar.Children.Add(b);
        }
        var stack = new StackPanel();
        stack.Children.Add(new Border { Child = picture, ClipToBounds = true, CornerRadius = new CornerRadius(8, 8, 0, 0) });
        stack.Children.Add(bar);
        Content = Panel(stack);
        var area = WorkArea(out _);
        Loaded += (_, _) =>
        {
            Left = area.Right - ActualWidth - 8;
            Top = area.Bottom - ActualHeight - 8;
        };
        Left = area.Right - w - 32;
        Top = area.Bottom - h - 80;

        var mode = Prefs.ThumbnailClose;
        if (mode != ThumbnailClose.CloseButton)
        {
            watcher = new InputWatcher(e =>
            {
                if (e.Kind == InputWatcher.Kind.Key && e.Key == 0x1B) Dismiss();
                if (e.Kind == InputWatcher.Kind.MouseDown && mode == ThumbnailClose.ClickOutside && !Contains(e.X, e.Y)) Dismiss();
            }, keys: true, mouse: mode == ThumbnailClose.ClickOutside);
        }
    }

    bool Contains(int x, int y)
    {
        var h = new WindowInteropHelper(this).Handle;
        return GetWindowRect(h, out var r) && x >= r.Left && x < r.Right && y >= r.Top && y < r.Bottom;
    }

    void Edit()
    {
        EditorWindow.Shared.Open(session);
        Dismiss();
    }

    public void Dismiss()
    {
        watcher?.Dispose();
        watcher = null;
        if (Current == this) Current = null;
        Close();
    }
}

/// Always-on-top image window. Wheel resizes; the scale snaps to round values.
sealed class PinWindow : Window
{
    static readonly List<PinWindow> all = [];
    readonly ShotSession session;
    readonly double baseW, baseH;
    double scale = 1;
    readonly TextBlock label;
    readonly DispatcherTimer labelTimer = new() { Interval = TimeSpan.FromSeconds(1) };
    readonly StackPanel buttons;

    public static void Show(ShotSession s, SKImage? image = null)
    {
        var img = image ?? Renderer.Export(s);
        var w = new PinWindow(s, img);
        all.Add(w);
        w.Show();
    }

    PinWindow(ShotSession s, SKImage image)
    {
        session = s;
        WindowStyle = WindowStyle.None;
        AllowsTransparency = true;
        Background = Brushes.Transparent;
        ResizeMode = ResizeMode.NoResize;
        Topmost = true;
        ShowInTaskbar = false;
        var area = FloatingWindow.WorkArea(out double monitorScale);
        // One image pixel per device pixel, so a pin looks exactly like the captured screen.
        baseW = image.Width / monitorScale;
        baseH = image.Height / monitorScale;
        Width = baseW; Height = baseH;
        Left = area.X + (area.Width - baseW) / 2;
        Top = area.Y + (area.Height - baseH) / 2;

        var picture = new Image { Source = ImageUtil.ToBitmapSource(image), Stretch = Stretch.Fill };
        RenderOptions.SetBitmapScalingMode(picture, BitmapScalingMode.HighQuality);
        label = new TextBlock
        {
            Foreground = Brushes.White, Background = new SolidColorBrush(Color.FromArgb(153, 0, 0, 0)), Padding = new Thickness(6, 1, 6, 1),
            FontSize = 11, HorizontalAlignment = HorizontalAlignment.Left, VerticalAlignment = VerticalAlignment.Bottom,
            Margin = new Thickness(6), Visibility = Visibility.Collapsed,
        };
        buttons = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(4), Visibility = Visibility.Collapsed, VerticalAlignment = VerticalAlignment.Top, HorizontalAlignment = HorizontalAlignment.Left };
        foreach (var (g, tip, run) in new (string, string, Action)[] { (Icons.Close, "Close", ClosePin), (Icons.Edit, "Edit", EditPin) })
        {
            var b = Icons.Button(g, tip, run, 12);
            b.Foreground = Brushes.White;
            b.Background = new SolidColorBrush(Color.FromArgb(140, 0, 0, 0));
            b.Margin = new Thickness(0, 0, 4, 0);
            buttons.Children.Add(b);
        }
        var grid = new Grid();
        grid.Children.Add(new Border { Child = picture, BorderBrush = new SolidColorBrush(Color.FromArgb(60, 128, 128, 128)), BorderThickness = new Thickness(1) });
        grid.Children.Add(label);
        grid.Children.Add(buttons);
        Content = grid;
        labelTimer.Tick += (_, _) => { label.Visibility = Visibility.Collapsed; labelTimer.Stop(); };

        MouseEnter += (_, _) => buttons.Visibility = Visibility.Visible;
        MouseLeave += (_, _) => buttons.Visibility = Visibility.Collapsed;
        MouseLeftButtonDown += (_, e) => { if (e.ClickCount == 2) EditPin(); else DragMove(); };
        MouseWheel += (_, e) => Zoom(e.Delta > 0 ? 1.05 : 0.95);
        KeyDown += (_, e) => { if (e.Key == Key.Escape) ClosePin(); };
        var menu = new ContextMenu();
        void Add(string title, Action run) { var i = new MenuItem { Header = title }; i.Click += (_, _) => run(); menu.Items.Add(i); }
        Add("Copy", () => Output.CopyImage(Renderer.Export(session)));
        Add("Edit", EditPin);
        menu.Items.Add(new Separator());
        Add("Close", ClosePin);
        ContextMenu = menu;
    }

    protected override void OnSourceInitialized(EventArgs e)
    {
        base.OnSourceInitialized(e);
        var h = new WindowInteropHelper(this).Handle;
        MakeToolWindow(h, false);
        ExcludeFromCapture(h);
    }

    void Zoom(double factor)
    {
        double s = scale * factor;
        foreach (var snap in new[] { 0.25, 0.5, 1, 1.5, 2, 3, 4 }) if (Math.Abs(s - snap) < 0.04) s = snap;
        s = Math.Clamp(s, 0.1, 8);
        scale = s;
        double cx = Left + Width / 2, cy = Top + Height / 2;
        Width = baseW * s; Height = baseH * s;
        Left = cx - Width / 2; Top = cy - Height / 2;
        label.Text = $"{Math.Round(s * 100)} %";
        label.Visibility = Visibility.Visible;
        labelTimer.Stop();
        labelTimer.Start();
    }

    void ClosePin()
    {
        all.Remove(this);
        Close();
    }

    void EditPin()
    {
        EditorWindow.Shared.Open(session);
        ClosePin();
    }
}

/// Small counter in the middle of the screen before a delayed capture.
static class Countdown
{
    public static Task Run(int seconds)
    {
        if (seconds <= 0) return Task.CompletedTask;
        var tcs = new TaskCompletionSource();
        var label = new TextBlock { Text = seconds.ToString(), FontSize = 44, FontWeight = FontWeights.Medium, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
        var box = new Border { Width = 100, Height = 100, Child = label, CornerRadius = new CornerRadius(16), Background = SystemColors.WindowBrush, BorderBrush = new SolidColorBrush(Color.FromArgb(40, 128, 128, 128)), BorderThickness = new Thickness(1) };
        var w = new FloatingWindow { Content = box, IsHitTestVisible = false };
        var m = Screens.UnderCursor();
        w.Left = (m.Bounds.Left + m.Bounds.Width / 2.0) / m.Scale - 50;
        w.Top = (m.Bounds.Top + m.Bounds.Height / 2.0) / m.Scale - 50;
        w.Show();
        int left = seconds;
        var t = new DispatcherTimer { Interval = TimeSpan.FromSeconds(1) };
        t.Tick += async (_, _) =>
        {
            left--;
            if (left > 0) { label.Text = left.ToString(); return; }
            t.Stop();
            w.Close();
            // Let the compositor remove the window before the screen is copied.
            await Task.Delay(80);
            tcs.TrySetResult();
        };
        t.Start();
        return tcs.Task;
    }
}
