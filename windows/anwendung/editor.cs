using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.IO;
using System.Linq;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using Exposure.Core;
using Microsoft.Win32;
using SkiaSharp;
using Ellipse = System.Windows.Shapes.Ellipse;

namespace Exposure;

/// The editor is a single reusable window, created at launch and kept hidden, so a capture only needs Show.
sealed class EditorWindow : Window, ICanvasDelegate
{
    static EditorWindow? shared;
    public static EditorWindow Shared => shared ??= new EditorWindow();

    public readonly CanvasView Canvas = new();
    public ShotSession? Session { get; private set; }
    readonly TextBlock statusLeft = new() { VerticalAlignment = VerticalAlignment.Center, TextTrimming = TextTrimming.CharacterEllipsis };
    readonly Button statusContrast = StatusButton("Contrast of the selection. Click to switch between WCAG 2.0 and APCA.");
    readonly Button statusSize = StatusButton("Image size. Click to resize.");
    readonly Dictionary<Tool, ToggleButton> toolButtons = [];
    readonly Button colorButton = new() { ToolTip = "Colour" };
    readonly Ellipse colorSwatch = new() { Width = 16, Height = 16, Stroke = new SolidColorBrush(Color.FromArgb(80, 128, 128, 128)) };
    readonly ComboBox widthBox = new() { Width = 110, ToolTip = "Weight" };
    readonly Button styleButton = new() { ToolTip = "Style" };
    readonly Button backdropButton;
    readonly Dictionary<string, MenuItem> menuItems = [];
    static readonly (string title, double value)[] widths = [("Thin", 2), ("Regular", 4), ("Bold", 6), ("Heavy", 9)];
    bool updating;

    EditorWindow()
    {
        Title = "Exposure";
        Width = 1100; Height = 760;
        MinWidth = 640; MinHeight = 400;
        UseLayoutRounding = true;
        Icon = App.WindowIcon;
        AllowDrop = true;
        LoadBounds();
        Canvas.Delegate = this;

        backdropButton = ToolbarButton(Icons.Background, "Background (Ctrl+B)", ShowBackdrop);
        var root = new DockPanel();
        var menu = BuildMenu();
        DockPanel.SetDock(menu, Dock.Top);
        root.Children.Add(menu);
        var toolbar = BuildToolbar();
        DockPanel.SetDock(toolbar, Dock.Top);
        root.Children.Add(toolbar);
        var status = BuildStatusBar();
        DockPanel.SetDock(status, Dock.Bottom);
        root.Children.Add(status);
        root.Children.Add(Canvas);
        Content = root;

        Drop += (_, e) =>
        {
            if (e.Data.GetData(DataFormats.FileDrop) is string[] { Length: > 0 } files) CaptureCoordinator.Shared.OpenFile(files[0]);
        };
    }

    protected override void OnSourceInitialized(EventArgs e)
    {
        base.OnSourceInitialized(e);
        // Horizontal touchpad scrolling is not surfaced by WPF.
        HwndSource.FromHwnd(new WindowInteropHelper(this).Handle)?.AddHook((IntPtr h, int msg, IntPtr w, IntPtr l, ref bool handled) =>
        {
            if (msg == Native.WM_MOUSEHWHEEL) { Canvas.HorizontalWheel((short)((long)w >> 16)); handled = true; }
            return IntPtr.Zero;
        });
    }

    static Button StatusButton(string tip) => new()
    {
        ToolTip = tip, Background = Brushes.Transparent, BorderThickness = new Thickness(0), Padding = new Thickness(6, 0, 6, 0),
        FontSize = 12, Foreground = SystemColors.GrayTextBrush, Focusable = false, MinHeight = 0, VerticalAlignment = VerticalAlignment.Center,
    };

    static Button ToolbarButton(string glyph, string tip, Action click)
    {
        var b = Icons.Button(glyph, tip, click, 16);
        b.Width = 36; b.Height = 32;
        b.Padding = new Thickness(0);
        return b;
    }

    // Layout

