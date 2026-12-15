using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.IO;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;
using Exposure.Core;
using Microsoft.Win32;

namespace Exposure;

/// Settings with a navigation list on the left and plain sections on the right.
sealed class SettingsWindow : Window
{
    static SettingsWindow? shared;
    readonly ListBox nav = new() { Width = 190, BorderThickness = new Thickness(0), Background = Brushes.Transparent, Margin = new Thickness(8, 8, 0, 8) };
    readonly ContentControl page = new();
    readonly Dictionary<string, Func<FrameworkElement>> pages = [];
    static readonly string[] order = ["General", "Shortcuts", "Saving", "Destinations", "Scrolling", "Advanced"];
    static readonly Dictionary<string, string> glyphs = new()
    {
        ["General"] = "", ["Shortcuts"] = "", ["Saving"] = "", ["Destinations"] = "", ["Scrolling"] = "", ["Advanced"] = "",
    };

    public static void ShowTab(string? tab)
    {
        shared ??= new SettingsWindow();
        if (tab != null) shared.nav.SelectedIndex = Array.IndexOf(order, tab);
        else if (shared.nav.SelectedIndex < 0) shared.nav.SelectedIndex = 0;
        shared.Show();
        if (shared.WindowState == WindowState.Minimized) shared.WindowState = WindowState.Normal;
        shared.Activate();
    }

