using System;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Documents;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Shapes;

namespace Exposure;

static class ToolInfo
{
    public static string Title(Tool t) => t switch
    {
        Tool.Select => "Select", Tool.Arrow => "Arrow", Tool.Line => "Line", Tool.Rect => "Rectangle", Tool.Oval => "Oval",
        Tool.Text => "Text", Tool.Freehand => "Freehand", Tool.Highlighter => "Highlighter", Tool.Spotlight => "Spotlight",
        Tool.Counter => "Counter", _ => "Magnifier",
    };

    /// 16 x 16 outline icons, stroked with the control's foreground.
    static string PathData(Tool t) => t switch
    {
        Tool.Select => "M4,1 V12 H15 M1,4 H12 V15",
        Tool.Arrow => "M3,13 L13,3 M6,3 H13 V10",
        Tool.Line => "M3,13 L13,3",
        Tool.Rect => "M2,3.5 H14 V12.5 H2 Z",
        Tool.Oval => "M8,2 A6,6 0 1 1 7.99,2 Z",
        Tool.Text => "M2,3 H14 V10 H8 L5,13 V10 H2 Z M5,6 H11",
        Tool.Freehand => "M1.5,11 C3,5 5,4 6,7 C7,10 8,12 10,8 C11.5,5 13,4 14.5,6",
        Tool.Highlighter => "M3,13 L5,11 L10,6 L12,8 L7,13 Z M10,6 L12,3 L15,6 L12,8 M1,15 H6",
        Tool.Spotlight => "M8,1 V3 M8,13 V15 M1,8 H3 M13,8 H15 M3,3 L4.5,4.5 M11.5,11.5 L13,13 M3,13 L4.5,11.5 M11.5,4.5 L13,3 M8,5 A3,3 0 1 1 7.99,5 Z",
        Tool.Counter => "M8,1.5 A6.5,6.5 0 1 1 7.99,1.5 Z M7,5.5 L8.5,4.5 V11.5",
        _ => "M6.5,1.5 A5,5 0 1 1 6.49,1.5 Z M10.2,10.2 L14.5,14.5 M6.5,4.5 V8.5 M4.5,6.5 H8.5",
    };

    public static FrameworkElement Icon(Tool t) => new Path
    {
        Data = Geometry.Parse(PathData(t)),
        Width = 16, Height = 16,
        Stretch = Stretch.None,
        StrokeThickness = 1.3,
        StrokeLineJoin = PenLineJoin.Round,
        StrokeStartLineCap = PenLineCap.Round,
        StrokeEndLineCap = PenLineCap.Round,
        SnapsToDevicePixels = false,
    }.Also(p => p.SetResourceReference(Shape.StrokeProperty, SystemColors.ControlTextBrushKey));
}

static class Extensions
{
    public static T Also<T>(this T o, Action<T> body) { body(o); return o; }
}

/// Single source for the editor's keyboard map: the canvas, menus and the help overlay all read it.
static class KeyBindings
{
    public sealed record Entry(string Context, string Keys, string Effect);

    public static readonly (Tool tool, Key key)[] Tools =
    [
        (Tool.Select, Key.V), (Tool.Arrow, Key.X), (Tool.Line, Key.N), (Tool.Rect, Key.R), (Tool.Oval, Key.O), (Tool.Text, Key.T),
        (Tool.Freehand, Key.F), (Tool.Highlighter, Key.H), (Tool.Spotlight, Key.S), (Tool.Counter, Key.C), (Tool.Magnifier, Key.M),
    ];

    public static Tool? ToolFor(Key k) => Tools.FirstOrDefault(t => t.key == k) is var (tool, key) && key == k ? tool : null;
    public static Key KeyFor(Tool t) => Tools.First(x => x.tool == t).key;