    Menu BuildMenu()
    {
        var m = new Menu { IsMainMenu = false, Padding = new Thickness(4, 2, 4, 0) };
        MenuItem Top(string title, params object[] items)
        {
            var t = new MenuItem { Header = title };
            foreach (var i in items) t.Items.Add(i);
            return t;
        }
        MenuItem Item(string title, string gesture, Action run, string? key = null)
        {
            var i = new MenuItem { Header = title, InputGestureText = gesture };
            i.Click += (_, _) => run();
            if (key != null) menuItems[key] = i;
            return i;
        }
        Separator Sep() => new();

        m.Items.Add(Top("_File",
            Item("Open…", "Ctrl+O", CaptureCoordinator.Shared.LoadFile),
            Item("Open from Clipboard", "", CaptureCoordinator.Shared.LoadClipboard),
            Sep(),
            Item("Save", "Ctrl+S", Save),
            Item("Save As…", "Ctrl+Shift+S", SaveAs),
            Item("Export Before and After GIF…", "", BeforeAfterGif, "gif"),
            Sep(),
            Item("Copy Image", "Ctrl+Shift+C", CopyImage),
            Item("Upload", "Ctrl+E", Upload),
            Item("Share…", "", () => { if (Session is { } s) Output.Share(s, this); }),
            Item("Open With…", "", () => { if (Session is { } s) Output.OpenWith(s, this); }),
            Item("Print…", "Ctrl+P", () => { if (Session is { } s) Output.Print(s); }),
            Sep(),
            Item("Previous Capture", "Ctrl+Page Up", () => Step(-1)),
            Item("Next Capture", "Ctrl+Page Down", () => Step(1)),
            Sep(),
            Item("Close", "Ctrl+W", Finish)));
        m.Items.Add(Top("_Edit",
            Item("Undo", "Ctrl+Z", () => Session?.Undo(), "undo"),
            Item("Redo", "Ctrl+Y", () => Session?.Redo(), "redo"),
            Sep(),
            Item("Paste Image", "Ctrl+V", Paste),
            Item("Duplicate", "Ctrl+D", Canvas.DuplicateSelected, "duplicate"),
            Item("Delete", "Delete", Canvas.DeleteSelected, "delete"),
            Item("Select All", "Ctrl+A", SelectAll),
            Sep(),
            Item("Copy Text", "Ctrl+T", Ocr),
            Item("New Hand-drawn Variation", "Ctrl+H", Canvas.RerollHandDrawn, "reroll"),
            Sep(),
            Item("Snap to Image Edges", "", () => { Prefs.Snapping = !Prefs.Snapping; }, "snapping")));
        m.Items.Add(Top("_View",
            Item("Actual Size", "Ctrl+0", Canvas.ZoomActual),
            Item("Zoom to Fit", "Ctrl+1", Canvas.ZoomToFit),
            Item("Zoom to Selection", "Ctrl+2", Canvas.ZoomToSelection, "zoomSel"),
            Item("Zoom In", "Ctrl+Plus", () => Canvas.ZoomStep(1)),
            Item("Zoom Out", "Ctrl+Minus", () => Canvas.ZoomStep(-1)),
            Sep(),
            Item("Show Sizes in Points", "", TogglePoints, "points")));
        m.Items.Add(Top("_Image",
            Item("Rotate Left", "Ctrl+L", () => Rotate(false)),
            Item("Rotate Right", "Ctrl+R", () => Rotate(true)),
            Item("Resize…", "", ResizeImage),
            Item("Merge Layers", "Ctrl+Shift+R", Rasterize, "merge"),
            Sep(),
            Item("Background…", "Ctrl+B", ShowBackdrop),
            Item("Pin", "Ctrl+Shift+P", Pin)));
        m.Items.Add(Top("_Help",
            Item("Keyboard Shortcuts", "?", () => HelpOverlay.Toggle(this)),
            Item("Settings…", "", () => SettingsWindow.ShowTab(null))));
        foreach (MenuItem top in m.Items) top.SubmenuOpened += (_, _) => ValidateMenu();
        return m;
    }

    void ValidateMenu()
    {
        var s = Session;
        menuItems["undo"].IsEnabled = s?.CanUndo == true;
        menuItems["redo"].IsEnabled = s?.CanRedo == true;
        bool sel = Canvas.SelectedID != null;
        menuItems["duplicate"].IsEnabled = sel;
        menuItems["delete"].IsEnabled = sel;
        menuItems["reroll"].IsEnabled = sel;
        menuItems["zoomSel"].IsEnabled = Canvas.Marquee != null || sel;
        bool layers = s != null && (s.HasOverlays || s.Document.Annotations.Count > 0);
        menuItems["merge"].IsEnabled = layers;
        menuItems["gif"].IsEnabled = s?.HasOverlays == true;
        menuItems["snapping"].IsCheckable = true;
        menuItems["snapping"].IsChecked = Prefs.Snapping;
        menuItems["points"].IsCheckable = true;
        menuItems["points"].IsChecked = Prefs.ShowPoints;
    }

