using System;
using System.Collections.Generic;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using static Exposure.Native;

namespace Exposure;

/// A global shortcut: virtual key plus MOD_* mask.
sealed record Shortcut(int Key, uint Modifiers)
{
    public static Shortcut? From(Key key, ModifierKeys mods)
    {
        uint m = 0;
        if (mods.HasFlag(ModifierKeys.Control)) m |= MOD_CONTROL;
        if (mods.HasFlag(ModifierKeys.Alt)) m |= MOD_ALT;
        if (mods.HasFlag(ModifierKeys.Shift)) m |= MOD_SHIFT;
        if (mods.HasFlag(ModifierKeys.Windows)) m |= MOD_WIN;
        // Function keys and Print Screen may stand alone; everything else needs a modifier.
        bool standalone = key is >= System.Windows.Input.Key.F1 and <= System.Windows.Input.Key.F24 or System.Windows.Input.Key.PrintScreen;
        if (m == 0 && !standalone) return null;
        if (key is System.Windows.Input.Key.LeftCtrl or System.Windows.Input.Key.RightCtrl or System.Windows.Input.Key.LeftAlt
            or System.Windows.Input.Key.RightAlt or System.Windows.Input.Key.LeftShift or System.Windows.Input.Key.RightShift
            or System.Windows.Input.Key.LWin or System.Windows.Input.Key.RWin) return null;
        return new Shortcut(KeyInterop.VirtualKeyFromKey(key), m);
    }

    public static string ModifierText(uint m) =>
        ((m & MOD_WIN) != 0 ? "Win+" : "") + ((m & MOD_CONTROL) != 0 ? "Ctrl+" : "") + ((m & MOD_ALT) != 0 ? "Alt+" : "") + ((m & MOD_SHIFT) != 0 ? "Shift+" : "");

    public string Display
    {
        get
        {
            var s = ((Modifiers & MOD_WIN) != 0 ? "Win+" : "") + ((Modifiers & MOD_CONTROL) != 0 ? "Ctrl+" : "") +
                    ((Modifiers & MOD_ALT) != 0 ? "Alt+" : "") + ((Modifiers & MOD_SHIFT) != 0 ? "Shift+" : "");
            var k = KeyInterop.KeyFromVirtualKey(Key);
            string name = k switch
            {
                >= System.Windows.Input.Key.D0 and <= System.Windows.Input.Key.D9 => ((int)(k - System.Windows.Input.Key.D0)).ToString(),
                >= System.Windows.Input.Key.NumPad0 and <= System.Windows.Input.Key.NumPad9 => "Num " + (int)(k - System.Windows.Input.Key.NumPad0),
                System.Windows.Input.Key.PrintScreen => "Print Screen",
                System.Windows.Input.Key.Return => "Enter",
                System.Windows.Input.Key.Back => "Backspace",
                System.Windows.Input.Key.Next => "Page Down",
                System.Windows.Input.Key.Prior => "Page Up",
                System.Windows.Input.Key.OemMinus => "-",
                System.Windows.Input.Key.OemPlus => "+",
                System.Windows.Input.Key.OemComma => ",",
                System.Windows.Input.Key.OemPeriod => ".",
                _ => k.ToString(),
            };
            return s + name;
        }
    }
}

enum HotkeyAction { Fullscreen, Area, Window, Scrolling, ScrollingReverse, RepeatArea, Delayed, Append, Ocr, LoadClipboard, LoadFile, CopyLast }

static class Hotkeys
{
    public static readonly HotkeyAction[] All = Enum.GetValues<HotkeyAction>();

    public static string Title(HotkeyAction a) => a switch
    {
        HotkeyAction.Fullscreen => "Fullscreen capture",
        HotkeyAction.Area => "Area capture",
        HotkeyAction.Window => "Window capture",
        HotkeyAction.Scrolling => "Scrolling capture",
        HotkeyAction.ScrollingReverse => "Scrolling capture (upwards)",
        HotkeyAction.RepeatArea => "Repeat area",
        HotkeyAction.Delayed => "Delayed capture",
        HotkeyAction.Append => "Add capture to open image",
        HotkeyAction.Ocr => "Capture text (OCR)",
        HotkeyAction.LoadClipboard => "Open image from clipboard",
        HotkeyAction.LoadFile => "Open image file",
        _ => "Copy last capture",
    };

    // Ctrl+Alt is AltGr on many European layouts, so the defaults avoid it.
    public static Shortcut? Default(HotkeyAction a)
    {
        const uint cs = MOD_CONTROL | MOD_SHIFT;
        return a switch
        {
            HotkeyAction.Fullscreen => new Shortcut(0x31, cs),
            HotkeyAction.Area => new Shortcut(0x32, cs),
            HotkeyAction.Window => new Shortcut(0x37, cs),
            HotkeyAction.Scrolling => new Shortcut(0x38, cs),
            HotkeyAction.RepeatArea => new Shortcut(0x39, cs),
            HotkeyAction.Ocr => new Shortcut(0x4F, cs | MOD_ALT),
            _ => null,
        };
    }