    public static readonly Entry[] Table =
    [
        new("Zoom", "Ctrl+0 / Ctrl+1 / Ctrl+2", "100 % / fit / zoom to selection"),
        new("Zoom", "Ctrl+Plus / Ctrl+Minus, wheel", "zoom in steps"),
        new("Zoom", "Z+click, Z+drag", "zoom to point / rectangle"),
        new("Zoom", "Q / W", "jump to top-left / bottom-right selection corner"),
        new("Pan", "right-drag, middle-drag, Space+drag, touchpad", "move the view"),
        new("Selection", "arrow keys, Shift for 10 px", "move selection or object"),
        new("Selection", "Ctrl + arrow keys", "resize by 1 px (Shift 10 px)"),
        new("Selection", "[ ]  ({ } for 10 px)", "shrink / grow all round"),
        new("Selection", "A", "auto-adjust to content; click an edge to adjust only it"),
        new("Selection", "Alt while dragging", "smart select (balanced margins)"),
        new("Selection", "Ctrl+click", "select a solid object"),
        new("Selection", "Enter / Delete / B", "crop / erase / pixelate (Shift = text only)"),
        new("Selection", "Ctrl+T", "copy the text in the selection (OCR)"),
        new("Selection", "I", "imprint selection size"),
        new("Selection", "P", "pin the selection"),
        new("Measure", "hold 1 / 2 (+ arrow keys)", "vertical / horizontal ruler; click imprints"),
        new("Measure", "Alt while measuring; wheel", "outer size; sensitivity"),
        new("Measure", "Ctrl+Enter on a ruler", "turn into double arrow"),
        new("Guides", "hold Alt+S / Alt+D", "vertical / horizontal guide; click imprints"),
        new("Colour", "Tab / Shift+Tab / C", "pixel / darkest nearby (text) / selection average"),
        new("Colour", "click the contrast value", "WCAG 2.0 or APCA"),
        new("Tools", string.Join(", ", Tools.Select(t => $"{t.key} {ToolInfo.Title(t.tool)}")), "choose tool (Esc = select)"),
        new("Objects", "Alt+drag", "duplicate"),
        new("Objects", "double-click arrow", "cycle head shape"),
        new("Objects", "Ctrl+H", "new hand-drawn variation"),
        new("Objects", "1 to 9 on spotlight", "darkness"),
        new("Objects", "5 on overlay", "50 % opacity for before/after"),
        new("Objects", "digits on counter", "set value 0 to 99"),
        new("Freehand", "Ctrl+Enter / Alt+Up, Alt+Down", "stroke variability / smoothing"),
        new("Image", "Ctrl+Shift+R", "merge overlays and annotations"),
        new("Image", "Ctrl+L / Ctrl+R", "rotate left / right"),
        new("Output", "Ctrl+Shift+C, Esc", "copy PNG (Esc behaviour in Settings)"),
        new("Output", "Ctrl+S / Ctrl+Shift+S", "save / save as"),
        new("Output", "Ctrl+E or F2", "upload"),
        new("History", "Ctrl+Page Up / Ctrl+Page Down", "previous / next capture"),
        new("Area capture", "L / hold Z / Ctrl / WASD / Shift / Space Space", "loupe / 10x / slow / nudge / square / live mode"),
        new("Help", "?", "this overlay"),
    ];
}

/// Tool window listing `KeyBindings.Table`.
static class HelpOverlay
{
    static Window? window;

    public static void Toggle(Window? owner)
    {
        if (window is { IsVisible: true }) { window.Close(); return; }
        var doc = new StackPanel { Margin = new Thickness(18, 12, 18, 18) };
        string last = "";
        foreach (var e in KeyBindings.Table)
        {
            if (e.Context != last)
            {
                doc.Children.Add(new TextBlock
                {
                    Text = e.Context.ToUpperInvariant(), FontSize = 11, FontWeight = FontWeights.SemiBold,
                    Foreground = SystemColors.GrayTextBrush, Margin = new Thickness(0, last == "" ? 0 : 12, 0, 4),
                });
                last = e.Context;
            }
            var row = new Grid { Margin = new Thickness(0, 1, 0, 1) };
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(250) });
            row.ColumnDefinitions.Add(new ColumnDefinition());
            var keys = new TextBlock { Text = e.Keys, FontFamily = new FontFamily("Cascadia Mono, Consolas"), FontSize = 12, TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 0, 12, 0) };
            var effect = new TextBlock { Text = e.Effect, FontSize = 12, TextWrapping = TextWrapping.Wrap, Foreground = SystemColors.GrayTextBrush };
            Grid.SetColumn(effect, 1);
            row.Children.Add(keys);
            row.Children.Add(effect);
            doc.Children.Add(row);
        }
        window = new Window
        {
            Title = "Exposure Shortcuts", Width = 600, Height = 640, Owner = owner, ShowInTaskbar = false,
            WindowStyle = WindowStyle.ToolWindow, WindowStartupLocation = owner != null ? WindowStartupLocation.CenterOwner : WindowStartupLocation.CenterScreen,
            Content = new ScrollViewer { Content = doc, VerticalScrollBarVisibility = ScrollBarVisibility.Auto },
        };
        window.KeyDown += (_, e) => { if (e.Key is Key.Escape) window.Close(); };
        window.Show();
    }
}
