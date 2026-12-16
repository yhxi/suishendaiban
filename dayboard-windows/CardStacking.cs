using System;
using System.Collections.Generic;
using System.Text;
using System.Runtime.InteropServices;

// Desktop-only hosting, with ordinary top-level bottom stacking as fallback.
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

    private const int StyleIndex = -16;
    private const int Child = 0x40000000;
    private const int Popup = unchecked((int)0x80000000);
    private const int Visible = 0x10000000;
    private const uint FrameChanged = 0x0020;

    private sealed class Attachment
    {
        public IntPtr Host;
        public int Style;
        public bool Switching;
        public bool Dragging;
        public Point PointerOffset;
    }

    // All callers run on the app dispatcher and own the card HWND.
    private static readonly Dictionary<IntPtr, Attachment> Attached = new Dictionary<IntPtr, Attachment>();

    [StructLayout(LayoutKind.Sequential)]
    private struct Point { public int X, Y; }
    [StructLayout(LayoutKind.Sequential)]
    private struct Rect { public int Left, Top, Right, Bottom; }
    private delegate bool EnumProc(IntPtr hwnd, IntPtr data);

    [DllImport("user32.dll")] private static extern IntPtr GetShellWindow();
    [DllImport("user32.dll")] private static extern bool EnumWindows(EnumProc callback, IntPtr data);
    [DllImport("user32.dll")] private static extern bool IsWindow(IntPtr hwnd);
    [DllImport("user32.dll")] private static extern bool IsWindowVisible(IntPtr hwnd);
    [DllImport("user32.dll")] private static extern IntPtr GetParent(IntPtr hwnd);
    [DllImport("user32.dll")] private static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint process);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern int GetClassName(IntPtr hwnd, StringBuilder buffer, int cap);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern IntPtr FindWindowEx(IntPtr parent, IntPtr after, string type, string title);
    [DllImport("user32.dll")] private static extern bool GetWindowRect(IntPtr hwnd, out Rect rect);
    [DllImport("user32.dll")] private static extern bool GetClientRect(IntPtr hwnd, out Rect rect);
    [DllImport("user32.dll")] private static extern bool GetCursorPos(out Point point);
    [DllImport("user32.dll")] private static extern bool ScreenToClient(IntPtr hwnd, ref Point point);
    [DllImport("user32.dll")] private static extern IntPtr GetWindowDpiAwarenessContext(IntPtr hwnd);
    [DllImport("user32.dll")] private static extern bool AreDpiAwarenessContextsEqual(IntPtr first, IntPtr second);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern int GetWindowLong(IntPtr hwnd, int index);
    [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)] private static extern int SetWindowLong(IntPtr hwnd, int index, int value);
    [DllImport("user32.dll", SetLastError = true)] private static extern IntPtr SetParent(IntPtr hwnd, IntPtr parent);
    [DllImport("kernel32.dll")] private static extern void SetLastError(uint error);

    // Do not manufacture WorkerW windows or ask Explorer to change its desktop state.
    private static IntPtr FindExplorerHost()
    {
        var shell = GetShellWindow();
        uint shellProcess;
        if (shell == IntPtr.Zero || GetWindowThreadProcessId(shell, out shellProcess) == 0) return IntPtr.Zero;
        var found = IntPtr.Zero;
        EnumWindows((candidate, unused) =>
        {
            uint candidateProcess;
            if (GetWindowThreadProcessId(candidate, out candidateProcess) == 0 || candidateProcess != shellProcess ||
                !IsWindowVisible(candidate)) return true;
            var className = new StringBuilder(32);
            GetClassName(candidate, className, className.Capacity);
            string name = className.ToString();
            if (name != "Progman" && name != "WorkerW") return true;
            if (FindWindowEx(candidate, IntPtr.Zero, "SHELLDLL_DefView", null) == IntPtr.Zero) return true;
            found = candidate;
            return false;
        }, IntPtr.Zero);
        return found;
    }

    public static bool IsHosted(IntPtr hwnd)
    {
        Attachment state;
        return Attached.TryGetValue(hwnd, out state) &&
            (state.Switching || (IsWindow(state.Host) && GetParent(hwnd) == state.Host));
    }

    public static bool WasHosted(IntPtr hwnd) { return Attached.ContainsKey(hwnd); }

    public static void Forget(IntPtr hwnd)
    {
        Attached.Remove(hwnd);
    }

    public static bool TryHost(IntPtr hwnd)
    {
        Attachment previous;
        if (Attached.TryGetValue(hwnd, out previous))
        {
            if (IsHosted(hwnd)) return true;
            if (!TryUnhost(hwnd)) return false;
        }
        if (hwnd == IntPtr.Zero || !IsWindowVisible(hwnd)) return false;
        return TryAttachTo(hwnd, FindExplorerHost());
    }

    private static bool DpiMatches(IntPtr hwnd, IntPtr host)
    {
        try
        {
            var child = GetWindowDpiAwarenessContext(hwnd);
            var parent = GetWindowDpiAwarenessContext(host);
            return child != IntPtr.Zero && parent != IntPtr.Zero && AreDpiAwarenessContextsEqual(child, parent);
        }
        catch (EntryPointNotFoundException) { return false; }
    }

    private static bool WriteStyle(IntPtr hwnd, int style)
    {
        SetLastError(0);
        int previous = SetWindowLong(hwnd, StyleIndex, style);
        return previous != 0 || Marshal.GetLastWin32Error() == 0;
    }

    private static bool Reparent(IntPtr hwnd, IntPtr host)
    {
        SetLastError(0);
        var old = SetParent(hwnd, host);
        return old != IntPtr.Zero || Marshal.GetLastWin32Error() == 0;
    }

    // Shared by the Explorer path and the hidden native test's local host.
    private static bool TryAttachTo(IntPtr hwnd, IntPtr host)
    {
        Rect screen, bounds;
        if (host == IntPtr.Zero || !IsWindow(host) || hwnd == host || GetParent(hwnd) != IntPtr.Zero ||
            !DpiMatches(hwnd, host) || !GetWindowRect(hwnd, out screen) || !GetClientRect(host, out bounds)) return false;
        var start = new Point { X = screen.Left, Y = screen.Top };
        var end = new Point { X = screen.Right, Y = screen.Bottom };
        if (!ScreenToClient(host, ref start) || !ScreenToClient(host, ref end) ||
            start.X < bounds.Left || start.Y < bounds.Top || end.X > bounds.Right || end.Y > bounds.Bottom) return false;

        var state = new Attachment { Host = host, Style = GetWindowLong(hwnd, StyleIndex), Switching = true };
        if ((state.Style & Child) != 0) return false;
        Attached.Add(hwnd, state);
        bool attached = false;
        try
        {
            if (!WriteStyle(hwnd, (state.Style & ~Popup) | Child) || !Reparent(hwnd, host)) return false;
            attached = SetWindowPos(hwnd, IntPtr.Zero, start.X, start.Y, end.X - start.X, end.Y - start.Y,
                NoActivate | NoOwnerZOrder | FrameChanged | NoSendChanging);
            return attached;
        }
        finally
        {
            state.Switching = false;
            if (!attached) Restore(hwnd, state, screen);
        }
    }

    public static bool BeginHostedDrag(IntPtr hwnd)
    {
        Attachment state;
        Point pointer;
        Rect screen;
        if (!IsHosted(hwnd) || !Attached.TryGetValue(hwnd, out state) ||
            !GetCursorPos(out pointer) || !GetWindowRect(hwnd, out screen)) return false;
        state.PointerOffset = new Point { X = pointer.X - screen.Left, Y = pointer.Y - screen.Top };
        state.Dragging = true;
        return true;
    }

    public static void UpdateHostedDrag(IntPtr hwnd)
    {
        Attachment state;
        Point pointer;
        if (Attached.TryGetValue(hwnd, out state) && state.Dragging && GetCursorPos(out pointer))
            MoveHostedTo(hwnd, pointer.X - state.PointerOffset.X, pointer.Y - state.PointerOffset.Y);
    }

    public static void EndHostedDrag(IntPtr hwnd)
    {
        Attachment state;
        if (Attached.TryGetValue(hwnd, out state)) state.Dragging = false;
    }

    private static bool MoveHostedTo(IntPtr hwnd, int screenX, int screenY)
    {
        Attachment state;
        Rect current, bounds;
        if (!IsHosted(hwnd) || !Attached.TryGetValue(hwnd, out state) ||
            !GetWindowRect(hwnd, out current) || !GetClientRect(state.Host, out bounds)) return false;
        var start = new Point { X = screenX, Y = screenY };
        if (!ScreenToClient(state.Host, ref start)) return false;
        int maxX = Math.Max(bounds.Left, bounds.Right - (current.Right - current.Left));
        int maxY = Math.Max(bounds.Top, bounds.Bottom - (current.Bottom - current.Top));
        return SetWindowPos(hwnd, IntPtr.Zero, Math.Max(bounds.Left, Math.Min(maxX, start.X)),
            Math.Max(bounds.Top, Math.Min(maxY, start.Y)), 0, 0, NoSize | NoZOrder | NoActivate);
    }

    public static bool TryUnhost(IntPtr hwnd)
    {
        Attachment state;
        if (!Attached.TryGetValue(hwnd, out state)) return true;
        if (state.Switching) return false;
        Rect screen;
        if (!IsWindow(hwnd)) { Forget(hwnd); return true; }
        if (!GetWindowRect(hwnd, out screen)) return false;
        return Restore(hwnd, state, screen);
    }

    private static bool Restore(IntPtr hwnd, Attachment state, Rect screen)
    {
        state.Switching = true;
        try
        {
            if (GetParent(hwnd) != IntPtr.Zero && !Reparent(hwnd, IntPtr.Zero)) return false;
            int style = (state.Style & ~Visible) | (GetWindowLong(hwnd, StyleIndex) & Visible);
            if (!WriteStyle(hwnd, style)) return false;
            Forget(hwnd);
            return SetWindowPos(hwnd, IntPtr.Zero, screen.Left, screen.Top, screen.Right - screen.Left, screen.Bottom - screen.Top,
                NoZOrder | NoActivate | NoOwnerZOrder | FrameChanged | NoSendChanging);
        }
        finally { state.Switching = false; }
    }

    public static bool Lower(IntPtr hwnd)
    {
        return hwnd != IntPtr.Zero && !IsHosted(hwnd) && SetWindowPos(hwnd, Bottom, 0, 0, 0, 0,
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
