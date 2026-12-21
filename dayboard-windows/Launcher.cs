using System;
using System.Collections.Generic;
using System.IO;
using System.Management.Automation;
using System.Management.Automation.Runspaces;
using System.Reflection;
using System.Threading;
using System.Windows;

internal static class Launcher
{
    [STAThread]
    private static int Main(string[] args)
    {
        string smokeDirectory = args.Length == 2 && args[0] == "--smoke" ? args[1] : null;
        try
        {
            AppContext.SetSwitch("Switch.System.IO.UseLegacyPathHandling", false);
            AppContext.SetSwitch("Switch.System.IO.BlockLongPaths", false);
            if (smokeDirectory != null) { return RunApplication(smokeDirectory); }
            using (var gate = InstanceHandoff.OpenGate(""))
            {
                if (!InstanceHandoff.Enter(gate)) { return 0; }
                try { return RunApplication(null); }
                finally { gate.ReleaseMutex(); }
            }
        }
        catch (Exception error)
        {
            if (smokeDirectory != null)
            {
                Directory.CreateDirectory(smokeDirectory);
                File.WriteAllText(Path.Combine(smokeDirectory, "result.txt"), error.ToString());
            }
            else
            {
                MessageBox.Show(error.Message, "随身待办");
            }
            return 1;
        }
    }

    private static int RunApplication(string smokeDirectory)
    {
        var assembly = Assembly.GetExecutingAssembly();
        var resources = new Dictionary<string, string>();
        foreach (var name in assembly.GetManifestResourceNames())
        {
            if (name != "Dayboard.ps1" && (name.EndsWith(".ps1", StringComparison.Ordinal) ||
                name.EndsWith(".xaml", StringComparison.Ordinal) || name.EndsWith(".json", StringComparison.Ordinal)))
            {
                resources.Add(name, ReadResource(assembly, name));
            }
        }

        using (var runspace = RunspaceFactory.CreateRunspace())
        {
            runspace.ApartmentState = ApartmentState.STA;
            runspace.ThreadOptions = PSThreadOptions.UseCurrentThread;
            runspace.Open();
            runspace.SessionStateProxy.SetVariable("DayboardResources", resources);
            using (var icon = assembly.GetManifestResourceStream("Dayboard.ico"))
            using (var buffer = new MemoryStream())
            {
                icon.CopyTo(buffer);
                runspace.SessionStateProxy.SetVariable("DayboardIcon", buffer.ToArray());
            }
            runspace.SessionStateProxy.SetVariable("DayboardExecutable", assembly.Location);
            runspace.SessionStateProxy.SetVariable("DayboardVersion", assembly.GetName().Version.ToString(3));
            runspace.SessionStateProxy.SetVariable("DayboardOwnsMutex", smokeDirectory == null);
            using (var engine = PowerShell.Create())
            {
                engine.Runspace = runspace;
                engine.AddScript(ReadResource(assembly, "Dayboard.ps1"));
                if (smokeDirectory != null)
                {
                    engine.AddParameter("SmokeDirectory", smokeDirectory);
                }
                var output = engine.Invoke();
                if (engine.Streams.Error.Count > 0)
                {
                    throw new InvalidOperationException(engine.Streams.Error[0].ToString());
                }
                if (smokeDirectory != null && (output.Count == 0 || output[output.Count - 1].ToString() != "Windows smoke test passed."))
                {
                    throw new InvalidOperationException("The smoke test did not reach its final assertion.");
                }
            }
        }
        if (smokeDirectory != null) { File.WriteAllText(Path.Combine(smokeDirectory, "result.txt"), "OK"); }
        return 0;
    }

    private static string ReadResource(Assembly assembly, string name)
    {
        using (var stream = assembly.GetManifestResourceStream(name))
        {
            if (stream == null) { throw new InvalidOperationException("Missing application resource " + name); }
            using (var reader = new StreamReader(stream)) { return reader.ReadToEnd(); }
        }
    }
}
