using System;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Security.Principal;

[assembly: AssemblyTitle("Reacx")]
[assembly: AssemblyDescription("Reacx Windows PC Optimizer, Gaming Tweaker & App Installer")]
[assembly: AssemblyProduct("Reacx")]
[assembly: AssemblyVersion("2.0.0.0")]
[assembly: AssemblyFileVersion("2.0.0.0")]

namespace ReacxApp
{
    internal static class Program
    {
        private static bool IsAdmin()
        {
            try
            {
                WindowsIdentity id = WindowsIdentity.GetCurrent();
                WindowsPrincipal principal = new WindowsPrincipal(id);
                return principal.IsInRole(WindowsBuiltInRole.Administrator);
            }
            catch
            {
                return false;
            }
        }

        private static bool HasArg(string[] args, string flag)
        {
            for (int i = 0; i < args.Length; i++)
            {
                if (string.Equals(args[i], flag, StringComparison.OrdinalIgnoreCase))
                {
                    return true;
                }
            }
            return false;
        }

        private static string QuoteArg(string value)
        {
            if (string.IsNullOrEmpty(value)) return "\"\"";
            if (value.IndexOf(' ') >= 0 || value.IndexOf('\t') >= 0 || value.IndexOf('"') >= 0)
            {
                return "\"" + value.Replace("\"", "\\\"") + "\"";
            }
            return value;
        }

        [STAThread]
        private static int Main(string[] args)
        {
            bool skipElevation = HasArg(args, "-SkipElevation");
            bool noGui = HasArg(args, "-NoGui");

            if (!skipElevation && !IsAdmin())
            {
                try
                {
                    ProcessStartInfo elev = new ProcessStartInfo();
                    elev.FileName = Assembly.GetExecutingAssembly().Location;
                    string[] escaped = new string[args.Length];
                    for (int i = 0; i < args.Length; i++) escaped[i] = QuoteArg(args[i]);
                    elev.Arguments = string.Join(" ", escaped);
                    elev.UseShellExecute = true;
                    elev.Verb = "runas";
                    Process elevatedProc = Process.Start(elev);
                    if (elevatedProc != null)
                    {
                        elevatedProc.WaitForExit();
                        return elevatedProc.ExitCode;
                    }
                    return 0;
                }
                catch
                {
                    return 1223;
                }
            }

            string tempDir = Path.Combine(Path.GetTempPath(), "Reacx_" + Guid.NewGuid().ToString("N").Substring(0, 8));
            Directory.CreateDirectory(tempDir);
            string ps1Path = Path.Combine(tempDir, "reacx.ps1");

            try
            {
                Assembly asm = Assembly.GetExecutingAssembly();
                using (Stream resStream = asm.GetManifestResourceStream("Reacx.reacx.ps1"))
                {
                    if (resStream == null) return 2;
                    using (FileStream fs = new FileStream(ps1Path, FileMode.Create, FileAccess.Write))
                    {
                        byte[] buf = new byte[65536];
                        int bytesRead;
                        while ((bytesRead = resStream.Read(buf, 0, buf.Length)) > 0)
                        {
                            fs.Write(buf, 0, bytesRead);
                        }
                    }
                }

                string psExe = Path.Combine(
                    Environment.GetFolderPath(Environment.SpecialFolder.System),
                    @"WindowsPowerShell\v1.0\powershell.exe"
                );
                if (!File.Exists(psExe)) psExe = "powershell.exe";

                string argStr = "-NoProfile -ExecutionPolicy Bypass"
                    + (noGui ? "" : " -WindowStyle Hidden -STA")
                    + " -File " + QuoteArg(ps1Path);

                for (int i = 0; i < args.Length; i++)
                {
                    argStr += " " + QuoteArg(args[i]);
                }

                ProcessStartInfo psi = new ProcessStartInfo();
                psi.FileName = psExe;
                psi.Arguments = argStr;
                psi.UseShellExecute = false;
                psi.CreateNoWindow = !noGui;

                Process child = Process.Start(psi);
                if (child == null) return 1;
                child.WaitForExit();
                return child.ExitCode;
            }
            finally
            {
                try
                {
                    if (Directory.Exists(tempDir)) Directory.Delete(tempDir, true);
                }
                catch { }
            }
        }
    }
}
