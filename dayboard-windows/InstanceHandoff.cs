using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Security.Principal;
using System.Text;
using System.Threading;

public static class InstanceHandoff
{
    private const uint WmClose = 0x0010;
    public const int RestoreMessage = 0x8001;
    public const int UpgradeCloseMarker = 0x5354;
    private const int RestoreWindow = 9;
    private static readonly Version CurrentVersion = Assembly.GetExecutingAssembly().GetName().Version;
    private static readonly HashSet<string> LegacyBuilds = new HashSet<string>(StringComparer.Ordinal)
    {
        "1C505A7826A39D6298B52115EDD85A2E2D7962A60CB036DC7D6DC9B750B6B680",
        "64745E44E3551C8098F135F49EEB104A09F3525CA3DC3B6D4A48749F8AE07C57",
        "0518E7B3102B204C330BBE0FD9147448593BDEF53C242D66DA2AB9081FD86C3A",
        "359C7AE5F0463C3ACC2BB755A9277B71562B2069568541F3069D04751D8AE1F6"
    };

    internal static Mutex OpenGate(string suffix)
    {
        using (var identity = WindowsIdentity.GetCurrent())
        {
            return new Mutex(false, @"Local\SuishenTodo-" + identity.User.Value + suffix);
        }
    }

    public static bool IsOlderRelease(string file)
    {
        var version = ReadReleaseVersion(file);
        return version != null && version < CurrentVersion;
    }

    internal static bool Enter(Mutex gate, string caption = "随身待办")
    {
        IntPtr firstClose = IntPtr.Zero;
        bool sentCloseToMinimizedWindow = false;
        var timer = Stopwatch.StartNew();
        using (var current = Process.GetCurrentProcess())
        using (var identity = WindowsIdentity.GetCurrent())
        {
            while (timer.Elapsed < TimeSpan.FromSeconds(6))
            {
                if (TryWait(gate)) { return true; }
                Version runningVersion;
                var window = FindMainWindow(current, identity.User, caption, out runningVersion);
                if (window != IntPtr.Zero)
                {
                    if (runningVersion >= CurrentVersion)
                    {
                        if (!IsWindowVisible(window))
                        {
                            PostMessage(window, RestoreMessage, IntPtr.Zero, IntPtr.Zero);
                        }
                        else
                        {
                            if (IsIconic(window)) { ShowWindowAsync(window, RestoreWindow); }
                            SetForegroundWindow(window);
                        }
                        return false;
                    }
                    // Some older builds minimize on the first close. The second close then exits.
                    bool minimized = IsIconic(window);
                    if (IsWindowEnabled(window) &&
                        (window != firstClose || (minimized && !sentCloseToMinimizedWindow)))
                    {
                        if (PostMessage(window, WmClose, new IntPtr(UpgradeCloseMarker), IntPtr.Zero))
                        {
                            firstClose = window;
                            sentCloseToMinimizedWindow = minimized;
                        }
                    }
                }
                Thread.Sleep(120);
            }
        }
        throw new InvalidOperationException("未能等待随身待办旧版退出。请先关闭旧版打开的对话框，或退出旧版后再启动新版。");
    }

    private static bool TryWait(Mutex gate)
    {
        try { return gate.WaitOne(0); }
        catch (AbandonedMutexException) { return true; }
    }

    private static Version ReadReleaseVersion(string file)
    {
        if (String.IsNullOrEmpty(file) || !File.Exists(file)) { return null; }
        var info = FileVersionInfo.GetVersionInfo(file);
        if (info.ProductName == "随身待办" && info.CompanyName == "SuishenTodo")
        {
            return new Version(info.FileMajorPart, info.FileMinorPart, info.FileBuildPart, info.FilePrivatePart);
        }
        using (var stream = File.OpenRead(file))
        using (var sha = SHA256.Create())
        {
            var digest = BitConverter.ToString(sha.ComputeHash(stream)).Replace("-", "");
            return LegacyBuilds.Contains(digest) ? new Version(1, 0, 0, 0) : null;
        }
    }

    private static IntPtr FindMainWindow(Process current, SecurityIdentifier owner, string caption, out Version version)
    {
        IntPtr result = IntPtr.Zero;
        Version verifiedVersion = null;
        EnumWindows(delegate(IntPtr window, IntPtr parameter)
        {
            var title = new StringBuilder(caption.Length + 2);
            GetWindowText(window, title, title.Capacity);
            if (title.ToString() != caption) { return true; }
            var windowClass = new StringBuilder(64);
            GetClassName(window, windowClass, windowClass.Capacity);
            if (!windowClass.ToString().StartsWith("HwndWrapper", StringComparison.Ordinal)) { return true; }
            uint processId;
            GetWindowThreadProcessId(window, out processId);
            if (processId == 0 || processId == current.Id) { return true; }
            try
            {
                using (var candidate = Process.GetProcessById((int)processId))
                {
                    if (candidate.SessionId != current.SessionId || !IsOwnedBy(candidate, owner)) { return true; }
                    verifiedVersion = ReadReleaseVersion(candidate.MainModule.FileName);
                }
            }
            catch (Win32Exception) { return true; }
            catch (InvalidOperationException) { return true; }
            catch (IOException) { return true; }
            catch (ArgumentException) { return true; }
            catch (UnauthorizedAccessException) { return true; }
            if (verifiedVersion == null) { return true; }
            result = window;
            return false;
        }, IntPtr.Zero);
        version = verifiedVersion;
        return result;
    }

    private static bool IsOwnedBy(Process process, SecurityIdentifier owner)
    {
        IntPtr token;
        const uint TokenQuery = 0x0008;
        if (!OpenProcessToken(process.Handle, TokenQuery, out token)) { return false; }
        try
        {
            using (var identity = new WindowsIdentity(token))
            {
                return owner.Equals(identity.User);
            }
        }
        finally { CloseHandle(token); }
    }

    private delegate bool EnumWindowCallback(IntPtr window, IntPtr parameter);
    [DllImport("user32.dll")] private static extern bool EnumWindows(EnumWindowCallback callback, IntPtr parameter);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern int GetWindowText(IntPtr window, StringBuilder text, int count);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern int GetClassName(IntPtr window, StringBuilder text, int count);
    [DllImport("user32.dll")] private static extern uint GetWindowThreadProcessId(IntPtr window, out uint processId);
    [DllImport("user32.dll")] private static extern bool IsWindowVisible(IntPtr window);
    [DllImport("user32.dll")] private static extern bool IsWindowEnabled(IntPtr window);
    [DllImport("user32.dll")] private static extern bool IsIconic(IntPtr window);
    [DllImport("user32.dll")] private static extern bool ShowWindowAsync(IntPtr window, int command);
    [DllImport("user32.dll")] private static extern bool SetForegroundWindow(IntPtr window);
    [DllImport("user32.dll")] private static extern bool PostMessage(IntPtr window, uint message, IntPtr wParam, IntPtr lParam);
    [DllImport("advapi32.dll", SetLastError = true)] private static extern bool OpenProcessToken(IntPtr process, uint access, out IntPtr token);
    [DllImport("kernel32.dll")] private static extern bool CloseHandle(IntPtr handle);
}
