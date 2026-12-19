using System;
using System.Diagnostics;
using System.IO;
using System.Management.Automation;
using System.Management.Automation.Runspaces;
using System.Reflection;
using System.Windows.Forms;

internal static class SoundShiftLauncher
{
    [STAThread]
    private static int Main(string[] args)
    {
        if (args.Length == 5 && args[0] == "--apply-update")
            return SoundShiftUpdater.Apply(args[1], args[2], args[3], args[4]);
        if (args.Length == 4 && args[0] == "--cleanup-update")
            SoundShiftUpdater.Cleanup(args[1], args[2], args[3]);
        bool check = args.Length == 1 && args[0] == "--check";
        try
        {
            // Remove a previous build left behind while the old app was open.
            try
            {
                string buildDirectory = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, ".soundshift-build");
                string previous = Path.Combine(buildDirectory, "previous.exe");
                if (File.Exists(previous)) File.Delete(previous);
                if (Directory.Exists(buildDirectory) && Directory.GetFileSystemEntries(buildDirectory).Length == 0)
                    Directory.Delete(buildDirectory);
            }
            catch (IOException) { }
            catch (UnauthorizedAccessException) { }
            string releaseConfig;
            using (Stream stream = Assembly.GetExecutingAssembly().GetManifestResourceStream("SoundShift.Release.json"))
            {
                if (stream == null) throw new InvalidOperationException("Release configuration is missing.");
                using (StreamReader reader = new StreamReader(stream)) releaseConfig = reader.ReadToEnd();
            }
            string script;
            using (Stream stream = Assembly.GetExecutingAssembly().GetManifestResourceStream("SoundShift.ps1"))
            {
                if (stream == null) throw new InvalidOperationException("The embedded application script is missing.");
                using (StreamReader reader = new StreamReader(stream)) script = reader.ReadToEnd();
            }

            if (check)
            {
                const string showWindow = "[void]$window.ShowDialog()";
                if (!script.Contains(showWindow)) throw new InvalidOperationException("The window entry point was not found.");
                script = script.Replace(showWindow, "& $applyTheme $true; if ($window.FindName('devicesCard').Background.Color.ToString() -ne '#FF252638') { throw 'Dark card background did not update.' }; & $applyTheme $false; if ($window.FindName('devicesCard').Background.Color.ToString() -ne '#FFFFFFFF') { throw 'Light card background did not update.' }; & $refreshDevices; [System.Windows.Markup.XamlReader]::Parse($diagnosticXaml) | Out-Null; & $makeDiagnosticReport $false | Out-Null; $draft = & $makeIssueDraft 'sample'; if ($draft.NeedsClipboard -or -not $draft.Url.StartsWith('https://github.com/Dumstorff/SoundShift/issues/new?')) { throw 'Issue draft check failed.' }; 'UI initialized'");
            }

            using (Runspace runspace = RunspaceFactory.CreateRunspace())
            {
                runspace.ApartmentState = System.Threading.ApartmentState.STA;
                runspace.ThreadOptions = PSThreadOptions.UseCurrentThread;
                runspace.Open();
                runspace.SessionStateProxy.SetVariable("SoundShiftReleaseConfig", releaseConfig);
                runspace.SessionStateProxy.SetVariable("SoundShiftProcessId", Process.GetCurrentProcess().Id);
                Runspace.DefaultRunspace = runspace;
                try
                {
                    using (PowerShell shell = PowerShell.Create())
                    {
                        shell.Runspace = runspace;
                        shell.AddScript(script);
                        var result = shell.Invoke();
                        if (shell.HadErrors)
                            throw new InvalidOperationException(String.Join(Environment.NewLine, shell.Streams.Error));
                        if (check && (result.Count == 0 || result[result.Count - 1].ToString() != "UI initialized"))
                            throw new InvalidOperationException("The application did not finish initializing.");
                    }
                }
                finally { Runspace.DefaultRunspace = null; }
            }
            return 0;
        }
        catch (Exception error)
        {
            if (!check) MessageBox.Show(error.Message, "SoundShift", MessageBoxButtons.OK, MessageBoxIcon.Error);
            else File.WriteAllText(Path.Combine(Path.GetTempPath(), "SoundShift-check-error.txt"), error.ToString());
            return 1;
        }
    }
}
