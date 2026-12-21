using System.Runtime.InteropServices;
using Microsoft.Win32;

namespace Mozhi.Windows;

internal static class DocumentAssociation
{
    const string ProgId = "Mozhi.XMind";
    const string Classes = @"Software\Classes\";
    const string Capabilities = @"Software\Mozhi\Capabilities";
    const int AssociationChanged = 0x08000000;

    [DllImport("shell32.dll", ExactSpelling = true)]
    static extern void SHChangeNotify(int eventId, uint flags, IntPtr item1, IntPtr item2);

    // A portable installation may move. Refresh just our per-user handlers and leave
    // the choice of default .xmind application to the Windows Open With dialog.
    public static void Register()
    {
        var exe = Environment.ProcessPath;
        if (exe == null || !Path.GetFileName(exe).Equals("Mozhi.exe", StringComparison.OrdinalIgnoreCase)) return;
        var icon = Path.Combine(Path.GetDirectoryName(exe)!, "MozhiDocument.ico");
        if (!File.Exists(icon)) return;
        bool changed = false;
        void Set(string path, string name, string value)
        {
            using var key = Registry.CurrentUser.CreateSubKey(path);
            if (key.GetValue(name) as string == value) return;
            key.SetValue(name, value, RegistryValueKind.String);
            changed = true;
        }

        try
        {
            string application = Classes + @"Applications\Mozhi.exe";
            Set(Classes + ProgId, "", "墨枝思维导图");
            Set(application, "FriendlyAppName", "墨枝");
            foreach (var handler in new[] { Classes + ProgId, application })
            {
                Set(handler + @"\DefaultIcon", "", $"\"{icon}\",0");
                Set(handler + @"\shell\open\command", "", $"\"{exe}\" \"%1\"");
            }
            Set(application + @"\SupportedTypes", ".xmind", "");
            Set(Classes + @".xmind\OpenWithProgids", ProgId, "");
            Set(Capabilities, "ApplicationName", "墨枝");
            Set(Capabilities, "ApplicationDescription", "打开和编辑 XMind 思维导图");
            Set(Capabilities + @"\FileAssociations", ".xmind", ProgId);
            Set(@"Software\RegisteredApplications", "Mozhi", Capabilities);
            if (changed) SHChangeNotify(AssociationChanged, 0, IntPtr.Zero, IntPtr.Zero);
        }
        catch (Exception e) when (e is UnauthorizedAccessException or System.Security.SecurityException or IOException)
        {
            // Restricted accounts can still open and save maps from the editor.
        }
    }
}