    SettingsWindow()
    {
        Title = "Settings";
        Width = 820; Height = 640;
        MinWidth = 640; MinHeight = 420;
        Icon = App.WindowIcon;
        WindowStartupLocation = WindowStartupLocation.CenterScreen;
        pages["General"] = General;
        pages["Shortcuts"] = Shortcuts;
        pages["Saving"] = Saving;
        pages["Destinations"] = Destinations;
        pages["Scrolling"] = Scrolling;
        pages["Advanced"] = Advanced;
        foreach (var name in order)
        {
            var row = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(4, 6, 4, 6) };
            row.Children.Add(Icons.Glyph(glyphs[name], 16));
            row.Children.Add(new TextBlock { Text = name, Margin = new Thickness(12, 0, 0, 0), VerticalAlignment = VerticalAlignment.Center });
            nav.Items.Add(new ListBoxItem { Content = row, Tag = name });
        }
        nav.SelectionChanged += (_, _) =>
        {
            if (nav.SelectedItem is ListBoxItem { Tag: string name })
                page.Content = new ScrollViewer { Content = pages[name](), VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Padding = new Thickness(24, 8, 28, 24) };
        };
        var root = new DockPanel();
        DockPanel.SetDock(nav, Dock.Left);
        root.Children.Add(nav);
        root.Children.Add(page);
        Content = root;
    }

    protected override void OnClosing(CancelEventArgs e)
    {
        if (App.Current.IsQuitting) return;
        e.Cancel = true;
        HotkeyCenter.Shared.IsSuspended = false;
        Hide();
    }

    // Building blocks

    static StackPanel Page(string title, params UIElement[] sections)
    {
        var p = new StackPanel { MaxWidth = 640, HorizontalAlignment = HorizontalAlignment.Left };
        p.Children.Add(new TextBlock { Text = title, FontSize = 26, FontWeight = FontWeights.SemiBold, Margin = new Thickness(0, 8, 0, 8) });
        foreach (var s in sections) p.Children.Add(s);
        return p;
    }

    static StackPanel Section(string? header, string? footer, params UIElement[] rows)
    {
        var s = new StackPanel { Margin = new Thickness(0, 14, 0, 0) };
        if (header != null) s.Children.Add(new TextBlock { Text = header, FontWeight = FontWeights.SemiBold, FontSize = 14, Margin = new Thickness(0, 0, 0, 6) });
        foreach (var r in rows) s.Children.Add(r);
        if (footer != null) s.Children.Add(Note(footer));
        return s;
    }

    static TextBlock Note(string text) => new()
    {
        Text = text, TextWrapping = TextWrapping.Wrap, Foreground = SystemColors.GrayTextBrush, FontSize = 12, Margin = new Thickness(0, 6, 0, 0),
    };

    static FrameworkElement Row(string label, UIElement control)
    {
        var g = new Grid { Margin = new Thickness(0, 4, 0, 4) };
        g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(220) });
        g.ColumnDefinitions.Add(new ColumnDefinition());
        var l = new TextBlock { Text = label, VerticalAlignment = VerticalAlignment.Center, TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 0, 12, 0) };
        Grid.SetColumn(control, 1);
        if (control is FrameworkElement fe && fe.HorizontalAlignment == HorizontalAlignment.Stretch && control is not TextBox) fe.HorizontalAlignment = HorizontalAlignment.Left;
        g.Children.Add(l);
        g.Children.Add(control);
        return g;
    }

    static CheckBox Toggle(string label, Func<bool> get, Action<bool> set)
    {
        var c = new CheckBox { Content = label, IsChecked = get(), Margin = new Thickness(0, 4, 0, 4) };
        c.Click += (_, _) => set(c.IsChecked == true);
        return c;
    }

    static ComboBox Choice<T>(IEnumerable<T> values, Func<T, string> title, Func<T> get, Action<T> set) where T : notnull
    {
        var list = values.ToList();
        var c = new ComboBox { MinWidth = 220 };
        foreach (var v in list) c.Items.Add(title(v));
        c.SelectedIndex = list.IndexOf(get());
        c.SelectionChanged += (_, _) => { if (c.SelectedIndex >= 0) set(list[c.SelectedIndex]); };
        return c;
    }

    static TextBox Field(string value, Action<string> set, double width = 300)
    {
        var t = new TextBox { Text = value, Width = width, HorizontalAlignment = HorizontalAlignment.Left };
        t.LostFocus += (_, _) => set(t.Text.Trim());
        return t;
    }

    static Button ActionButton(string title, Action run)
    {
        var b = new Button { Content = title, Padding = new Thickness(12, 4, 12, 4), Margin = new Thickness(0, 0, 8, 0), HorizontalAlignment = HorizontalAlignment.Left };
        b.Click += (_, _) => run();
        return b;
    }

    static StackPanel Horizontal(params UIElement[] items)
    {
        var s = new StackPanel { Orientation = Orientation.Horizontal };
        foreach (var i in items) s.Children.Add(i);
        return s;
    }

    // Pages

    FrameworkElement General()
    {
        var solidRow = Row("Background colour", ColorButton());
        solidRow.Visibility = Prefs.WindowBackground == WindowBackground.Solid ? Visibility.Visible : Visibility.Collapsed;
        var hideNote = Note("Start Exposure again from the Start menu to get back to Settings.");
        hideNote.Visibility = Prefs.HideTrayIcon ? Visibility.Visible : Visibility.Collapsed;
        return Page("General",
            Section("After capture", "Tasks run in this order. With nothing selected, the editor opens.",
                Toggle("Open in editor", () => Prefs.AfterEditor, v => Prefs.AfterEditor = v),
                Toggle("Show floating thumbnail", () => Prefs.AfterThumbnail, v => Prefs.AfterThumbnail = v),
                Toggle("Copy to clipboard", () => Prefs.AfterCopy, v => Prefs.AfterCopy = v),
                Toggle("Save to folder", () => Prefs.AfterSave, v => Prefs.AfterSave = v),
                Toggle("Upload to destination", () => Prefs.AfterUpload, v => Prefs.AfterUpload = v)),
            Section("Capture", null,
                Row("Thumbnail closes on", Choice(Enum.GetValues<ThumbnailClose>(), Titles.Of, () => Prefs.ThumbnailClose, v => Prefs.ThumbnailClose = v)),
                Row("Window background", Choice(Enum.GetValues<WindowBackground>(), Titles.Of, () => Prefs.WindowBackground, v =>
                {
                    Prefs.WindowBackground = v;
                    solidRow.Visibility = v == WindowBackground.Solid ? Visibility.Visible : Visibility.Collapsed;
                })),
                solidRow,
                Toggle("Select areas on the live screen instead of freezing it", () => Prefs.LegacyArea, v => Prefs.LegacyArea = v),
                Row("Editor opens at", Choice(Enum.GetValues<DefaultZoom>(), Titles.Of, () => Prefs.DefaultZoom, v => Prefs.DefaultZoom = v))),
            Section("App", null,
                Toggle("Open at sign-in", () => Registration.OpensAtLogin, v => Registration.OpensAtLogin = v),
                Toggle("Hide notification area icon", () => Prefs.HideTrayIcon, v =>
                {
                    Prefs.HideTrayIcon = v;
                    hideNote.Visibility = v ? Visibility.Visible : Visibility.Collapsed;
                }),
                hideNote));
    }

    Button ColorButton()
    {
        var swatch = new Border { Width = 40, Height = 18, CornerRadius = new CornerRadius(3), BorderBrush = new SolidColorBrush(Color.FromArgb(80, 128, 128, 128)), BorderThickness = new Thickness(1) };
        void Update() { var c = Prefs.WindowSolidColor; swatch.Background = new SolidColorBrush(Color.FromRgb(c.R, c.G, c.B)); }
        Update();
        var b = new Button { Content = swatch, Padding = new Thickness(6, 4, 6, 4) };
        b.Click += (_, _) =>
        {
            var c = Prefs.WindowSolidColor;
            if (Native.PickColor(this, Color.FromRgb(c.R, c.G, c.B)) is { } picked)
            {
                Prefs.WindowSolidColorHex = ColorMath.Hex(new RGB8(picked.R, picked.G, picked.B));
                Update();
            }
        };
        return b;
    }

    FrameworkElement Shortcuts()
    {
        var rows = Hotkeys.All.Select(a => (UIElement)Row(Hotkeys.Title(a), new ShortcutRecorder(a))).ToArray();
        return Page("Shortcuts",
            Section(null, "Click a shortcut, then type the new one. Backspace clears it, Escape cancels. Avoid Ctrl+Alt: on many keyboards it is AltGr.", rows),
            Section("Print Screen", "To use the Print Screen key for Exposure, turn off \"Use the Print screen key to open screen capture\" in Windows Settings first.",
                ActionButton("Open Keyboard Settings", () => Shell.Open("ms-settings:easeofaccess-keyboard"))));
    }

    FrameworkElement Saving()
    {
        var folder = new TextBlock { Text = Prefs.SaveFolder ?? "Not chosen", Foreground = SystemColors.GrayTextBrush, VerticalAlignment = VerticalAlignment.Center, TextTrimming = TextTrimming.CharacterEllipsis, MaxWidth = 260, Margin = new Thickness(0, 0, 12, 0) };
        var choose = ActionButton("Choose…", () =>
        {
            var d = new OpenFolderDialog { InitialDirectory = Prefs.SaveFolder ?? Environment.GetFolderPath(Environment.SpecialFolder.MyPictures) };
            if (d.ShowDialog(this) == true) { Prefs.SaveFolder = d.FolderName; folder.Text = d.FolderName; }
        });
        var example = new TextBlock { Foreground = SystemColors.GrayTextBrush, VerticalAlignment = VerticalAlignment.Center };
        var template = new TextBox { Text = Prefs.FileTemplate, FontFamily = new FontFamily("Cascadia Mono, Consolas"), Width = 380, HorizontalAlignment = HorizontalAlignment.Left };
        void Preview()
        {
            var c = new FileNaming.Context { App = "Microsoft Edge", Window = "New tab", Width = 2880, Height = 1800, Counter = 1 };
            example.Text = FileNaming.Name(template.Text, c) + (Prefs.SaveFormat == SaveFormat.Jpeg ? ".jpg" : ".png");
        }
        template.TextChanged += (_, _) => { Prefs.FileTemplate = template.Text; Preview(); };
        Preview();
        var tokens = new WrapPanel { Margin = new Thickness(0, 6, 0, 0) };
        foreach (var t in FileNaming.Tokens)
        {
            var b = new Button { Content = t.Trim('{', '}'), Padding = new Thickness(8, 2, 8, 2), Margin = new Thickness(0, 0, 6, 6), FontSize = 12 };
            b.Click += (_, _) => { template.Text += t; template.Focus(); template.CaretIndex = template.Text.Length; };
            tokens.Children.Add(b);
        }
        return Page("Saving",
            Section(null, null,
                Row("Folder", Horizontal(folder, choose)),
                Row("Format", Choice(Enum.GetValues<SaveFormat>(), f => f == SaveFormat.Png ? "PNG" : "JPEG", () => Prefs.SaveFormat, v => { Prefs.SaveFormat = v; Preview(); })),
                Toggle("Save high-DPI captures at 100 %", () => Prefs.DownscaleHiDpi, v => Prefs.DownscaleHiDpi = v)),
            Section("File name", "{timecode} is three letters for the time of day, so files sort correctly by name.",
                template, tokens, Row("Example", example)));
    }

    FrameworkElement Destinations()
    {
        var svc = UploadService.Shared;
        var destination = new ComboBox { MinWidth = 260 };
        var list = new StackPanel();
        var options = new List<Destination?>();
        bool filling = false;
        void FillDestinations()
        {
            filling = true;
            destination.Items.Clear();
            options.Clear();
            void Opt(string title, Destination? d) { destination.Items.Add(title); options.Add(d); }
            Opt("None", null);
            Opt(svc.Name(Destination.Amazon), Destination.Amazon);
            foreach (var u in svc.Uploaders) Opt(u.DisplayName, Destination.Uploader(u.Id));
            destination.SelectedIndex = Math.Max(0, options.IndexOf(svc.Destination));
            filling = false;
        }
        destination.SelectionChanged += (_, _) => { if (!filling && destination.SelectedIndex >= 0) svc.Destination = options[destination.SelectedIndex]; };
        void FillUploaders()
        {
            list.Children.Clear();
            foreach (var u in svc.Uploaders)
            {
                var row = new DockPanel { Margin = new Thickness(0, 4, 0, 4) };
                var text = new StackPanel();
                text.Children.Add(new TextBlock { Text = u.DisplayName });
                text.Children.Add(new TextBlock { Text = u.RequestURL, FontSize = 11, Foreground = SystemColors.GrayTextBrush, TextTrimming = TextTrimming.CharacterEllipsis, MaxWidth = 360 });
                var buttons = Horizontal(
                    ActionButton("Edit", () => UploaderEditor.Edit(this, u)),
                    Icons.Button(Icons.Share, "Export as .sxcu", () =>
                    {
                        var d = new SaveFileDialog { FileName = u.DisplayName + ".sxcu", Filter = "Custom uploader|*.sxcu" };
                        if (d.ShowDialog(this) == true) File.WriteAllBytes(d.FileName, u.ExportSXCU());
                    }, 14),
                    Icons.Button(Icons.Delete, "Remove", () =>
                    {
                        if (svc.Destination?.Custom == u.Id) svc.Destination = null;
                        svc.Uploaders.Remove(u);
                    }, 14));
                DockPanel.SetDock(buttons, Dock.Right);
                row.Children.Add(buttons);
                row.Children.Add(text);
                list.Children.Add(row);
            }
        }
        FillDestinations();
        FillUploaders();
        svc.Changed += () => { FillDestinations(); FillUploaders(); };

        var add = new Button { Padding = new Thickness(12, 4, 12, 4), Margin = new Thickness(0, 0, 8, 0) };
        add.Content = Horizontal(new TextBlock { Text = "Add" }, new TextBlock { Text = "", FontFamily = Icons.Fluent, FontSize = 9, Margin = new Thickness(8, 0, 0, 0), VerticalAlignment = VerticalAlignment.Center });
        add.Click += (_, _) =>
        {
            var m = new ContextMenu { PlacementTarget = add, Placement = PlacementMode.Bottom };
            foreach (var p in CustomUploader.Presets)
            {
                var i = new MenuItem { Header = p.DisplayName };
                i.Click += (_, _) =>
                {
                    var n = p with { Id = Guid.NewGuid() };
                    svc.Uploaders.Add(n);
                    if (p.DisplayName == "Imgur") UploaderEditor.Edit(this, n);
                };
                m.Items.Add(i);
            }
            m.Items.Add(new Separator());
            var empty = new MenuItem { Header = "Empty Uploader" };
            empty.Click += (_, _) =>
            {
                var n = CustomUploader.Make("New Uploader", "https://");
                svc.Uploaders.Add(n);
                UploaderEditor.Edit(this, n);
            };
            m.Items.Add(empty);
            m.IsOpen = true;
        };
        var import = ActionButton("Import .sxcu…", () =>
        {
            var d = new OpenFileDialog { Filter = "Custom uploader|*.sxcu;*.json", Multiselect = true };
            if (d.ShowDialog(this) != true) return;
            foreach (var f in d.FileNames)
            {
                try { svc.ImportSXCU(f); }
                catch (Exception ex) { MessageBox.Show(this, ex.Message, "Could not import " + Path.GetFileName(f), MessageBoxButton.OK, MessageBoxImage.Warning); }
            }
        });

        var s3 = Prefs.S3;
        void SetS3(Func<S3Config, S3Config> body) => Prefs.S3 = body(Prefs.S3);
        var secret = new PasswordBox { Password = svc.S3Secret, Width = 300, HorizontalAlignment = HorizontalAlignment.Left };
        secret.LostFocus += (_, _) => svc.S3Secret = secret.Password;

        return Page("Destinations",
            Section(null, "Uploads only happen when you press Upload, or when \"Upload to destination\" is on under General.",
                Row("Upload to", destination)),
            Section("Custom uploaders", "Compatible with ShareX custom uploader files.",
                list, Horizontal(add, import)),
            Section("Amazon S3 or compatible", "Works with Cloudflare R2, Backblaze B2, MinIO and others. The secret key is stored in the Windows Credential Manager.",
                Row("Endpoint", Field(s3.Endpoint, v => SetS3(c => c with { Endpoint = v }))),
                Row("Region", Field(s3.Region, v => SetS3(c => c with { Region = v }))),
                Row("Bucket", Field(s3.Bucket, v => SetS3(c => c with { Bucket = v }))),
                Row("Access key", Field(s3.AccessKey, v => SetS3(c => c with { AccessKey = v }))),
                Row("Secret key", secret),
                Row("Path prefix (optional)", Field(s3.PathPrefix, v => SetS3(c => c with { PathPrefix = v }))),
                Row("Public URL (optional, for example a CDN)", Field(s3.PublicBaseURL, v => SetS3(c => c with { PublicBaseURL = v }))),
                Toggle("Path-style URLs", () => Prefs.S3.PathStyle, v => SetS3(c => c with { PathStyle = v }))),
            Section("After upload", null,
                Toggle("Copy link", () => Prefs.CopyURL, v => Prefs.CopyURL = v),
                Toggle("Open link in browser", () => Prefs.OpenURL, v => Prefs.OpenURL = v),
                Toggle("Show notification", () => Prefs.Notify, v => Prefs.Notify = v)));
    }

    FrameworkElement Scrolling()
    {
        var speed = new Slider { Minimum = 0.25, Maximum = 2, Value = Prefs.ScrollSpeed, Width = 220, IsMoveToPointEnabled = true };
        speed.ValueChanged += (_, e) => Prefs.ScrollSpeed = e.NewValue;
        var speedRow = Horizontal(new TextBlock { Text = "Careful", Foreground = SystemColors.GrayTextBrush, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 8, 0) },
                                  speed, new TextBlock { Text = "Fast", Foreground = SystemColors.GrayTextBrush, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(8, 0, 0, 0) });
        var height = new TextBox { Text = Prefs.ScrollMaxHeight.ToString(), Width = 100, TextAlignment = TextAlignment.Right };
        height.LostFocus += (_, _) =>
        {
            if (int.TryParse(height.Text.Replace(".", "").Replace(",", ""), out var v)) Prefs.ScrollMaxHeight = v;
            height.Text = Prefs.ScrollMaxHeight.ToString();
        };
        return Page("Scrolling",
            Section(null, "Turn on Reverse only if you use a tool that inverts the mouse wheel. Any key press, click or mouse movement stops automatic scrolling.",
                Row("Mode", Choice(Enum.GetValues<ScrollMode>(), m => m == ScrollMode.Automatic ? "Automatic" : "Manual, I scroll myself", () => Prefs.ScrollMode, v => Prefs.ScrollMode = v)),
                Row("Speed", speedRow),
                Row("Maximum height", Horizontal(height, new TextBlock { Text = "px", VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(8, 0, 0, 0) })),
                Toggle("Reverse scroll direction", () => Prefs.ScrollReverse, v => Prefs.ScrollReverse = v)));
    }

    FrameworkElement Advanced()
    {
        var count = new TextBlock { Foreground = SystemColors.GrayTextBrush, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 12, 0) };
        void Count() => count.Text = $"{HistoryStore.Shared.Entries.Count} captures";
        Count();
        HistoryStore.Shared.Entries.CollectionChanged += (_, _) => Count();
        return Page("Advanced",
            Section(null, null,
                Row("Escape in the editor", Choice(Enum.GetValues<EscAction>(), Titles.Of, () => Prefs.EscAction, v => Prefs.EscAction = v)),
                Toggle("Remove line breaks from recognised text", () => Prefs.OcrRemoveBreaks, v => Prefs.OcrRemoveBreaks = v)),
            Section(null, "Lets scripts, launchers and Stream Deck buttons trigger captures, for example exposure://grab/area?then=copy,upload. Any app or web page could use it, so leave it off unless you need it.",
                Toggle("Allow exposure:// commands", () => Prefs.UrlAPI, v => Prefs.UrlAPI = v)),
            Section("History", "Saved files and uploads are not affected by clearing.",
                Horizontal(count,
                    ActionButton("Show", () => HistoryWindow.ShowWindow(false)),
                    ActionButton("Clear…", () =>
                    {
                        if (MessageBox.Show(this, "Saved files and uploads are not affected.", "Clear capture history?", MessageBoxButton.OKCancel, MessageBoxImage.Question) == MessageBoxResult.OK)
                            HistoryStore.Shared.Clear();
                    }))));
    }
}