    FrameworkElement BuildToolbar()
    {
        var left = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        var tools = new StackPanel { Orientation = Orientation.Horizontal };
        foreach (var t in Enum.GetValues<Tool>())
        {
            var b = new ToggleButton
            {
                Content = ToolInfo.Icon(t), Width = 34, Height = 32, Padding = new Thickness(0), Focusable = false,
                ToolTip = $"{ToolInfo.Title(t)} ({KeyBindings.KeyFor(t)})", Margin = new Thickness(0, 0, 1, 0),
            };
            System.Windows.Automation.AutomationProperties.SetName(b, ToolInfo.Title(t));
            b.Click += (_, _) => { Canvas.Tool = t; Canvas.SelectedID = null; Canvas.Focus(); };
            toolButtons[t] = b;
            tools.Children.Add(b);
        }
        left.Children.Add(tools);

        colorButton.Content = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Children = { colorSwatch, new TextBlock { Text = "", FontFamily = Icons.Fluent, FontSize = 9, Margin = new Thickness(6, 0, 0, 0), VerticalAlignment = VerticalAlignment.Center } },
        };
        colorButton.Height = 32;
        colorButton.Margin = new Thickness(12, 0, 0, 0);
        colorButton.Focusable = false;
        colorButton.Click += (_, _) => ShowColorMenu();
        left.Children.Add(colorButton);

        foreach (var (title, _) in widths) widthBox.Items.Add(title);
        widthBox.Margin = new Thickness(8, 0, 0, 0);
        widthBox.Focusable = false;
        widthBox.SelectionChanged += (_, _) =>
        {
            if (updating || widthBox.SelectedIndex < 0) return;
            double w = widths[widthBox.SelectedIndex].value;
            Prefs.StrokeWidth = w;
            Canvas.ApplyStyle(width: w);
            Canvas.Focus();
        };
        left.Children.Add(widthBox);

