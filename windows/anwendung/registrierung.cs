using System;
using System.Diagnostics;
using Microsoft.Win32;

namespace Exposure;

/// Per-user shell registrations: the exposure:// scheme, .sxcu files, "Open with" for images and the login item.
/// Written at every start so they follow the app when it moves.
static class Registration
{
    static string Exe => Environment.ProcessPath ?? Process.GetCurrentProcess().MainModule!.FileName;
    static string Command => $"\"{Exe}\" \"%1\"";
    const string RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run";
    static readonly string[] imageTypes = [".png", ".jpg", ".jpeg", ".gif", ".bmp", ".webp", ".tif", ".tiff", ".heic"];

    public static void Update()
    {
        try
        {
            using (var k = Registry.CurrentUser.CreateSubKey(@"Software\Classes\exposure"))
            {
                k.SetValue("", "URL:Exposure");
                k.SetValue("URL Protocol", "");
                k.CreateSubKey("DefaultIcon").SetValue("", $"\"{Exe}\",0");
                k.CreateSubKey(@"shell\open\command").SetValue("", Command);
            }
            using (var k = Registry.CurrentUser.CreateSubKey(@"Software\Classes\.sxcu")) k.SetValue("", "Exposure.sxcu");
            using (var k = Registry.CurrentUser.CreateSubKey(@"Software\Classes\Exposure.sxcu"))
            {
                k.SetValue("", "Custom uploader");
                k.CreateSubKey("DefaultIcon").SetValue("", $"\"{Exe}\",0");
                k.CreateSubKey(@"shell\open\command").SetValue("", Command);
            }
            using (var k = Registry.CurrentUser.CreateSubKey(@"Software\Classes\Applications\Exposure.exe"))
            {
                k.SetValue("FriendlyAppName", "Exposure");
                k.CreateSubKey(@"shell\open\command").SetValue("", Command);
                using var types = k.CreateSubKey("SupportedTypes");
                foreach (var t in imageTypes) types.SetValue(t, "");
            }
            foreach (var t in imageTypes)
                using (var k = Registry.CurrentUser.CreateSubKey($@"Software\Classes\{t}\OpenWithList\Exposure.exe")) { }
            Native.SHChangeNotify(0x08000000, 0, IntPtr.Zero, IntPtr.Zero);   // SHCNE_ASSOCCHANGED
            if (OpensAtLogin) OpensAtLogin = true;   // refresh the path
        }
        catch { }
    }

    public static bool OpensAtLogin
    {
        get
        {
            using var k = Registry.CurrentUser.OpenSubKey(RunKey);
            return k?.GetValue("Exposure") != null;
        }
        set
        {
            using var k = Registry.CurrentUser.CreateSubKey(RunKey);
            if (value) k.SetValue("Exposure", $"\"{Exe}\" --background");
            else k.DeleteValue("Exposure", false);
        }
    }
}
