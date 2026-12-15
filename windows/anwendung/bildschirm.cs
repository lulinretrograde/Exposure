using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text;
using Exposure.Core;
using SkiaSharp;
using static Exposure.Native;

namespace Exposure;

/// A display in physical pixels (the process is per-monitor DPI aware, so Win32 reports real pixels).
sealed record Monitor(IntPtr Handle, string Name, RECT Bounds, RECT Work, double Scale)
{
    public IntRect Local(RECT r) => new(r.Left - Bounds.Left, r.Top - Bounds.Top, r.Width, r.Height);
}

/// A top-level window that can be picked in window mode, with its visible frame in physical pixels.
sealed record WindowInfo(IntPtr Handle, RECT Frame, string Title, string App, bool Maximized);

class CaptureException(string message) : Exception(message);

/// GDI screen capture. Our floating windows mark themselves excluded from capture, so they never show up.
static class Screens
{
    public static List<Monitor> All()
    {
        var list = new List<Monitor>();
        EnumDisplayMonitors(IntPtr.Zero, IntPtr.Zero, (IntPtr h, IntPtr _, ref RECT _, IntPtr _) =>
        {
            if (Info(h) is { } m) list.Add(m);
            return true;
        }, IntPtr.Zero);
        return list;
    }

    static Monitor? Info(IntPtr h)
    {
        var mi = new MONITORINFOEX { cbSize = Marshal.SizeOf<MONITORINFOEX>() };
        if (!GetMonitorInfo(h, ref mi)) return null;
        double scale = GetDpiForMonitor(h, 0, out var dx, out _) == 0 ? dx / 96.0 : 1;
        return new Monitor(h, mi.szDevice, mi.rcMonitor, mi.rcWork, scale);
    }

    public static Monitor UnderCursor()
    {
        GetCursorPos(out var p);
        return Info(MonitorFromPoint(p, 2)) ?? All()[0];
    }

    public static Monitor? Named(string name) => All().FirstOrDefault(m => m.Name == name);

    /// Copies a rectangle of the desktop (absolute physical pixels) into an opaque image.
    public static SKImage CaptureRect(RECT r)
    {
        int w = Math.Max(1, r.Width), h = Math.Max(1, r.Height);
        IntPtr screen = GetDC(IntPtr.Zero), mem = CreateCompatibleDC(screen);
        var bmi = new BITMAPINFOHEADER { biSize = Marshal.SizeOf<BITMAPINFOHEADER>(), biWidth = w, biHeight = -h, biPlanes = 1, biBitCount = 32 };
        IntPtr dib = CreateDIBSection(screen, ref bmi, 0, out var bits, IntPtr.Zero, 0);
        try
        {
            if (dib == IntPtr.Zero) throw new CaptureException("Windows could not allocate the capture bitmap.");
            var old = SelectObject(mem, dib);
            bool ok = BitBlt(mem, 0, 0, w, h, screen, r.Left, r.Top, SRCCOPY | CAPTUREBLT);
            SelectObject(mem, old);
            if (!ok) throw new CaptureException("Windows refused to copy the screen. Secure desktops (UAC prompts, the lock screen) cannot be captured.");
            var data = new byte[w * h * 4];
            Marshal.Copy(bits, data, 0, data.Length);
            // GDI leaves the alpha byte undefined.
            for (int i = 3; i < data.Length; i += 4) data[i] = 255;
            return ImageUtil.FromBgra(data, w, h);
        }
        finally
        {
            if (dib != IntPtr.Zero) DeleteObject(dib);
            DeleteDC(mem);
            ReleaseDC(IntPtr.Zero, screen);
        }
    }

    /// Captures `local` (monitor-local physical pixels; null = whole monitor).
    public static Capture Capture(Monitor m, IntRect? local, string mode)
    {
        var r = (local ?? new IntRect(0, 0, m.Bounds.Width, m.Bounds.Height)).Clamped(m.Bounds.Width, m.Bounds.Height);
        if (r.IsEmpty) throw new CaptureException("The selected area is empty.");
        var abs = new RECT { Left = m.Bounds.Left + r.X, Top = m.Bounds.Top + r.Y, Right = m.Bounds.Left + r.MaxX, Bottom = m.Bounds.Top + r.MaxY };
        var fg = WindowAt(GetForegroundWindow());
        return new Capture
        {
            Image = CaptureRect(abs), Scale = m.Scale, Monitor = m.Name, Rect = r, Mode = mode,
            SourceApp = fg?.App ?? "", SourceWindow = fg?.Title ?? "",
        };
    }

    // Windows

    static readonly HashSet<string> SkippedClasses = ["Progman", "WorkerW", "Shell_TrayWnd", "Shell_SecondaryTrayWnd", "Windows.UI.Core.CoreWindow"];

