using System;
using System.Runtime.InteropServices;
using static Exposure.Native;

namespace Exposure;

/// System-wide keyboard and mouse hooks (no permission needed on Windows). Used to stop automatic
/// scrolling on any user input and to dismiss the thumbnail on a click elsewhere. Events we inject
/// ourselves (scroll wheel, cursor warps) carry the injected flag and are skipped.
sealed class InputWatcher : IDisposable
{
    public enum Kind { Key, MouseDown, MouseMove, Wheel }
    public readonly record struct Event(Kind Kind, int Key, int X, int Y);

    readonly Action<Event> handler;
    readonly LowLevelProc keyProc, mouseProc;   // kept alive: the hook calls back into them
    IntPtr keyHook, mouseHook;
    int lastX = int.MinValue, lastY;

    public InputWatcher(Action<Event> handler, bool keys = true, bool mouse = true)
    {
        this.handler = handler;
        keyProc = KeyHook;
        mouseProc = MouseHook;
        var mod = GetModuleHandle(null);
        if (keys) keyHook = SetWindowsHookEx(WH_KEYBOARD_LL, keyProc, mod, 0);
        if (mouse) mouseHook = SetWindowsHookEx(WH_MOUSE_LL, mouseProc, mod, 0);
    }

    IntPtr KeyHook(int code, IntPtr w, IntPtr l)
    {
        if (code >= 0 && (w == WM_KEYDOWN || w == WM_SYSKEYDOWN))
        {
            var k = Marshal.PtrToStructure<KBDLLHOOKSTRUCT>(l);
            if ((k.flags & LLKHF_INJECTED) == 0) Post(new Event(Kind.Key, (int)k.vkCode, 0, 0));
        }
        return CallNextHookEx(keyHook, code, w, l);
    }

    IntPtr MouseHook(int code, IntPtr w, IntPtr l)
    {
        if (code >= 0)
        {
            var m = Marshal.PtrToStructure<MSLLHOOKSTRUCT>(l);
            if ((m.flags & LLMHF_INJECTED) == 0)
            {
                int msg = (int)w;
                if (msg is WM_LBUTTONDOWN or WM_RBUTTONDOWN or WM_MBUTTONDOWN) Post(new Event(Kind.MouseDown, msg, m.pt.X, m.pt.Y));
                else if (msg is WM_MOUSEWHEEL or WM_MOUSEHWHEEL) Post(new Event(Kind.Wheel, 0, m.pt.X, m.pt.Y));
                else if (msg == WM_MOUSEMOVE)
                {
                    // Report movement only after a few pixels so a resting hand on the mouse does not count.
                    if (lastX == int.MinValue) { lastX = m.pt.X; lastY = m.pt.Y; }
                    else if (Math.Abs(m.pt.X - lastX) + Math.Abs(m.pt.Y - lastY) >= 3)
                    {
                        lastX = m.pt.X; lastY = m.pt.Y;
                        Post(new Event(Kind.MouseMove, 0, m.pt.X, m.pt.Y));
                    }
                }
            }
        }
        return CallNextHookEx(mouseHook, code, w, l);
    }

    // Hook callbacks must return fast; the handler runs after the input has been passed on.
    void Post(Event e) => System.Windows.Application.Current?.Dispatcher.BeginInvoke(() => handler(e));

    public void ResetMovement() => lastX = int.MinValue;

    public void Dispose()
    {
        if (keyHook != IntPtr.Zero) { UnhookWindowsHookEx(keyHook); keyHook = IntPtr.Zero; }
        if (mouseHook != IntPtr.Zero) { UnhookWindowsHookEx(mouseHook); mouseHook = IntPtr.Zero; }
    }
}