        styleButton.Content = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Children = { Icons.Glyph("", 15), new TextBlock { Text = "", FontFamily = Icons.Fluent, FontSize = 9, Margin = new Thickness(6, 0, 0, 0), VerticalAlignment = VerticalAlignment.Center } },
        };
        styleButton.Height = 32;
        styleButton.Margin = new Thickness(8, 0, 0, 0);
        styleButton.Focusable = false;
        styleButton.Click += (_, _) => ShowStyleMenu();
        left.Children.Add(styleButton);

        var right = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        right.Children.Add(ToolbarButton(Icons.Text, "Copy Text (Ctrl+T)", Ocr));
        right.Children.Add(backdropButton);
        right.Children.Add(ToolbarButton(Icons.Pin, "Pin (Ctrl+Shift+P)", Pin));
        right.Children.Add(ToolbarButton(Icons.Upload, "Upload (Ctrl+E)", Upload));
        right.Children.Add(ToolbarButton(Icons.Share, "Share", () => { if (Session is { } s) Output.Share(s, this); }));
        right.Children.Add(ToolbarButton(Icons.Copy, "Copy (Ctrl+Shift+C)", CopyImage));
        right.Children.Add(ToolbarButton(Icons.Save, "Save (Ctrl+S)", Save));

        var bar = new DockPanel { Margin = new Thickness(8, 4, 8, 6), LastChildFill = false };
        DockPanel.SetDock(left, Dock.Left);
        DockPanel.SetDock(right, Dock.Right);
        bar.Children.Add(left);
        bar.Children.Add(right);
        return bar;
    }

    FrameworkElement BuildStatusBar()
    {
        statusLeft.FontSize = 12;
        statusLeft.Foreground = SystemColors.GrayTextBrush;
        statusContrast.Click += (_, _) => { Canvas.ToggleContrastMode(); CanvasStatusChanged(Canvas); };
        statusSize.Click += (_, _) => ResizeImage();
        var panel = new DockPanel { Height = 26, Margin = new Thickness(12, 0, 6, 0) };
        DockPanel.SetDock(statusSize, Dock.Right);
        DockPanel.SetDock(statusContrast, Dock.Right);
        panel.Children.Add(statusSize);
        panel.Children.Add(statusContrast);
        panel.Children.Add(statusLeft);
        return new Border { Child = panel, BorderThickness = new Thickness(0, 1, 0, 0), BorderBrush = new SolidColorBrush(Color.FromArgb(40, 128, 128, 128)) };
    }

    static FrameworkElement Swatch(RGBAColor c, double size = 14) => new Ellipse
    {
        Width = size, Height = size, Fill = new SolidColorBrush(ImageUtil.Wpf(c)),
        Stroke = new SolidColorBrush(Color.FromArgb(80, 128, 128, 128)), StrokeThickness = 1,
    };

    void ShowColorMenu()
    {
        var menu = new ContextMenu { PlacementTarget = colorButton, Placement = PlacementMode.Bottom };
        var current = CurrentColor();
        for (int i = 0; i < RGBAColor.Palette.Length; i++)
        {
            int idx = i;
            var item = new MenuItem { Header = RGBAColor.PaletteNames[i], Icon = Swatch(RGBAColor.Palette[i]), IsChecked = current == RGBAColor.Palette[i] };
            item.Click += (_, _) =>
            {
                Prefs.ColorIndex = idx;
                Canvas.CustomColor = null;
                Canvas.ApplyStyle(color: RGBAColor.Palette[idx]);
                UpdateColorButton();
            };
            menu.Items.Add(item);
        }
        menu.Items.Add(new Separator());
        var other = new MenuItem { Header = "Other…" };
        other.Click += (_, _) =>
        {
            if (Native.PickColor(this, ImageUtil.Wpf(CurrentColor())) is not { } c) return;
            var rgba = ImageUtil.FromWpf(c);
            Canvas.CustomColor = rgba;
            Canvas.ApplyStyle(color: rgba);
            UpdateColorButton();
        };
        menu.Items.Add(other);
        menu.IsOpen = true;
    }

    RGBAColor CurrentColor() => Canvas.SelectedAnnotation?.Color ?? Canvas.CustomColor ?? RGBAColor.Palette[Prefs.ColorIndex];

    void UpdateColorButton() => colorSwatch.Fill = new SolidColorBrush(ImageUtil.Wpf(CurrentColor()));

    void SelectWidth(double w)
    {
        updating = true;
        int best = 0;
        for (int i = 1; i < widths.Length; i++) if (Math.Abs(widths[i].value - w) < Math.Abs(widths[best].value - w)) best = i;
        widthBox.SelectedIndex = best;
        updating = false;
    }

    void ShowStyleMenu()
    {
        var a = Canvas.SelectedAnnotation;
        var fill = a?.Fill ?? FillMode.Outline;
        var menu = new ContextMenu { PlacementTarget = styleButton, Placement = PlacementMode.Bottom };
        foreach (var (title, f) in new[] { ("Outline", FillMode.Outline), ("Filled", FillMode.Filled), ("Translucent fill", FillMode.Translucent) })
        {
            var item = new MenuItem { Header = title, IsChecked = fill == f };
            item.Click += (_, _) => Canvas.ApplyStyle(fill: f);
            menu.Items.Add(item);
        }
        menu.Items.Add(new Separator());
        var dashed = new MenuItem { Header = "Dashed", IsChecked = a?.Dashed ?? false };
        dashed.Click += (_, _) => Canvas.ApplyStyle(dashed: !(Canvas.SelectedAnnotation?.Dashed ?? false));
        menu.Items.Add(dashed);
        var hand = new MenuItem { Header = "Hand-drawn", IsChecked = a != null ? a.HandDrawnSeed != null : Prefs.HandDrawn };
        hand.Click += (_, _) =>
        {
            if (Canvas.SelectedAnnotation is { } sel) Canvas.ApplyStyle(handDrawn: sel.HandDrawnSeed == null);
            else Prefs.HandDrawn = !Prefs.HandDrawn;
        };
        menu.Items.Add(hand);
        menu.IsOpen = true;
    }

    // Opening

    public void Open(ShotSession s)
    {
        if (Session is { } current && current != s) HistoryStore.Shared.Store(current);
        Session = s;
        Canvas.Session = s;
        Title = s.Document.SourceApp.Length == 0 ? "Exposure" : $"{s.Document.SourceApp} - Exposure";
        ShowAndFit();
    }

    public void ShowAndFit()
    {
        if (!IsVisible)
        {
            // Open on the monitor under the cursor when the remembered position is elsewhere.
            var area = FloatingWindow.WorkArea(out _);
            if (!new Rect(Left, Top, Width, Height).IntersectsWith(area))
            {
                Width = Math.Min(1100, area.Width - 40);
                Height = Math.Min(760, area.Height - 40);
                Left = area.X + (area.Width - Width) / 2;
                Top = area.Y + (area.Height - Height) / 2;
            }
        }
        Show();
        if (WindowState == WindowState.Minimized) WindowState = WindowState.Normal;
        Activate();
        Native.SetForegroundWindow(new WindowInteropHelper(this).Handle);
        UpdateLayout();
        Canvas.Focus();
        Canvas.ZoomToDefault();
        CanvasSelectionChanged(Canvas);
        CanvasStatusChanged(Canvas);
    }

    public void Reopen()
    {
        if (Session != null) ShowAndFit();
        else if (HistoryStore.Shared.Step(-1, null) is { } s) Open(s);
    }

    /// "Quick in, quick out": after copy or save the editor gets out of the way.
    void Finish()
    {
        if (Session is { } s) HistoryStore.Shared.Store(s);
        SaveBounds();
        Hide();
    }

    protected override void OnClosing(CancelEventArgs e)
    {
        if (App.Current.IsQuitting) { SaveBounds(); return; }
        e.Cancel = true;
        Canvas.CommitText();
        Finish();
    }

    void SaveBounds()
    {
        if (WindowState == WindowState.Normal) Prefs.Set(Prefs.Key.EditorBounds, new[] { Left, Top, Width, Height });
    }

    void LoadBounds()
    {
        var b = Prefs.Get<double[]?>(Prefs.Key.EditorBounds, null);
        if (b is { Length: 4 } && b[2] > 300 && b[3] > 200)
        {
            Left = b[0]; Top = b[1]; Width = b[2]; Height = b[3];
            WindowStartupLocation = WindowStartupLocation.Manual;
        }
        else WindowStartupLocation = WindowStartupLocation.CenterScreen;
    }

    // Keyboard: commands with Ctrl live here; plain keys belong to the canvas.

    protected override void OnPreviewKeyDown(KeyEventArgs e)
    {
        base.OnPreviewKeyDown(e);
        if (e.Handled) return;
        var key = e.Key == Key.System ? e.SystemKey : e.Key;
        var mods = Keyboard.Modifiers;
        bool ctrl = mods.HasFlag(ModifierKeys.Control), shift = mods.HasFlag(ModifierKeys.Shift), alt = mods.HasFlag(ModifierKeys.Alt);
        if (!ctrl || alt) return;
        // Ctrl+Enter and Ctrl+arrows are canvas gestures.
        if (key is Key.Return or Key.Left or Key.Right or Key.Up or Key.Down) return;
        if (Canvas.IsEditingText && key is Key.C or Key.V or Key.X or Key.A or Key.Z or Key.Y) return;
        Action? run = (key, shift) switch
        {
            (Key.O, false) => CaptureCoordinator.Shared.LoadFile,
            (Key.S, false) => Save,
            (Key.S, true) => SaveAs,
            (Key.C, _) => CopyImage,
            (Key.E, _) => Upload,
            (Key.P, false) => () => { if (Session is { } s) Output.Print(s); },
            (Key.P, true) => Pin,
            (Key.W, _) => Finish,
            (Key.Z, false) => () => Session?.Undo(),
            (Key.Z, true) or (Key.Y, _) => () => Session?.Redo(),
            (Key.V, _) => Paste,
            (Key.D, _) => Canvas.DuplicateSelected,
            (Key.A, _) => SelectAll,
            (Key.T, _) => Ocr,
            (Key.H, _) => Canvas.RerollHandDrawn,
            (Key.L, _) => () => Rotate(false),
            (Key.R, false) => () => Rotate(true),
            (Key.R, true) => Rasterize,
            (Key.B, _) => ShowBackdrop,
            (Key.D0 or Key.NumPad0, _) => Canvas.ZoomActual,
            (Key.D1 or Key.NumPad1, _) => Canvas.ZoomToFit,
            (Key.D2 or Key.NumPad2, _) => Canvas.ZoomToSelection,
            (Key.OemPlus or Key.Add, _) => () => Canvas.ZoomStep(1),
            (Key.OemMinus or Key.Subtract, _) => () => Canvas.ZoomStep(-1),
            (Key.PageUp, _) => () => Step(-1),
            (Key.PageDown, _) => () => Step(1),
            _ => null,
        };
        if (run == null) return;
        e.Handled = true;
        Canvas.CommitText();
        run();
    }

    // ICanvasDelegate

    public void CanvasStatusChanged(CanvasView c)
    {
        if (Session is not { } s) return;
        var parts = new List<string>();
        if (c.CursorImage is { } p)
        {
            int x = (int)Math.Floor(p.X), y = (int)Math.Floor(p.Y);
            parts.Add($"{x}, {y}");
            if (s.Pixels.Contains(x, y))
            {
                var col = s.Pixels.Pixel(x, y);
                parts.Add($"{ColorMath.Hex(col)}  rgb({col.R}, {col.G}, {col.B})  {ColorMath.Oklch(col).Css}");
            }
        }
        if (c.Marquee is { } m) parts.Add("Selection " + c.SizeLabel(m.Width, m.Height));
        parts.Add($"{Math.Round(c.ZoomPercent)} %");
        statusLeft.Text = string.Join("     ", parts);
        statusSize.Content = $"{s.Base.Width} × {s.Base.Height}";
        if (c.Marquee is { } mm && c.ContrastText(mm) is { } t) { statusContrast.Content = t; statusContrast.Visibility = Visibility.Visible; }
        else statusContrast.Visibility = Visibility.Collapsed;
    }

    public void CanvasSelectionChanged(CanvasView c)
    {
        foreach (var (t, b) in toolButtons) b.IsChecked = t == c.Tool;
        UpdateColorButton();
        SelectWidth(c.SelectedAnnotation?.StrokeWidth ?? Prefs.StrokeWidth);
        CanvasStatusChanged(c);
    }

    public void CanvasToast(CanvasView c, string text) => Toast.Show(text);

    public void CanvasPerform(CanvasView c, EditorAction action)
    {
        if (Session is not { } s) return;
        switch (action)
        {
            case EditorAction.Copy: CopyImage(); break;
            case EditorAction.Save: Save(); break;
            case EditorAction.SaveAs: SaveAs(); break;
            case EditorAction.Ocr: Ocr(); break;
            case EditorAction.Pin: Pin(); break;
            case EditorAction.Upload: Upload(); break;
            case EditorAction.Help: HelpOverlay.Toggle(this); break;
            case EditorAction.Crop:
            {
                if (c.Marquee is not { } m) return;
                if (s.HasOverlays) { AskRasterize(); return; }
                s.Edit(x => x.Crop(m));
                c.Marquee = null;
                c.ZoomToFit();
                break;
            }
            case EditorAction.Pixelate or EditorAction.PixelateText:
            {
                if (c.Marquee is not { } m) return;
                if (s.HasOverlays) { AskRasterize(); return; }
                if (action == EditorAction.PixelateText) RedactText(s, m, (p, r) => Redaction.Pixelate(p, r, Math.Max(4, r.Height / 3)));
                else s.Edit(x => x.ApplyPixels(p => Redaction.Pixelate(p, m)));
                break;
            }
            case EditorAction.Erase or EditorAction.EraseText:
            {
                if (c.Marquee is not { } m) return;
                if (s.HasOverlays) { AskRasterize(); return; }
                if (action == EditorAction.EraseText) RedactText(s, m, Redaction.FillWithSurrounding);
                else s.Edit(x => x.ApplyPixels(p => Redaction.Erase(p, m)));
                break;
            }
            case EditorAction.Escape:
                switch (Prefs.EscAction)
                {
                    case EscAction.Copy: CopyImage(); break;
                    case EscAction.Save: Save(); break;
                    case EscAction.CopyAndSave:
                        Output.CopyImage(Renderer.Export(s));
                        Save();
                        break;
                    default: Finish(); break;
                }
                break;
        }
    }

    static async void RedactText(ShotSession s, IntRect m, Action<PixelBuffer, IntRect> body)
    {
        var rects = await TextRecognition.TextRects(s.Base, m);
        if (rects.Count == 0) { Toast.Show("No text found in the selection"); return; }
        s.Edit(x => x.ApplyPixels(p => { foreach (var r in rects) body(p, r); }));
    }

    void AskRasterize()
    {
        var r = MessageBox.Show(this,
            "Cropping, pixelating and erasing work on the base image. Merge the pasted images and annotations into it to continue.",
            "Merge overlays first?", MessageBoxButton.OKCancel, MessageBoxImage.Question);
        if (r == MessageBoxResult.OK) Rasterize();
    }

    // Actions

    void CopyImage()
    {
        if (Session is not { } s) return;
        Output.CopyImage(Renderer.Export(s));
        Toast.Show("Copied");
        Finish();
    }

    void Save()
    {
        if (Session is not { } s) return;
        HistoryStore.Shared.Store(s);
        if (Output.Save(s) is { } path)
        {
            Toast.Show("Saved", Path.GetFileName(path), ("Show in folder", () => Shell.Reveal(path)));
            Finish();
        }
    }

    void SaveAs()
    {
        if (Session is not { } s) return;
        HistoryStore.Shared.Store(s);
        if (Output.SaveAs(s, this) != null) Finish();
    }

    void Ocr()
    {
        if (Session is not { } s) return;
        var img = Canvas.Marquee is { } m ? ImageUtil.Crop(s.Base, m).ToRasterImage(true) : Renderer.Render(s, includeBackdrop: false);
        _ = TextRecognition.CopyText(img);
    }

    void Pin()
    {
        if (Session is not { } s) return;
        if (Canvas.Marquee is { } m)
        {
            using var full = Renderer.Render(s, includeBackdrop: false);
            var off = s.Document.ContentRect;
            var crop = ImageUtil.Crop(full, new IntRect(m.X - (int)off.X, m.Y - (int)off.Y, m.Width, m.Height)).ToRasterImage(true);
            PinWindow.Show(s, crop);
            return;
        }
        PinWindow.Show(s);
    }

    void Upload() { if (Session is { } s) Output.Upload(s); }

    void Paste()
    {
        SKImage? img = null;
        try
        {
            var data = Clipboard.GetDataObject();
            if (data?.GetData("PNG") is MemoryStream png) img = SKImage.FromEncodedData(png.ToArray());
            else if (Clipboard.ContainsImage() && Clipboard.GetImage() is { } bmp) img = ImageUtil.FromBitmapSource(bmp);
            else if (Clipboard.ContainsFileDropList() && Clipboard.GetFileDropList() is { Count: > 0 } files)
                img = ImageUtil.Load(File.ReadAllBytes(files[0]!))?.image;
        }
        catch { }
        if (img != null) Canvas.PasteImage(img);
    }

    void SelectAll()
    {
        if (Session is not { } s) return;
        Canvas.Marquee = new IntRect(0, 0, s.Base.Width, s.Base.Height);
    }

    void TogglePoints()
    {
        Prefs.ShowPoints = !Prefs.ShowPoints;
        Canvas.Refresh();
        CanvasStatusChanged(Canvas);
    }

    void Rotate(bool clockwise)
    {
        Session?.Edit(x => x.Rotate(clockwise));
        Canvas.Marquee = null;
        Canvas.ZoomToFit();
    }

    void Rasterize()
    {
        Session?.Edit(x => x.Rasterize());
        Canvas.ZoomToFit();
    }

    void Step(int dir)
    {
        if (HistoryStore.Shared.Step(dir, Session?.Document.Id) is { } s) Open(s); else Native.Beep();
    }

    void BeforeAfterGif()
    {
        if (Session is not { } s) return;
        if (!s.HasOverlays)
        {
            Toast.Show("Paste the after image first", "Paste a second image with Ctrl+V, line it up (press 5 for half opacity), then export the GIF.");
            return;
        }
        var d = new SaveFileDialog { FileName = "Before and after.gif", Filter = "GIF image|*.gif", AddExtension = true };
        if (d.ShowDialog(this) != true) return;
        if (!Renderer.BeforeAfterGif(s, d.FileName)) Native.Beep();
    }

    void ResizeImage()
    {
        if (Session is not { } s) return;
        if (ResizeDialog.Ask(this, s.Base.Width, s.Base.Height) is not var (w, h)) return;
        if (w == s.Base.Width && h == s.Base.Height) return;
        s.Edit(x => x.Resize(w, h));
        Canvas.Marquee = null;
        Canvas.ZoomToFit();
    }

    void ShowBackdrop()
    {
        if (Session is not { } s) return;
        var popup = new Popup
        {
            PlacementTarget = backdropButton, Placement = PlacementMode.Bottom, StaysOpen = false, AllowsTransparency = true,
            Child = FloatingWindow.Panel(new BackdropPanel(s, this, () => Canvas.ZoomToFit())),
        };
        popup.IsOpen = true;
    }
}

