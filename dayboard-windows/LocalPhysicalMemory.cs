using System;
using System.Runtime.InteropServices;

public static class LocalPhysicalMemory
{
    [StructLayout(LayoutKind.Sequential)]
    private struct MemoryStatus
    {
        public uint Length, MemoryLoad;
        public ulong TotalPhys, AvailPhys, TotalPageFile, AvailPageFile;
        public ulong TotalVirtual, AvailVirtual, ExtendedVirtual;
    }

    public sealed class Sample
    {
        public ulong Total { get; private set; }
        public ulong Available { get; private set; }
        public ulong Used { get { return Total - Available; } }
        public double Percent { get { return 100.0 * Used / Total; } }

        internal Sample(ulong total, ulong available)
        {
            Total = total;
            Available = available;
        }
    }

    [DllImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool GlobalMemoryStatusEx(ref MemoryStatus buffer);

    public static Sample Read()
    {
        var status = new MemoryStatus { Length = (uint)Marshal.SizeOf(typeof(MemoryStatus)) };
        if (!GlobalMemoryStatusEx(ref status) || status.TotalPhys == 0 || status.AvailPhys > status.TotalPhys) return null;
        return new Sample(status.TotalPhys, status.AvailPhys);
    }
}
