using System;
using System.Collections.Generic;
using System.Globalization;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using Microsoft.Win32;
using static Exposure.Native;

namespace Exposure;

/// Notification area icon with a native popup menu, the Windows counterpart of the menu bar item.
sealed class TrayIcon : IDisposable
{
    const uint CallbackMessage = 0x8000 + 1;   // WM_APP + 1
    const int WM_CONTEXTMENU = 0x7B, NIN_SELECT = 0x400, NIN_KEYSELECT = 0x401, WM_SETTINGCHANGE = 0x1A, WM_DPICHANGED = 0x2E0;
    static readonly uint TaskbarCreated = RegisterWindowMessage("TaskbarCreated");
    IntPtr hIcon;
    bool added;
    readonly Dictionary<int, Action> commands = [];

    public TrayIcon()
    {
        MessageWindow.Shared.Message += OnMessage;
        Add();
    }

    NOTIFYICONDATA Data(uint flags) => new()
    {
        cbSize = Marshal.SizeOf<NOTIFYICONDATA>(),
        hWnd = MessageWindow.Shared.Handle,
        uID = 1,
        uFlags = flags,
        uCallbackMessage = CallbackMessage,
        hIcon = hIcon,
        szTip = "Exposure",
        szInfo = "", szInfoTitle = "",
        uVersion = 4,
    };

    void Add()
    {
        var old = hIcon;
        hIcon = MakeIcon();
        var d = Data(NIF_MESSAGE | NIF_ICON | NIF_TIP | NIF_SHOWTIP);
        added = Shell_NotifyIcon(added ? NIM_MODIFY : NIM_ADD, ref d) || added;
        Shell_NotifyIcon(NIM_SETVERSION, ref d);
        if (old != IntPtr.Zero) DestroyIcon(old);
    }

    bool OnMessage(int msg, IntPtr w, IntPtr l)
    {
        if (msg == (int)TaskbarCreated) { added = false; Add(); return false; }
        if (msg is WM_SETTINGCHANGE or WM_DPICHANGED) { Dispatcher.CurrentDispatcher.BeginInvoke(Add); return false; }
        if (msg != CallbackMessage) return false;
        int ev = (int)((long)l & 0xFFFF);
        if (ev is WM_CONTEXTMENU or NIN_SELECT or NIN_KEYSELECT)
        {
            int x = (short)((long)w & 0xFFFF), y = (short)(((long)w >> 16) & 0xFFFF);
            ShowMenu(x, y);
        }
        return true;
    }

    /// The camera glyph from Segoe Fluent Icons, white on a dark taskbar and black on a light one.
    static IntPtr MakeIcon()
    {
        int size = Math.Max(16, (int)Math.Round(16 * Screens.All()[0].Scale));
        bool light = Registry.GetValue(@"HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize", "SystemUsesLightTheme", 0) is int v && v == 1;
        var brush = light ? Brushes.Black : Brushes.White;
        var visual = new DrawingVisual();
        using (var dc = visual.RenderOpen())
        {
            var ft = new FormattedText(Icons.Camera, CultureInfo.InvariantCulture, FlowDirection.LeftToRight,
                new Typeface(Icons.Fluent, FontStyles.Normal, FontWeights.Normal, FontStretches.Normal), size, brush, 1);
            dc.DrawText(ft, new Point((size - ft.Width) / 2, (size - ft.Height) / 2));
        }
        var rtb = new RenderTargetBitmap(size, size, 96, 96, PixelFormats.Pbgra32);
        rtb.Render(visual);
        var px = new byte[size * size * 4];
        rtb.CopyPixels(px, size * 4, 0);
        return IconFromPixels(px, size);
    }

    [StructLayout(LayoutKind.Sequential)]
    struct ICONINFO { public bool fIcon; public int xHotspot, yHotspot; public IntPtr hbmMask, hbmColor; }
    [DllImport("user32.dll")] static extern IntPtr CreateIconIndirect(ref ICONINFO info);
    [DllImport("gdi32.dll")] static extern IntPtr CreateBitmap(int w, int h, uint planes, uint bpp, byte[]? bits);

