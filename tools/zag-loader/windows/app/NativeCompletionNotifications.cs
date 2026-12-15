using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Interop;
using System.Windows.Threading;

namespace ZagLoader;

internal static class NativeCompletionNotifications
{
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct NotificationData
    {
        public uint Size;
        public IntPtr Window;
        public uint Id, Flags, Callback;
        public IntPtr Icon;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string Tip;
        public uint State, StateMask;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 256)] public string Info;
        public uint Timeout;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 64)] public string Title;
        public uint InfoFlags;
        public Guid Guid;
        public IntPtr BalloonIcon;
    }
    [DllImport("shell32.dll", EntryPoint = "Shell_NotifyIconW", CharSet = CharSet.Unicode)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool ShellNotifyIcon(uint command, ref NotificationData data);
    [DllImport("user32.dll", EntryPoint = "LoadIconW")]
    private static extern IntPtr LoadIcon(IntPtr instance, IntPtr name);
    [DllImport("user32.dll", EntryPoint = "SendMessageW")]
    private static extern IntPtr SendMessage(IntPtr window, uint message, IntPtr wparam, IntPtr lparam);
    private static DispatcherTimer? removal;
    private static NotificationData? active;
    private const uint Add = 0, Modify = 1, Delete = 2, IconFlag = 2, TipFlag = 4, InfoFlag = 16;
    private static string Bound(string value, int size) => value.Length < size ? value : value[..(size-1)];
    internal static void Clear()
    {
        removal?.Stop(); removal = null;
        if (active is { } current) ShellNotifyIcon(Delete, ref current);
        active = null;
    }
    // A native shell notification can still be suppressed by Windows settings.
    internal static bool Show(Window owner, string title, string body, bool attention = false)
    {
        if (!OperatingSystem.IsWindows()) return false;
        var hwnd = new WindowInteropHelper(owner).Handle;
        if (hwnd == IntPtr.Zero) return false;
        Clear();
        var icon = SendMessage(hwnd, 0x007F, new IntPtr(1), IntPtr.Zero);
        if (icon == IntPtr.Zero) icon = LoadIcon(IntPtr.Zero, new IntPtr(32512));
        var data = new NotificationData { Size = (uint)Marshal.SizeOf<NotificationData>(), Window = hwnd,
            Id = 0x5A4147, Flags = IconFlag | TipFlag, Icon = icon, Tip = Bound(title,128),
            Info = "", Title = "" };
        if (!ShellNotifyIcon(Add, ref data)) return false;
        active = data;
        data.Flags = InfoFlag;
        data.Title = Bound(title,64); data.Info = Bound(body,256);
        data.InfoFlags = (attention ? 2u : 1u) | 0x10u; // no notification sound
        data.Timeout = 10000;
        if (!ShellNotifyIcon(Modify, ref data)) { Clear(); return false; }
        removal = new DispatcherTimer { Interval = TimeSpan.FromSeconds(30) };
        removal.Tick += (_,_) => Clear(); removal.Start();
        return true;
    }
}