/// Width, height and percentage kept in step.
static class ResizeDialog
{
    public static (int w, int h)? Ask(Window owner, int w0, int h0)
    {
        var dlg = new Window
        {
            Title = "Resize image", Owner = owner, SizeToContent = SizeToContent.WidthAndHeight, ResizeMode = ResizeMode.NoResize,
            WindowStartupLocation = WindowStartupLocation.CenterOwner, ShowInTaskbar = false,
        };
        var wf = new TextBox { Text = w0.ToString(), Width = 90, TextAlignment = TextAlignment.Right };
        var hf = new TextBox { Text = h0.ToString(), Width = 90, TextAlignment = TextAlignment.Right };
        var pct = new TextBox { Text = "100", Width = 90, TextAlignment = TextAlignment.Right };
        bool sync = false;
        double ratio = (double)h0 / Math.Max(w0, 1);
        void Linked(TextBox f)
        {
            if (sync) return;
            sync = true;
            if (f == wf && double.TryParse(wf.Text, out var v)) { hf.Text = $"{Math.Round(v * ratio)}"; pct.Text = $"{Math.Round(v / w0 * 100)}"; }
            else if (f == hf && double.TryParse(hf.Text, out v)) { wf.Text = $"{Math.Round(v / ratio)}"; pct.Text = $"{Math.Round(v / h0 * 100)}"; }
            else if (f == pct && double.TryParse(pct.Text, out v)) { wf.Text = $"{Math.Round(w0 * v / 100)}"; hf.Text = $"{Math.Round(h0 * v / 100)}"; }
            sync = false;
        }
        foreach (var f in new[] { wf, hf, pct }) f.TextChanged += (_, _) => Linked(f);

        var grid = new Grid { Margin = new Thickness(0, 12, 0, 0) };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        int row = 0;
        foreach (var (label, box, unit) in new[] { ("Width", wf, "px"), ("Height", hf, "px"), ("Scale", pct, "%") })
        {
            grid.RowDefinitions.Add(new RowDefinition());
            var l = new TextBlock { Text = label, VerticalAlignment = VerticalAlignment.Center, HorizontalAlignment = HorizontalAlignment.Right, Margin = new Thickness(0, 4, 10, 4) };
            var u = new TextBlock { Text = unit, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(8, 4, 0, 4) };
            box.Margin = new Thickness(0, 4, 0, 4);
            Grid.SetRow(l, row); Grid.SetRow(box, row); Grid.SetRow(u, row);
            Grid.SetColumn(box, 1); Grid.SetColumn(u, 2);
            grid.Children.Add(l); grid.Children.Add(box); grid.Children.Add(u);
            row++;
        }
        var ok = new Button { Content = "Resize", IsDefault = true, MinWidth = 90, Margin = new Thickness(0, 0, 8, 0) };
        ok.Click += (_, _) => dlg.DialogResult = true;
        var buttons = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right, Margin = new Thickness(0, 16, 0, 0) };
        buttons.Children.Add(ok);
        buttons.Children.Add(new Button { Content = "Cancel", IsCancel = true, MinWidth = 90 });
        var stack = new StackPanel { Margin = new Thickness(24, 20, 24, 20) };
        stack.Children.Add(new TextBlock { Text = "Resizing changes the pixels of the image. Annotations are scaled with it.", TextWrapping = TextWrapping.Wrap, MaxWidth = 300 });
        stack.Children.Add(grid);
        stack.Children.Add(buttons);
        dlg.Content = stack;
        dlg.Loaded += (_, _) => { wf.Focus(); wf.SelectAll(); };
        if (dlg.ShowDialog() != true) return null;
        int w = int.TryParse(wf.Text, out var a) ? Math.Max(1, a) : w0;
        int h = int.TryParse(hf.Text, out var b) ? Math.Max(1, b) : h0;
        return (w, h);
    }
}

