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
