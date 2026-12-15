using System;
using System.ComponentModel;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Imaging;

namespace Exposure;

/// Captures as a grid of thumbnails and uploads as a list, both searchable.
sealed class HistoryWindow : Window
{
    static HistoryWindow? shared;
    readonly ListBox captures = new();
    readonly ListView uploads = new();
    readonly TextBox search = new() { Width = 220 };
    readonly RadioButton capturesTab = new() { Content = "Captures", IsChecked = true, GroupName = "history" };
    readonly RadioButton uploadsTab = new() { Content = "Uploads", GroupName = "history" };
    readonly TextBlock empty = new() { HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center, Foreground = SystemColors.GrayTextBrush, TextAlignment = TextAlignment.Center };

    public static void ShowWindow(bool uploads)
    {
        shared ??= new HistoryWindow();
        (uploads ? shared.uploadsTab : shared.capturesTab).IsChecked = true;
        shared.Refresh();
        shared.Show();
        if (shared.WindowState == WindowState.Minimized) shared.WindowState = WindowState.Normal;
        shared.Activate();
    }

    HistoryWindow()
    {
        Title = "History";
        Width = 800; Height = 560;
        MinWidth = 480; MinHeight = 320;
        Icon = App.WindowIcon;
        WindowStartupLocation = WindowStartupLocation.CenterScreen;

        foreach (var t in new[] { capturesTab, uploadsTab })
        {
            t.Style = (Style)FindResource(typeof(ToggleButton));
            t.Padding = new Thickness(14, 4, 14, 4);
            t.Checked += (_, _) => Refresh();
        }
        var tabs = new StackPanel { Orientation = Orientation.Horizontal };
        tabs.Children.Add(capturesTab);
        tabs.Children.Add(uploadsTab);
        uploadsTab.Margin = new Thickness(4, 0, 0, 0);

        search.TextChanged += (_, _) => Refresh();
        var searchBox = new Grid();
        searchBox.Children.Add(search);
        var placeholder = new TextBlock { Text = "Search", Foreground = SystemColors.GrayTextBrush, IsHitTestVisible = false, Margin = new Thickness(12, 0, 0, 0), VerticalAlignment = VerticalAlignment.Center };
        search.TextChanged += (_, _) => placeholder.Visibility = search.Text.Length == 0 ? Visibility.Visible : Visibility.Collapsed;
        searchBox.Children.Add(placeholder);

        var top = new DockPanel { Margin = new Thickness(16, 12, 16, 8) };
        DockPanel.SetDock(searchBox, Dock.Right);
        top.Children.Add(searchBox);
        top.Children.Add(tabs);

        // Captures: wrapping grid of cells.
        captures.BorderThickness = new Thickness(0);
        captures.Background = Brushes.Transparent;
        ScrollViewer.SetHorizontalScrollBarVisibility(captures, ScrollBarVisibility.Disabled);
        captures.ItemsPanel = new ItemsPanelTemplate(new FrameworkElementFactory(typeof(WrapPanel)));
        captures.SelectionMode = SelectionMode.Extended;
        captures.MouseDoubleClick += (_, e) => { if (Selected() is { } h) Open(h); };
        captures.KeyDown += (_, e) =>
        {
            if (e.Key == Key.Return && Selected() is { } h) Open(h);
            if (e.Key == Key.Delete) foreach (var x in captures.SelectedItems.Cast<FrameworkElement>().Select(c => (HistoryEntry)c.Tag).ToList()) HistoryStore.Shared.Remove(x.Id);
        };
        captures.ContextMenuOpening += (_, e) => { if (Selected() is { } h) captures.ContextMenu = CaptureMenu(h); else e.Handled = true; };
        captures.ContextMenu = new ContextMenu();

        // Uploads: list with columns.
        var grid = new GridView();
        grid.Columns.Add(new GridViewColumn { Header = "Name", Width = 220, DisplayMemberBinding = new System.Windows.Data.Binding(nameof(UploadRecord.FileName)) });
        grid.Columns.Add(new GridViewColumn { Header = "Link", Width = 270, DisplayMemberBinding = new System.Windows.Data.Binding(nameof(UploadRecord.Url)) });
        grid.Columns.Add(new GridViewColumn { Header = "Destination", Width = 130, DisplayMemberBinding = new System.Windows.Data.Binding(nameof(UploadRecord.Destination)) });
        grid.Columns.Add(new GridViewColumn { Header = "Date", Width = 140, DisplayMemberBinding = new System.Windows.Data.Binding(nameof(UploadRecord.Date)) { StringFormat = "g", ConverterCulture = System.Globalization.CultureInfo.CurrentCulture } });
        uploads.View = grid;
        uploads.SelectionMode = SelectionMode.Extended;
        uploads.BorderThickness = new Thickness(0);
        uploads.MouseDoubleClick += (_, _) => { foreach (UploadRecord r in uploads.SelectedItems) Shell.Open(r.Url); };
        uploads.ContextMenuOpening += (_, e) => { if (uploads.SelectedItems.Count > 0) uploads.ContextMenu = UploadMenu(); else e.Handled = true; };
        uploads.ContextMenu = new ContextMenu();

        var body = new Grid();
        body.Children.Add(captures);
        body.Children.Add(uploads);
        body.Children.Add(empty);
        var root = new DockPanel();
        DockPanel.SetDock(top, Dock.Top);
        root.Children.Add(top);
        root.Children.Add(body);
        Content = root;

        HistoryStore.Shared.Entries.CollectionChanged += (_, _) => { if (IsVisible) Refresh(); };
        UploadService.Shared.Records.CollectionChanged += (_, _) => { if (IsVisible) Refresh(); };
    }