/// Popup for the plain background: on/off, colour, padding, corners, shadow, aspect.
sealed class BackdropPanel : Grid
{
    readonly ShotSession session;
    readonly Action changed;
    Backdrop Current => session.Document.Backdrop ?? Backdrop.Presets[0];

    public BackdropPanel(ShotSession session, Window owner, Action changed)
    {
        this.session = session;
        this.changed = changed;
        Margin = new Thickness(16, 14, 16, 14);
        ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(220) });
        var b = Current;

        var on = new CheckBox { Content = "Show background", IsChecked = session.Document.Backdrop != null };
        on.Click += (_, _) =>
        {
            if (on.IsChecked == true) Update(x => x);
            else { session.Edit(s => s.Document.Backdrop = null); changed(); }
        };

        var swatches = new WrapPanel();
        for (int i = 0; i < Backdrop.Presets.Length; i++)
        {
            var p = Backdrop.Presets[i];
            var btn = new Button
            {
                Width = 24, Height = 24, Margin = new Thickness(0, 0, 6, 0), Padding = new Thickness(0), ToolTip = ColorMath.Hex(p.Color.Rgb8),
                Content = new Border { Width = 20, Height = 20, CornerRadius = new CornerRadius(4), Background = new SolidColorBrush(ImageUtil.Wpf(p.Color)), BorderBrush = new SolidColorBrush(Color.FromArgb(80, 128, 128, 128)), BorderThickness = new Thickness(1) },
            };
            btn.Click += (_, _) => Update(x => x with { Color = p.Color });
            swatches.Children.Add(btn);
        }
        var other = new Button { Content = "…", Width = 28, Height = 24, Padding = new Thickness(0), ToolTip = "Other colour" };
        other.Click += (_, _) =>
        {
            if (Native.PickColor(owner, ImageUtil.Wpf(Current.Color)) is { } c) Update(x => x with { Color = ImageUtil.FromWpf(c) });
        };
        swatches.Children.Add(other);

        Slider Make(double v, double max, Func<Backdrop, double, Backdrop> set)
        {
            var s = new Slider { Minimum = 0, Maximum = max, Value = v, Width = 200, IsMoveToPointEnabled = true };
            s.ValueChanged += (_, e) => Update(x => set(x, e.NewValue));
            return s;
        }
        var aspect = new ComboBox { Width = 160, HorizontalAlignment = HorizontalAlignment.Left };
        foreach (var a in Enum.GetValues<Backdrop.AspectRatio>()) aspect.Items.Add(Backdrop.Title(a));
        aspect.SelectedIndex = (int)b.Aspect;
        aspect.SelectionChanged += (_, _) => Update(x => x with { Aspect = (Backdrop.AspectRatio)aspect.SelectedIndex });

        int row = 0;
        void Row(string label, UIElement control)
        {
            RowDefinitions.Add(new RowDefinition());
            var l = new TextBlock { Text = label, HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 5, 12, 5) };
            SetRow(l, row);
            SetRow(control, row);
            SetColumn(control, 1);
            if (control is FrameworkElement fe) fe.Margin = new Thickness(0, 5, 0, 5);
            Children.Add(l);
            Children.Add(control);
            row++;
        }
        Row("Background", on);
        Row("Colour", swatches);
        Row("Padding", Make(b.Padding, 200, (x, v) => x with { Padding = Math.Round(v) }));
        Row("Corners", Make(b.CornerRadius, 40, (x, v) => x with { CornerRadius = Math.Round(v) }));
        Row("Shadow", Make(b.ShadowOpacity, 0.8, (x, v) => x with { ShadowOpacity = v }));
        Row("Size", aspect);
    }

    void Update(Func<Backdrop, Backdrop> body)
    {
        var nb = body(Current);
        session.Edit(s => s.Document.Backdrop = nb);
        changed();
    }
}