    /// Visible top-level windows of other apps on `m`, front to back.
    public static List<WindowInfo> Windows(Monitor m)
    {
        var list = new List<WindowInfo>();
        uint own = (uint)Environment.ProcessId;
        EnumWindows((h, _) =>
        {
            if (!IsWindowVisible(h) || IsIconic(h)) return true;
            if (DwmGetWindowAttribute(h, DWMWA_CLOAKED, out int cloaked, 4) == 0 && cloaked != 0) return true;
            GetWindowThreadProcessId(h, out var pid);
            if (pid == own) return true;
            long ex = GetWindowLongPtr(h, GWL_EXSTYLE).ToInt64();
            if ((ex & WS_EX_TOOLWINDOW) != 0 && (ex & WS_EX_APPWINDOW) == 0) return true;
            var cls = new StringBuilder(256);
            GetClassName(h, cls, 256);
            if (SkippedClasses.Contains(cls.ToString())) return true;
            if (WindowAt(h, pid) is not { } w) return true;
            if (w.Frame.Width <= 40 || w.Frame.Height <= 40) return true;
            if (w.Frame.Right <= m.Bounds.Left || w.Frame.Left >= m.Bounds.Right || w.Frame.Bottom <= m.Bounds.Top || w.Frame.Top >= m.Bounds.Bottom) return true;
            list.Add(w);
            return true;
        }, IntPtr.Zero);
        return list;
    }

    static WindowInfo? WindowAt(IntPtr h, uint pid = 0)
    {
        if (h == IntPtr.Zero) return null;
        if (pid == 0) GetWindowThreadProcessId(h, out pid);
        if (DwmGetWindowAttribute(h, DWMWA_EXTENDED_FRAME_BOUNDS, out RECT frame, Marshal.SizeOf<RECT>()) != 0 && !GetWindowRect(h, out frame)) return null;
        var title = new StringBuilder(512);
        GetWindowText(h, title, 512);
        return new WindowInfo(h, frame, title.ToString(), AppName(pid), IsZoomed(h));
    }

    static readonly Dictionary<uint, string> appNames = [];

    /// Product description of the process (for example "Microsoft Edge"), else the file name.
    static string AppName(uint pid)
    {
        if (appNames.TryGetValue(pid, out var cached)) return cached;
        string name = "";
        var hp = OpenProcess(0x1000, false, pid);  // PROCESS_QUERY_LIMITED_INFORMATION
        if (hp != IntPtr.Zero)
        {
            var sb = new StringBuilder(1024);
            int size = sb.Capacity;
            if (QueryFullProcessImageName(hp, 0, sb, ref size))
            {
                var path = sb.ToString();
                try { name = FileVersionInfo.GetVersionInfo(path).FileDescription ?? ""; } catch { }
                if (string.IsNullOrWhiteSpace(name)) name = Path.GetFileNameWithoutExtension(path);
            }
            CloseHandle(hp);
        }
        appNames[pid] = name;
        return name;
    }

    /// Renders one window independent of what covers it. Falls back to the screen pixels when the
    /// app does not draw for PrintWindow (some GPU-heavy apps return black).
    public static SKImage CaptureWindow(WindowInfo w)
    {
        GetWindowRect(w.Handle, out var full);
        int fw = Math.Max(1, full.Width), fh = Math.Max(1, full.Height);
        IntPtr screen = GetDC(IntPtr.Zero), mem = CreateCompatibleDC(screen);
        var bmi = new BITMAPINFOHEADER { biSize = Marshal.SizeOf<BITMAPINFOHEADER>(), biWidth = fw, biHeight = -fh, biPlanes = 1, biBitCount = 32 };
        IntPtr dib = CreateDIBSection(screen, ref bmi, 0, out var bits, IntPtr.Zero, 0);
        byte[]? data = null;
        try
        {
            if (dib != IntPtr.Zero)
            {
                var old = SelectObject(mem, dib);
                bool ok = PrintWindow(w.Handle, mem, PW_RENDERFULLCONTENT);
                SelectObject(mem, old);
                if (ok)
                {
                    data = new byte[fw * fh * 4];
                    Marshal.Copy(bits, data, 0, data.Length);
                }
            }
        }
        finally
        {
            if (dib != IntPtr.Zero) DeleteObject(dib);
            DeleteDC(mem);
            ReleaseDC(IntPtr.Zero, screen);
        }
        var crop = new IntRect(w.Frame.Left - full.Left, w.Frame.Top - full.Top, w.Frame.Width, w.Frame.Height);
        if (data == null || LooksBlank(data, fw, fh, crop)) return CaptureRect(w.Frame);
        for (int i = 3; i < data.Length; i += 4) data[i] = 255;
        using var all = ImageUtil.FromBgra(data, fw, fh);
        return ImageUtil.Crop(all, crop).ToRasterImage(true);
    }

    static bool LooksBlank(byte[] bgra, int w, int h, IntRect r)
    {
        var c = r.Clamped(w, h);
        if (c.IsEmpty) return true;
        int stepX = Math.Max(1, c.Width / 40), stepY = Math.Max(1, c.Height / 40);
        for (int y = c.MinY; y < c.MaxY; y += stepY)
            for (int x = c.MinX; x < c.MaxX; x += stepX)
            {
                int i = (y * w + x) * 4;
                if (bgra[i] != 0 || bgra[i + 1] != 0 || bgra[i + 2] != 0) return false;
            }
        return true;
    }

    public static string? WallpaperPath()
    {
        var sb = new StringBuilder(1024);
        return SystemParametersInfo(SPI_GETDESKWALLPAPER, (uint)sb.Capacity, sb, 0) && File.Exists(sb.ToString()) ? sb.ToString() : null;
    }
}
