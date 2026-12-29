using System;
using System.Runtime.InteropServices;

public static class QuickEntryHotkey
{
    public const int Message = 0x0312;
    public const int Id = 0x5344;
    private const uint NoRepeat = 0x4000;

    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool RegisterHotKey(IntPtr window, int id, uint modifiers, uint key);

    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool UnregisterHotKey(IntPtr window, int id);

    [DllImport("user32.dll")]
    public static extern IntPtr GetForegroundWindow();

    [DllImport("user32.dll")]
    public static extern bool SetForegroundWindow(IntPtr window);

    public static bool Register(IntPtr window, int choice)
    {
        if (choice == 0) { return true; }
        uint modifiers = choice == 1 ? 0x0003u : choice == 2 ? 0x0006u : 0x0005u;
        return RegisterHotKey(window, Id, modifiers | NoRepeat, 0x4e);
    }

    public static void Unregister(IntPtr window)
    {
        UnregisterHotKey(window, Id);
    }
}


// Independent registration IDs: a failed replacement must not release the old binding.
public sealed class BossKeyHotkey : IDisposable
{
    private const int FirstId = 0x5345;
    private const int SecondId = 0x5346;
    private const uint NoRepeat = 0x4000;
    private readonly IntPtr window;
    private int activeId;
    private uint activeModifiers;
    private uint activeKey;
    public string CurrentShortcut { get; private set; }
    public int CurrentId { get { return activeId; } }

    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool RegisterHotKey(IntPtr window, int id, uint modifiers, uint key);
    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool UnregisterHotKey(IntPtr window, int id);

    public BossKeyHotkey(IntPtr window)
    {
        if (window == IntPtr.Zero) throw new ArgumentException("A real window handle is required.");
        this.window = window;
        CurrentShortcut = "";
    }

    public static string Normalize(string shortcut)
    {
        string text = System.Text.RegularExpressions.Regex.Replace(shortcut ?? "", @"\s+", "").ToUpperInvariant();
        if (text.Length == 0 || text == "关闭") return "";
        var match = System.Text.RegularExpressions.Regex.Match(text, @"^CTRL\+(ALT|SHIFT)\+([A-Z]|F([1-9]|10|11))$");
        if (!match.Success || match.Groups[2].Value == "N" ||
            (match.Groups[1].Value == "SHIFT" && !match.Groups[3].Success))
            throw new ArgumentException("Unsupported or conflicting boss-key shortcut.");
        return "Ctrl+" + (match.Groups[1].Value == "ALT" ? "Alt+" : "Shift+") + match.Groups[2].Value;
    }

    public bool TryChange(string shortcut)
    {
        string normalized;
        try { normalized = Normalize(shortcut); }
        catch (ArgumentException) { return false; }
        if (normalized == CurrentShortcut) return true;
        if (normalized.Length == 0)
        {
            if (activeId != 0 && !UnregisterHotKey(window, activeId)) return false;
            Reset();
            return true;
        }

        string[] parts = normalized.Split('+');
        uint mods = parts[1] == "Alt" ? 0x0003u : 0x0006u;
        uint key = parts[2].Length == 1 ? (uint)parts[2][0] : 0x6fu + UInt32.Parse(parts[2].Substring(1));
        int nextId = activeId == FirstId ? SecondId : FirstId;
        if (!RegisterHotKey(window, nextId, mods | NoRepeat, key)) return false;
        if (activeId != 0 && !UnregisterHotKey(window, activeId))
        {
            UnregisterHotKey(window, nextId);
            return false;
        }
        activeId = nextId;
        activeModifiers = mods;
        activeKey = key;
        CurrentShortcut = normalized;
        return true;
    }

    public bool Matches(int id, IntPtr lParam)
    {
        long data = lParam.ToInt64();
        return activeId != 0 && id == activeId &&
            ((data & 0xffffL) & ~NoRepeat) == activeModifiers &&
            ((data >> 16) & 0xffffL) == activeKey;
    }

    private void Reset()
    {
        activeId = 0;
        activeModifiers = 0;
        activeKey = 0;
        CurrentShortcut = "";
    }

    public void Dispose()
    {
        if (activeId != 0) UnregisterHotKey(window, activeId);
        Reset();
    }
}
