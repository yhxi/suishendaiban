using System;
using System.Runtime.InteropServices;

// Use ordinary top-level window stacking; do not reparent into Explorer.
public static class CardStacking
{
    private static readonly IntPtr Bottom = new IntPtr(1);
    private const uint NoSize = 0x0001;
    private const uint NoMove = 0x0002;
    private const uint NoZOrder = 0x0004;
    private const uint NoActivate = 0x0010;
    private const uint NoOwnerZOrder = 0x0200;
    private const uint NoSendChanging = 0x0400;

    [StructLayout(LayoutKind.Sequential)]
    private struct WindowPos
    {
        public IntPtr Hwnd;
        public IntPtr InsertAfter;
        public int X, Y, Cx, Cy;
        public uint Flags;
    }

    [DllImport("user32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool SetWindowPos(IntPtr hwnd, IntPtr after, int x, int y, int cx, int cy, uint flags);

    public static bool Lower(IntPtr hwnd)
    {
        return hwnd != IntPtr.Zero && SetWindowPos(hwnd, Bottom, 0, 0, 0, 0,
            NoMove | NoSize | NoActivate | NoOwnerZOrder | NoSendChanging);
    }

    public static void KeepBelowOrdinaryWindows(IntPtr pos)
    {
        if (pos == IntPtr.Zero) return;
        var pending = (WindowPos)Marshal.PtrToStructure(pos, typeof(WindowPos));
        if ((pending.Flags & NoZOrder) != 0 || pending.InsertAfter == Bottom) return;
        pending.InsertAfter = Bottom;
        Marshal.StructureToPtr(pending, pos, false);
    }
}
