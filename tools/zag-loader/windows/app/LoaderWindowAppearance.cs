using System;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Interop;

namespace ZagLoader;

// Native non-client appearance: keep the OS frame, resize borders and controls.
internal static class LoaderWindowAppearance
{
    private static bool installed, dark;
    [DllImport("dwmapi.dll", ExactSpelling = true)]
    private static extern int DwmSetWindowAttribute(IntPtr hwnd, int attribute, ref int value, int size);

    internal static void Install()
    {
        if (installed) return;
        installed = true;
        EventManager.RegisterClassHandler(typeof(Window), FrameworkElement.LoadedEvent,
            new RoutedEventHandler((sender, _) => { if (sender is Window window) Apply(window); }));
    }

    internal static void Set(bool value)
    {
        dark = value;
        if (Application.Current is null) return;
        foreach (Window window in Application.Current.Windows) Apply(window);
    }

    internal static void Apply(Window window)
    {
        var handle = new WindowInteropHelper(window).Handle;
        if (handle == IntPtr.Zero) return;
        bool contrast = SystemParameters.HighContrast;
        int immersive = dark && !contrast ? 1 : 0;
        int hr = DwmSetWindowAttribute(handle,20,ref immersive,4);
        // Older Windows 10 releases used attribute 19; unsupported attributes
        // are harmless and the normal system frame remains intact.
        if (hr != 0) DwmSetWindowAttribute(handle,19,ref immersive,4);
        if (OperatingSystem.IsWindowsVersionAtLeast(10,0,22000))
        {
            // Explicit colours also support a manual Dark override on a light OS.
            int Rgb(int r,int g,int b) => r | (g << 8) | (b << 16);
            int caption = contrast ? -1 : dark ? Rgb(20,30,51) : Rgb(247,249,253);
            int text = contrast ? -1 : dark ? Rgb(232,237,245) : Rgb(29,29,31);
            int border = contrast ? -1 : dark ? Rgb(41,55,78) : Rgb(220,220,222);
            DwmSetWindowAttribute(handle,34,ref border,4);
            DwmSetWindowAttribute(handle,35,ref caption,4);
            DwmSetWindowAttribute(handle,36,ref text,4);
        }
    }
}
