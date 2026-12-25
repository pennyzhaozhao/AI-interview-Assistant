using System.IO;
using System.Runtime.InteropServices;
using Windows.Management.Deployment;

namespace InterviewAssistant.Services;

internal static class DesktopRuntime
{
    // Some Windows installations only have the MSIX desktop VC runtime.
    // Unpackaged WPF apps do not automatically see its native dependencies.
    public static void EnsureAvailable()
    {
        if (File.Exists(Path.Combine(Environment.SystemDirectory, "msvcp140_1.dll"))) return;
        try
        {
            var runtime = new PackageManager()
                .FindPackagesForUser("", "Microsoft.VCLibs.140.00.UWPDesktop_8wekyb3d8bbwe")
                .FirstOrDefault(p => p.Id.Architecture.ToString().Equals(
                    RuntimeInformation.ProcessArchitecture.ToString(), StringComparison.OrdinalIgnoreCase));
            if (runtime is null) return;
            var folder = runtime.InstalledLocation.Path;
            // Keep these prerequisites loaded for the process lifetime. Never change PATH.
            foreach (var name in new[] { "vcruntime140.dll", "vcruntime140_1.dll", "msvcp140.dll", "msvcp140_1.dll" })
            {
                var path = Path.Combine(folder, name);
                if (File.Exists(path)) NativeLibrary.Load(path);
            }
        }
        catch (Exception ex)
        {
            App.WriteLog($"VC runtime unavailable: {ex.GetType().Name}");
        }
    }
}
