using System;
using System.IO;
using System.IO.Pipes;
using System.Linq;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using Exposure.Core;

namespace Exposure;

static class Program
{
    static readonly string Instance = $"Exposure-{Environment.UserName}-{System.Diagnostics.Process.GetCurrentProcess().SessionId}";

    [STAThread]
    static int Main(string[] args)
    {
        using var mutex = new Mutex(true, "Local\\" + Instance, out bool first);
        if (!first)
        {
            // Already running: hand the arguments over and leave.
            Forward(args.Length == 0 ? ["--show"] : args);
            return 0;
        }
        var app = new App(args);
        return app.Run();
    }

    static void Forward(string[] args)
    {
        try
        {
            using var pipe = new NamedPipeClientStream(".", Instance, PipeDirection.Out);
            pipe.Connect(2000);
            var bytes = Encoding.UTF8.GetBytes(string.Join("\n", args));
            pipe.Write(bytes);
        }
        catch { }
    }

    /// Listens for arguments from later launches (URLs, files, "--show").
    public static void Listen(Action<string[]> received)
    {
        var t = new Thread(() =>
        {
            while (true)
            {
                try
                {
                    using var pipe = new NamedPipeServerStream(Instance, PipeDirection.In, 1, PipeTransmissionMode.Byte, PipeOptions.CurrentUserOnly);
                    pipe.WaitForConnection();
                    using var r = new StreamReader(pipe, Encoding.UTF8);
                    var lines = r.ReadToEnd().Split('\n', StringSplitOptions.RemoveEmptyEntries);
                    Application.Current?.Dispatcher.BeginInvoke(() => received(lines));
                }
                catch { Thread.Sleep(500); }
            }
        }) { IsBackground = true, Name = "Exposure arguments" };
        t.Start();
    }
}

sealed class App : Application
{
    public static new App Current => (App)Application.Current;
    public bool IsQuitting { get; private set; }
    readonly string[] startArgs;
    TrayIcon? tray;

    static BitmapFrame? icon;
    public static ImageSource WindowIcon => icon ??= BitmapFrame.Create(new Uri("pack://application:,,,/ressourcen/exposure.ico"));

    public App(string[] args)
    {
        startArgs = args;
        ShutdownMode = ShutdownMode.OnExplicitShutdown;
        ThemeMode = ThemeMode.System;
        DispatcherUnhandledException += (_, e) =>
        {
            // A tray app should survive a failed action rather than vanish.
            Toast.Show("Something went wrong", e.Exception.Message);
            e.Handled = true;
        };
    }

    protected override void OnStartup(StartupEventArgs e)
    {
        base.OnStartup(e);
        Registration.Update();
        UpdateTrayIcon();
        ReRegisterHotkeys();
        Hotkeys.Changed += ReRegisterHotkeys;
        Prefs.Changed += key => { if (key == Prefs.Key.HideTrayIcon) UpdateTrayIcon(); };
        Program.Listen(Handle);
        // Warm up: the editor window exists before the first hotkey press.
        Dispatcher.BeginInvoke(() => { _ = EditorWindow.Shared; }, DispatcherPriority.ApplicationIdle);
        if (startArgs.Length > 0 && !startArgs.All(a => a == "--background")) Handle(startArgs);
        else if (!Prefs.Has("welcomed"))
        {
            Prefs.Set("welcomed", true);
            var area = Hotkeys.Get(HotkeyAction.Area)?.Display;
            Toast.Show("Exposure is running", area != null ? $"Press {area} to capture an area. The camera icon in the notification area has everything else." : "Use the camera icon in the notification area.");
        }
        if (HotkeyCenter.Shared.Failed.Count > 0)
            Toast.Show("Some shortcuts are taken", string.Join(", ", HotkeyCenter.Shared.Failed.Select(Hotkeys.Title)) + " are used by another app. Choose others in Settings.",
                       ("Settings", () => SettingsWindow.ShowTab("Shortcuts")));
    }

    public void ReRegisterHotkeys() => HotkeyCenter.Shared.RegisterAll(a => CaptureCoordinator.Shared.Perform(a));

    void UpdateTrayIcon()
    {
        if (Prefs.HideTrayIcon) { tray?.Dispose(); tray = null; }
        else tray ??= new TrayIcon();
    }

    void Handle(string[] args)
    {
        foreach (var a in args)
        {
            if (a == "--background") continue;
            if (a == "--show") { SettingsWindow.ShowTab(null); continue; }
            if (a.StartsWith(URLCommand.Scheme + ":", StringComparison.OrdinalIgnoreCase))
            {
                if (URLCommand.Parse(a) is { } cmd) CaptureCoordinator.Shared.Handle(cmd);
                continue;
            }
            if (!File.Exists(a)) continue;
            if (Path.GetExtension(a).Equals(".sxcu", StringComparison.OrdinalIgnoreCase))
            {
                try
                {
                    var u = UploadService.Shared.ImportSXCU(a);
                    Toast.Show("Uploader added", u.DisplayName, ("Settings", () => SettingsWindow.ShowTab("Destinations")));
                }
                catch (Exception ex) { Toast.Show("Could not import uploader", ex.Message); }
            }
            else CaptureCoordinator.Shared.OpenFile(a);
        }
    }

    public void Quit()
    {
        IsQuitting = true;
        HotkeyCenter.Shared.UnregisterAll();
        tray?.Dispose();
        if (EditorWindow.Shared.Session is { } s) HistoryStore.Shared.Store(s);
        Shutdown();
    }
}