/// Plain form for one custom uploader. Headers and arguments are edited as "name: value" lines.
static class UploaderEditor
{
    static string Lines(Dictionary<string, string>? d) => d == null ? "" : string.Join("\n", d.OrderBy(k => k.Key).Select(k => $"{k.Key}: {k.Value}"));

    static Dictionary<string, string>? Dict(string s)
    {
        var d = new Dictionary<string, string>();
        foreach (var line in s.Replace("\r", "").Split('\n'))
        {
            int c = line.IndexOf(':');
            if (c <= 0) continue;
            var k = line[..c].Trim();
            if (k.Length > 0) d[k] = line[(c + 1)..].Trim();
        }
        return d.Count == 0 ? null : d;
    }

    static string? Opt(string s) => s.Length == 0 ? null : s;

    public static void Edit(Window owner, CustomUploader u)
    {
        var w = new Window
        {
            Title = "Custom uploader", Owner = owner, Width = 560, Height = 700, ShowInTaskbar = false,
            WindowStartupLocation = WindowStartupLocation.CenterOwner, MinWidth = 460, MinHeight = 400,
        };
        TextBox Box(string? v, bool multi = false, bool mono = false) => new()
        {
            Text = v ?? "", AcceptsReturn = multi, Height = multi ? 64 : double.NaN, TextWrapping = multi ? TextWrapping.NoWrap : TextWrapping.NoWrap,
            VerticalScrollBarVisibility = multi ? ScrollBarVisibility.Auto : ScrollBarVisibility.Disabled,
            FontFamily = mono ? new FontFamily("Cascadia Mono, Consolas") : SystemFonts.MessageFontFamily, Margin = new Thickness(0, 3, 0, 3),
        };
        var name = Box(u.Name);
        var method = new ComboBox { Margin = new Thickness(0, 3, 0, 3), HorizontalAlignment = HorizontalAlignment.Left, MinWidth = 120 };
        foreach (var m in new[] { "POST", "PUT", "PATCH", "GET", "DELETE" }) method.Items.Add(m);
        method.SelectedItem = (u.RequestMethod ?? "POST").ToUpperInvariant();
        var url = Box(u.RequestURL);
        var body = new ComboBox { Margin = new Thickness(0, 3, 0, 3), HorizontalAlignment = HorizontalAlignment.Left, MinWidth = 180 };
        foreach (var b in Enum.GetValues<CustomUploader.BodyType>()) body.Items.Add(b);
        body.SelectedItem = u.Body ?? CustomUploader.BodyType.MultipartFormData;
        var field = Box(u.FileFormName);
        var parameters = Box(Lines(u.Parameters), true, true);
        var headers = Box(Lines(u.Headers), true, true);
        var arguments = Box(Lines(u.Arguments), true, true);
        var link = Box(u.Url, mono: true);
        var thumb = Box(u.ThumbnailURL, mono: true);
        var deletion = Box(u.DeletionURL, mono: true);
        var error = Box(u.ErrorMessage, mono: true);

        var form = new Grid { Margin = new Thickness(20, 12, 20, 12) };
        form.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(140) });
        form.ColumnDefinitions.Add(new ColumnDefinition());
        int row = 0;
        void Add(string label, UIElement c)
        {
            form.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            var l = new TextBlock { Text = label, VerticalAlignment = VerticalAlignment.Top, Margin = new Thickness(0, 9, 12, 0) };
            Grid.SetRow(l, row); Grid.SetRow(c, row); Grid.SetColumn(c, 1);
            form.Children.Add(l); form.Children.Add(c);
            row++;
        }
        void Header(string text)
        {
            form.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            var t = new TextBlock { Text = text, FontWeight = FontWeights.SemiBold, Margin = new Thickness(0, 14, 0, 2) };
            Grid.SetRow(t, row); Grid.SetColumnSpan(t, 2);
            form.Children.Add(t);
            row++;
        }
        Add("Name", name);
        Add("Method", method);
        Add("Request URL", url);
        Add("Body", body);
        Add("File field name", field);
        Header("Request");
        Add("Query parameters", parameters);
        Add("Headers", headers);
        Add("Body arguments", arguments);
        Header("Response");
        Add("Link", link);
        Add("Thumbnail", thumb);
        Add("Deletion link", deletion);
        Add("Error message", error);
        form.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        var hint = new TextBlock
        {
            Text = "Use {json:data.link}, {xml:/path}, {regex:pattern|1}, {header:name} or {response}. Leave Link empty if the response is the link itself.",
            TextWrapping = TextWrapping.Wrap, Foreground = SystemColors.GrayTextBrush, FontSize = 12, Margin = new Thickness(0, 6, 0, 0),
        };
        Grid.SetRow(hint, row); Grid.SetColumnSpan(hint, 2);
        form.Children.Add(hint);

        var save = new Button { Content = "Save", IsDefault = true, MinWidth = 90, Margin = new Thickness(0, 0, 8, 0) };
        save.Click += (_, _) =>
        {
            var updated = u with
            {
                Name = Opt(name.Text.Trim()), RequestMethod = method.SelectedItem as string, RequestURL = url.Text.Trim(),
                Body = body.SelectedItem as CustomUploader.BodyType?, FileFormName = Opt(field.Text.Trim()),
                Parameters = Dict(parameters.Text), Headers = Dict(headers.Text), Arguments = Dict(arguments.Text),
                Url = Opt(link.Text.Trim()), ThumbnailURL = Opt(thumb.Text.Trim()), DeletionURL = Opt(deletion.Text.Trim()), ErrorMessage = Opt(error.Text.Trim()),
            };
            UploadService.Shared.Replace(updated);
            w.DialogResult = true;
        };
        var buttons = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right, Margin = new Thickness(20, 10, 20, 14) };
        buttons.Children.Add(save);
        buttons.Children.Add(new Button { Content = "Cancel", IsCancel = true, MinWidth = 90 });
        var root = new DockPanel();
        DockPanel.SetDock(buttons, Dock.Bottom);
        root.Children.Add(buttons);
        root.Children.Add(new ScrollViewer { Content = form, VerticalScrollBarVisibility = ScrollBarVisibility.Auto });
        w.Content = root;
        w.ShowDialog();
    }
}