    static IntPtr IconFromPixels(byte[] pbgra, int size)
    {
        // Icons take straight alpha.
        for (int i = 0; i < pbgra.Length; i += 4)
        {
            byte a = pbgra[i + 3];
            if (a is 0 or 255) continue;
            for (int c = 0; c < 3; c++) pbgra[i + c] = (byte)Math.Min(255, pbgra[i + c] * 255 / a);
        }
        IntPtr screen = GetDC(IntPtr.Zero);
        var bmi = new BITMAPINFOHEADER { biSize = Marshal.SizeOf<BITMAPINFOHEADER>(), biWidth = size, biHeight = -size, biPlanes = 1, biBitCount = 32 };
        IntPtr color = CreateDIBSection(screen, ref bmi, 0, out var bits, IntPtr.Zero, 0);
        ReleaseDC(IntPtr.Zero, screen);
        Marshal.Copy(pbgra, 0, bits, pbgra.Length);
        IntPtr mask = CreateBitmap(size, size, 1, 1, new byte[((size + 15) / 16) * 2 * size]);
        var info = new ICONINFO { fIcon = true, hbmColor = color, hbmMask = mask };
        var h = CreateIconIndirect(ref info);
        DeleteObject(color);
        DeleteObject(mask);
        return h;
    }

    void ShowMenu(int x, int y)
    {
        commands.Clear();
        var menu = CreatePopupMenu();
        int next = 1;
        void Item(IntPtr m, string title, Action run, bool check = false, HotkeyAction? hotkey = null)
        {
            if (hotkey is { } a && Hotkeys.Get(a) is { } sc) title += "\t" + sc.Display;
            commands[next] = run;
            AppendMenu(m, MF_STRING | (check ? MF_CHECKED : 0), (UIntPtr)next++, title);
        }
        void Capture(string title, HotkeyAction a) => Item(menu, title, () =>
        {
            // Let the menu close before the screen is frozen.
            var t = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(150) };
            t.Tick += (_, _) => { t.Stop(); CaptureCoordinator.Shared.Perform(a); };
            t.Start();
        }, hotkey: a);
        void Sep() => AppendMenu(menu, MF_SEPARATOR, UIntPtr.Zero, null);

        Capture("Capture Area", HotkeyAction.Area);
        Capture("Capture Fullscreen", HotkeyAction.Fullscreen);
        Capture("Capture Window", HotkeyAction.Window);
        Capture("Capture Scrolling", HotkeyAction.Scrolling);
        Capture("Capture Scrolling Upwards", HotkeyAction.ScrollingReverse);
        Capture("Repeat Last Area", HotkeyAction.RepeatArea);
        Capture("Capture in 3 Seconds", HotkeyAction.Delayed);
        Sep();
        Capture("Capture Text", HotkeyAction.Ocr);
        Sep();
        Item(menu, "Open from Clipboard", CaptureCoordinator.Shared.LoadClipboard, hotkey: HotkeyAction.LoadClipboard);
        Item(menu, "Open File…", CaptureCoordinator.Shared.LoadFile, hotkey: HotkeyAction.LoadFile);
        Item(menu, "Reopen Last Capture", EditorWindow.Shared.Reopen);
        Sep();
        Item(menu, "History…", () => HistoryWindow.ShowWindow(false));
        var sub = CreatePopupMenu();
        var svc = UploadService.Shared;
        var dest = svc.Destination;
        Item(sub, "None", () => svc.Destination = null, dest == null);
        Item(sub, svc.Name(Destination.Amazon), () => svc.Destination = Destination.Amazon, dest?.S3 == true);
        if (svc.Uploaders.Count > 0) AppendMenu(sub, MF_SEPARATOR, UIntPtr.Zero, null);
        foreach (var u in svc.Uploaders)
        {
            var id = u.Id;
            Item(sub, u.DisplayName.Replace("&", "&&"), () => svc.Destination = Destination.Uploader(id), dest?.Custom == id);
        }
        AppendMenu(menu, MF_POPUP, (UIntPtr)(ulong)sub, "Upload Destination");
        Sep();
        Item(menu, "Settings…", () => SettingsWindow.ShowTab(null));
        Item(menu, "Quit Exposure", App.Current.Quit);

        var hwnd = MessageWindow.Shared.Handle;
        // Without this the menu does not close when clicking elsewhere.
        SetForegroundWindow(hwnd);
        int cmd = TrackPopupMenuEx(menu, TPM_RETURNCMD | TPM_RIGHTBUTTON | TPM_BOTTOMALIGN, x, y, hwnd, IntPtr.Zero);
        DestroyMenu(menu);
        if (cmd > 0 && commands.TryGetValue(cmd, out var run)) run();
    }

    public void Dispose()
    {
        MessageWindow.Shared.Message -= OnMessage;
        var d = Data(0);
        Shell_NotifyIcon(NIM_DELETE, ref d);
        added = false;
        if (hIcon != IntPtr.Zero) { DestroyIcon(hIcon); hIcon = IntPtr.Zero; }
    }
}
