using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;

// Set a top-level owner, never a cross-process child parent. This preserves the
// WPF card's layered window, DPI context, screen geometry and ordinary input.
public static class CardStacking
{
    private static readonly IntPtr Bottom = new IntPtr(1);
    private const int OwnerIndex = -8;
    private const int StyleIndex = -16;
    private const int Child = 0x40000000;
    private const uint Owner = 4;
    private const uint NoSize = 0x0001;
    private const uint NoMove = 0x0002;
    private const uint NoZOrder = 0x0004;
    private const uint NoActivate = 0x0010;
    private const uint NoOwnerZOrder = 0x0200;
    private const uint NoSendChanging = 0x0400;

    private sealed class Attachment
    {
        public IntPtr Host;
        public IntPtr PreviousOwner;
        public bool Switching;
    }

    // All access is on the app dispatcher.
    private static readonly Dictionary<IntPtr, Attachment> Attached = new Dictionary<IntPtr, Attachment>();

    [StructLayout(LayoutKind.Sequential)]
    private struct WindowPos
    {
        public IntPtr Hwnd;
        public IntPtr InsertAfter;
        public int X, Y, Cx, Cy;
        public uint Flags;
    }

    [DllImport("user32.dll")] private static extern IntPtr GetShellWindow();
    [DllImport("user32.dll")] private static extern bool IsWindow(IntPtr hwnd);
    [DllImport("user32.dll")] private static extern bool IsWindowVisible(IntPtr hwnd);
    [DllImport("user32.dll")] private static extern IntPtr GetWindow(IntPtr hwnd, uint command);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern int GetClassName(IntPtr hwnd, StringBuilder name, int length);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern IntPtr FindWindowEx(IntPtr parent, IntPtr after, string type, string title);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern int GetWindowLong(IntPtr hwnd, int index);
    [DllImport("user32.dll", EntryPoint = "SetWindowLongPtrW", SetLastError = true)]
    private static extern IntPtr SetWindowLongPtr(IntPtr hwnd, int index, IntPtr value);
    [DllImport("user32.dll", EntryPoint = "SetWindowLongW", SetLastError = true)]
    private static extern int SetWindowLong32(IntPtr hwnd, int index, int value);
    [DllImport("kernel32.dll")] private static extern void SetLastError(uint error);
    [DllImport("user32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool SetWindowPos(IntPtr hwnd, IntPtr after, int x, int y, int cx, int cy, uint flags);

    private static IntPtr FindExplorerHost()
    {
        // GetShellWindow identifies the native shell desktop, *not* a folder window.
        var candidate = GetShellWindow();
        if (candidate == IntPtr.Zero || !IsWindowVisible(candidate)) return IntPtr.Zero;
        var name = new StringBuilder(64);
        GetClassName(candidate, name, name.Capacity);
        string className = name.ToString();
        if (className != "Progman" && className != "WorkerW") return IntPtr.Zero;
        // A custom shell or incomplete desktop enumeration should use the safe fallback.
        if (FindWindowEx(candidate, IntPtr.Zero, "SHELLDLL_DefView", null) == IntPtr.Zero) return IntPtr.Zero;
        return candidate;
    }

    private static bool ChangeOwner(IntPtr hwnd, IntPtr newOwner)
    {
        SetLastError(0);
        var previous = IntPtr.Size == 8
            ? SetWindowLongPtr(hwnd, OwnerIndex, newOwner)
            : new IntPtr(SetWindowLong32(hwnd, OwnerIndex, newOwner.ToInt32()));
        return (previous != IntPtr.Zero || Marshal.GetLastWin32Error() == 0)
            && GetWindow(hwnd, Owner) == newOwner;
    }

    public static bool IsHosted(IntPtr hwnd)
    {
        Attachment state;
        return Attached.TryGetValue(hwnd, out state) &&
            (state.Switching || (IsWindow(state.Host) && GetWindow(hwnd, Owner) == state.Host));
    }

    public static bool WasHosted(IntPtr hwnd) { return Attached.ContainsKey(hwnd); }
    public static void Forget(IntPtr hwnd) { Attached.Remove(hwnd); }

    public static bool TryHost(IntPtr hwnd)
    {
        if (IsHosted(hwnd)) return true;
        if (Attached.ContainsKey(hwnd) && !TryUnhost(hwnd)) return false;
        if (hwnd == IntPtr.Zero || !IsWindowVisible(hwnd)) return false;
        return TryAttachTo(hwnd, FindExplorerHost());
    }

    // Hidden tests also exercise this with an in-process HWND, and may explicitly
    // verify the actual Explorer owner without showing the disposable card.
    private static bool TryAttachTo(IntPtr hwnd, IntPtr host)
    {
        if (hwnd == IntPtr.Zero || host == IntPtr.Zero || hwnd == host || !IsWindow(hwnd) ||
            !IsWindow(host) || (GetWindowLong(hwnd, StyleIndex) & Child) != 0 || Attached.ContainsKey(hwnd)) return false;
        var state = new Attachment { Host = host, PreviousOwner = GetWindow(hwnd, Owner), Switching = true };
        // WPF may supply a hidden taskbar-suppression owner; restore it on opt-out.
        Attached.Add(hwnd, state);
        bool success = false;
        try
        {
            if (!ChangeOwner(hwnd, host)) return false;
            // Put the card immediately above the desktop owner, not at HWND_BOTTOM:
            // NOOWNERZORDER + HWND_BOTTOM can place it behind Progman on real Windows.
            if (!SetWindowPos(hwnd, DesktopInsertAfter(hwnd, host), 0, 0, 0, 0,
                NoMove | NoSize | NoActivate | NoOwnerZOrder | NoSendChanging)) return false;
            success = GetWindow(hwnd, Owner) == host;
            return success;
        }
        finally
        {
            state.Switching = false;
            if (!success) TryUnhost(hwnd);
        }
    }

    public static bool TryUnhost(IntPtr hwnd)
    {
        Attachment state;
        if (!Attached.TryGetValue(hwnd, out state)) return true;
        if (state.Switching) return false;
        if (!IsWindow(hwnd)) { Forget(hwnd); return true; }
        state.Switching = true;
        try
        {
            if (GetWindow(hwnd, Owner) == state.Host && !ChangeOwner(hwnd, state.PreviousOwner)) return false;
            Forget(hwnd);
            return true;
        }
        finally { state.Switching = false; }
    }

    public static bool Lower(IntPtr hwnd)
    {
        return hwnd != IntPtr.Zero && !IsHosted(hwnd) && SetWindowPos(hwnd, Bottom, 0, 0, 0, 0,
            NoMove | NoSize | NoActivate | NoOwnerZOrder | NoSendChanging);
    }

    private static IntPtr DesktopInsertAfter(IntPtr hwnd, IntPtr host)
    {
        var above = GetWindow(host, 3); // GW_HWNDPREV
        if (above == hwnd) above = GetWindow(hwnd, 3);
        // HWND_TOP in the non-topmost band, never pin on top of another app.
        return above != IntPtr.Zero && (GetWindowLong(above, -20) & 8) != 0 ? IntPtr.Zero : above;
    }

    public static void KeepBelowOrdinaryWindows(IntPtr hwnd, IntPtr pos)
    {
        if (pos == IntPtr.Zero) return;
        var pending = (WindowPos)Marshal.PtrToStructure(pos, typeof(WindowPos));
        if ((pending.Flags & NoZOrder) != 0) return;
        Attachment state;
        if (Attached.TryGetValue(hwnd, out state) && state.Switching) return;
        var placement = state != null && IsHosted(hwnd) ? DesktopInsertAfter(hwnd, state.Host) : Bottom;
        if (pending.InsertAfter == placement && (pending.Flags & NoOwnerZOrder) != 0) return;
        pending.InsertAfter = placement;
        pending.Flags |= NoOwnerZOrder;
        Marshal.StructureToPtr(pending, pos, false);
    }
}
