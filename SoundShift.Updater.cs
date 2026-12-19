using System;
using System.Diagnostics;
using System.IO;
using System.Text;
using System.Windows.Forms;

internal static class SoundShiftUpdater
{
    private static bool HasUpdateWorkspace(string path)
    {
        string root = Path.GetFullPath(Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
            "SoundShift", "Updates")) + Path.DirectorySeparatorChar;
        string full = Path.GetFullPath(path);
        DirectoryInfo directory = new DirectoryInfo(full);
        return full.StartsWith(root, StringComparison.OrdinalIgnoreCase)
            && directory.Name.StartsWith("update-", StringComparison.OrdinalIgnoreCase)
            && directory.Exists && (directory.Attributes & FileAttributes.ReparsePoint) == 0;
    }

    internal static int Apply(string stagedPath, string targetPath, string parentText, string workspace)
    {
        string backup = null;
        try
        {
            int parentId;
            if (!Int32.TryParse(parentText, out parentId) || parentId <= 0)
                throw new InvalidOperationException("The running SoundShift process could not be identified.");
            if (!HasUpdateWorkspace(workspace))
                throw new InvalidOperationException("The temporary update folder failed validation.");
            string staged = Path.GetFullPath(stagedPath);
            string target = Path.GetFullPath(targetPath);
            if (!String.Equals(Path.GetFileName(staged), "SoundShift.exe", StringComparison.OrdinalIgnoreCase)
                || !String.Equals(Path.GetFileName(target), "SoundShift.exe", StringComparison.OrdinalIgnoreCase)
                || !File.Exists(staged) || !File.Exists(target))
                throw new InvalidOperationException("The downloaded update or installed application is missing.");
            using (Process parent = Process.GetProcessById(parentId))
                if (!parent.WaitForExit(60000))
                    throw new TimeoutException("SoundShift did not close in time. Close it and try again.");

            string replacement = target + ".new-" + Guid.NewGuid().ToString("N");
            backup = target + ".backup-" + Guid.NewGuid().ToString("N");
            File.Copy(staged, replacement, false);
            try { File.Replace(replacement, target, backup, true); }
            catch
            {
                if (!File.Exists(target)) throw;
                File.Move(target, backup);
                try { File.Move(replacement, target); }
                catch
                {
                    if (File.Exists(backup) && !File.Exists(target)) File.Move(backup, target);
                    throw;
                }
            }

            string helperPid = Process.GetCurrentProcess().Id.ToString();
            string arguments = "--cleanup-update " + Quote(workspace) + " " + helperPid + " " + Quote(backup);
            try
            {
                ProcessStartInfo start = new ProcessStartInfo(target, arguments);
                start.WorkingDirectory = Path.GetDirectoryName(target);
                Process.Start(start);
            }
            catch
            {
                if (File.Exists(backup))
                {
                    try
                    {
                        string failed = target + ".failed-" + Guid.NewGuid().ToString("N");
                        File.Replace(backup, target, failed, true);
                        try { File.Delete(failed); } catch { }
                    }
                    catch { File.Copy(backup, target, true); }
                }
                throw;
            }
            return 0;
        }
        catch (Exception error)
        {
            MessageBox.Show("SoundShift could not finish the update. Your previous version was kept if replacement had not started.\r\n\r\n" + error.Message,
                "SoundShift update", MessageBoxButtons.OK, MessageBoxIcon.Warning);
            return 1;
        }
    }

    internal static void Cleanup(string workspace, string helperPidText, string backup)
    {
        int helperId;
        if (!Int32.TryParse(helperPidText, out helperId) || helperId <= 0 || !HasUpdateWorkspace(workspace))
            return;
        try
        {
            using (Process helper = Process.GetProcessById(helperId))
                if (!helper.WaitForExit(30000)) return;
        }
        catch (ArgumentException) { }
        catch (InvalidOperationException) { }

        try
        {
            string targetDirectory = Path.GetFullPath(AppDomain.CurrentDomain.BaseDirectory);
            string fullBackup = Path.GetFullPath(backup);
            string prefix = Path.Combine(targetDirectory, "SoundShift.exe.backup-");
            if (fullBackup.StartsWith(prefix, StringComparison.OrdinalIgnoreCase) && File.Exists(fullBackup))
                File.Delete(fullBackup);
        }
        catch { }
        try { Directory.Delete(workspace, true); } catch { }
    }

    private static string Quote(string value)
    {
        if (value.IndexOf('"') >= 0) throw new ArgumentException("Unexpected quote in update path.");
        return "\"" + value + "\"";
    }
}