    static string Key(HotkeyAction a) => "hotkey." + a;

    public static event Action? Changed;

    public static Shortcut? Get(HotkeyAction a)
    {
        if (!Prefs.Has(Key(a))) return Default(a);
        return Prefs.Get<Shortcut?>(Key(a), null);   // explicitly cleared is stored as null
    }

    public static void Set(HotkeyAction a, Shortcut? s)
    {
        Prefs.Set(Key(a), s);
        Changed?.Invoke();
    }
}

/// Hidden message window: receives WM_HOTKEY and the tray icon callbacks.
sealed class MessageWindow
{
    public static readonly MessageWindow Shared = new();
    public readonly HwndSource Source;
    public IntPtr Handle => Source.Handle;
    public event Func<int, IntPtr, IntPtr, bool>? Message;

    MessageWindow()
    {
        // A plain hidden top-level window rather than HWND_MESSAGE: the taskbar's "TaskbarCreated" broadcast only reaches those.
        Source = new HwndSource(new HwndSourceParameters("ExposureMessages") { Width = 0, Height = 0, WindowStyle = 0 });
        Source.AddHook((IntPtr hwnd, int msg, IntPtr w, IntPtr l, ref bool handled) =>
        {
            if (Message?.Invoke(msg, w, l) == true) handled = true;
            return IntPtr.Zero;
        });
    }
}

/// RegisterHotKey: system-wide shortcuts, no hooks needed.
sealed class HotkeyCenter
{
    public static readonly HotkeyCenter Shared = new();
    readonly Dictionary<int, HotkeyAction> registered = [];
    public bool IsSuspended;
    Action<HotkeyAction>? perform;
    public readonly List<HotkeyAction> Failed = [];

    HotkeyCenter()
    {
        MessageWindow.Shared.Message += (msg, w, _) =>
        {
            if (msg != WM_HOTKEY) return false;
            if (!IsSuspended && registered.TryGetValue((int)w, out var a)) perform?.Invoke(a);
            return true;
        };
    }

    public void RegisterAll(Action<HotkeyAction> perform)
    {
        this.perform = perform;
        UnregisterAll();
        Failed.Clear();
        int id = 1;
        foreach (var a in Hotkeys.All)
        {
            if (Hotkeys.Get(a) is not { } s) { id++; continue; }
            if (RegisterHotKey(MessageWindow.Shared.Handle, id, s.Modifiers | MOD_NOREPEAT, (uint)s.Key)) registered[id] = a;
            else Failed.Add(a);
            id++;
        }
    }

    public void UnregisterAll()
    {
        foreach (var id in registered.Keys) UnregisterHotKey(MessageWindow.Shared.Handle, id);
        registered.Clear();
    }
}

/// Button in Settings that records a shortcut: click, press the keys; Esc cancels, Backspace clears.
sealed class ShortcutRecorder : Button
{
    readonly HotkeyAction action;
    bool recording;

    public ShortcutRecorder(HotkeyAction action)
    {
        this.action = action;
        MinWidth = 150;
        HorizontalContentAlignment = HorizontalAlignment.Center;
        Refresh();
        Click += (_, _) => { recording = true; HotkeyCenter.Shared.UnregisterAll(); HotkeyCenter.Shared.IsSuspended = true; Refresh(); Focus(); };
        LostKeyboardFocus += (_, _) => Stop();
    }

    void Stop()
    {
        if (!recording) return;
        recording = false;
        HotkeyCenter.Shared.IsSuspended = false;
        App.Current.ReRegisterHotkeys();
        Refresh();
    }

    public void Refresh()
    {
        if (recording) Content = "Type shortcut…";
        else Content = Hotkeys.Get(action)?.Display ?? "None";
        if (!recording && HotkeyCenter.Shared.Failed.Contains(action)) ToolTip = "Another app already uses this shortcut.";
        else ToolTip = null;
    }

    protected override void OnPreviewKeyDown(KeyEventArgs e)
    {
        if (!recording) { base.OnPreviewKeyDown(e); return; }
        e.Handled = true;
        var key = e.Key == System.Windows.Input.Key.System ? e.SystemKey : e.Key;
        if (key == System.Windows.Input.Key.Escape && Keyboard.Modifiers == ModifierKeys.None) { Stop(); return; }
        if (key == System.Windows.Input.Key.Back && Keyboard.Modifiers == ModifierKeys.None) { Hotkeys.Set(action, null); Stop(); return; }
        var mods = Keyboard.Modifiers;
        if (Keyboard.IsKeyDown(System.Windows.Input.Key.LWin) || Keyboard.IsKeyDown(System.Windows.Input.Key.RWin)) mods |= ModifierKeys.Windows;
        if (Shortcut.From(key, mods) is { } s)
        {
            Hotkeys.Set(action, s);
            Stop();
        }
        else
        {
            var held = Shortcut.ModifierText(Shortcut.From(System.Windows.Input.Key.F1, mods)?.Modifiers ?? 0);
            Content = held.Length > 0 ? held + "…" : "Type shortcut…";
        }
    }
}