    protected override void OnClosing(CancelEventArgs e)
    {
        if (App.Current.IsQuitting) return;
        e.Cancel = true;
        Hide();
    }

    HistoryEntry? Selected() => (captures.SelectedItem as FrameworkElement)?.Tag as HistoryEntry;

    bool Matches(string s) => search.Text.Length == 0 || s.Contains(search.Text, StringComparison.CurrentCultureIgnoreCase);

    void Refresh()
    {
        bool showUploads = uploadsTab.IsChecked == true;
        captures.Visibility = showUploads ? Visibility.Collapsed : Visibility.Visible;
        uploads.Visibility = showUploads ? Visibility.Visible : Visibility.Collapsed;
        if (showUploads)
        {
            var rows = UploadService.Shared.Records.Where(r => Matches($"{r.FileName} {r.Url}")).ToList();
            uploads.ItemsSource = rows;
            empty.Text = UploadService.Shared.Records.Count == 0 ? "No Uploads\nLinks to uploaded images appear here." : "";
        }
        else
        {
            captures.Items.Clear();
            foreach (var e in HistoryStore.Shared.Entries.Where(e => Matches($"{e.App} {e.Mode} {e.UploadURL} {e.SavedPath}")))
                captures.Items.Add(Cell(e));
            empty.Text = HistoryStore.Shared.Entries.Count == 0 ? "No Captures\nScreenshots you take appear here." : "";
        }
        empty.Visibility = empty.Text.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
    }

    FrameworkElement Cell(HistoryEntry e)
    {
        var img = new Image { Stretch = Stretch.Uniform };
        RenderOptions.SetBitmapScalingMode(img, BitmapScalingMode.HighQuality);
        var path = HistoryStore.Shared.ThumbnailPath(e.Id);
        if (File.Exists(path))
        {
            var bmp = new BitmapImage();
            bmp.BeginInit();
            bmp.CacheOption = BitmapCacheOption.OnLoad;
            bmp.CreateOptions = BitmapCreateOptions.IgnoreImageCache;
            bmp.UriSource = new Uri(path);
            bmp.EndInit();
            img.Source = bmp;
        }
        var picture = new Border
        {
            Height = 120, Width = 184, CornerRadius = new CornerRadius(6), ClipToBounds = true,
            Background = new SolidColorBrush(Color.FromArgb(30, 128, 128, 128)),
            BorderBrush = new SolidColorBrush(Color.FromArgb(50, 128, 128, 128)), BorderThickness = new Thickness(1),
            Child = img,
        };
        var title = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 6, 0, 0) };
        string name = e.App.Length > 0 ? e.App : CultureInfo.CurrentCulture.TextInfo.ToTitleCase(e.Mode);
        title.Children.Add(new TextBlock { Text = name, TextTrimming = TextTrimming.CharacterEllipsis, MaxWidth = 160 });
        if (e.UploadURL != null) title.Children.Add(new TextBlock { Text = Icons.Link, FontFamily = Icons.Fluent, Margin = new Thickness(6, 2, 0, 0), Foreground = SystemColors.GrayTextBrush, ToolTip = e.UploadURL });
        var stack = new StackPanel { Width = 184, Margin = new Thickness(6) };
        stack.Children.Add(picture);
        stack.Children.Add(title);
        stack.Children.Add(new TextBlock { Text = $"{e.Date:g}  {e.Width} × {e.Height}", FontSize = 11, Foreground = SystemColors.GrayTextBrush });
        stack.Tag = e;
        return stack;
    }

    static void Open(HistoryEntry e)
    {
        if (HistoryStore.Shared.Load(e.Id) is { } s) EditorWindow.Shared.Open(s);
    }

    ContextMenu CaptureMenu(HistoryEntry e)
    {
        var m = new ContextMenu();
        void Add(string title, Action run) { var i = new MenuItem { Header = title }; i.Click += (_, _) => run(); m.Items.Add(i); }
        Add("Open in Editor", () => Open(e));
        Add("Copy Image", () => { if (HistoryStore.Shared.Load(e.Id) is { } s) Output.CopyImage(Renderer.Export(s)); });
        if (e.UploadURL is { } u)
        {
            Add("Copy Link", () => Output.CopyString(u));
            Add("Open Link", () => Shell.Open(u));
        }
        else Add("Upload", () => { if (HistoryStore.Shared.Load(e.Id) is { } s) Output.Upload(s); });
        if (e.SavedPath is { } p && File.Exists(p)) Add("Show in Folder", () => Shell.Reveal(p));
        Add("Pin", () => { if (HistoryStore.Shared.Load(e.Id) is { } s) PinWindow.Show(s); });
        m.Items.Add(new Separator());
        Add("Remove from History", () => HistoryStore.Shared.Remove(e.Id));
        return m;
    }

    ContextMenu UploadMenu()
    {
        var picked = uploads.SelectedItems.Cast<UploadRecord>().ToList();
        var m = new ContextMenu();
        MenuItem Add(string title, Action run) { var i = new MenuItem { Header = title }; i.Click += (_, _) => run(); m.Items.Add(i); return i; }
        Add("Copy Link", () => Output.CopyString(string.Join("\n", picked.Select(r => r.Url))));
        Add("Open Link", () => { foreach (var r in picked) Shell.Open(r.Url); });
        m.Items.Add(new Separator());
        Add("Delete from Server", async () => { foreach (var r in picked) await UploadService.Shared.Delete(r); }).IsEnabled = picked.All(r => r.DeletionURL != null);
        Add("Remove from List", () => { foreach (var r in picked) UploadService.Shared.Forget(r); });
        return m;
    }
}
