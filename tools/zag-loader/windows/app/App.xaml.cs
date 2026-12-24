using System.Windows;
using System.Text.Json;

namespace ZagLoader;

public partial class App : Application
{
    protected override async void OnStartup(StartupEventArgs e)
    {
        base.OnStartup(e);
#if VISUAL_REVIEW
        // This target has no production startup path, device probe or account access.
        var directory = System.IO.Path.Combine(AppContext.BaseDirectory,"Captures");
        try
        {
            var preview = new MainWindow(true) { ShowInTaskbar = false, ShowActivated = false,
                WindowStyle = WindowStyle.None, ResizeMode = ResizeMode.NoResize, IsHitTestVisible = false };
            MainWindow = preview;
            preview.Show();
            await preview.CaptureSmokeAsync(directory);
            Shutdown(0);
        }
        catch (Exception error)
        {
            Console.Error.WriteLine(error);
            if (Environment.GetEnvironmentVariable("GITHUB_ACTIONS") != "true")
                MessageBox.Show(error.ToString(),"Zag Loader visual review");
            Shutdown(1);
        }
#else
        bool smoke = e.Args is ["--smoke-test"];
        // CI only: launch with the real saved settings while device discovery,
        // the Apple TV list and the update check are held pending.
        bool startupTest = e.Args is ["--startup-test", _] or ["--startup-test", _, "unreadable"];
        // Last resort for exceptions from event handlers (async void): report
        // them in the window instead of closing Zag Loader. The smoke test
        // fails on any of them.
        DispatcherUnhandledException += (_, args) =>
        {
            if (smoke || startupTest)
            {
                Console.Error.WriteLine(args.Exception);
                args.Handled = true;
                Shutdown(1);
                return;
            }
            if (MainWindow is ZagLoader.MainWindow window && args.Exception is not (OutOfMemoryException or StackOverflowException))
            {
                window.ReportUnexpected(args.Exception);
                args.Handled = true;
            }
        };
        try
        {
            if (startupTest)
                ZagLoader.MainWindow.StartupTestGate = new TaskCompletionSource().Task;
            MainWindow = new MainWindow(smoke);
            MainWindow.Show();
            if (startupTest)
            {
                await ((ZagLoader.MainWindow)MainWindow).StartupSmokeAsync(int.Parse(e.Args[1]), e.Args.Length == 3);
                Shutdown(0);
                return;
            }
            // l10n-exempt-begin packaged self-checks: CI output, never shown to users
            if (smoke)
            {
                var capabilities = await Engine.DeviceAsync("capabilities");
                if (!capabilities.Flag("native_install_dev"))
                    throw new InvalidOperationException("Missing packaged native installation capability.");
                var account = $"zag-smoke-{Guid.NewGuid():N}@example.invalid";
                var status = await Engine.SessionsAsync([account]);
                if (status.ValueKind != JsonValueKind.Array || status.GetArrayLength() != 1
                    || status[0].Text("account") != account)
                    throw new InvalidOperationException("Packaged session status did not respond.");
                var reply = await Engine.RunAsync(["sign-out", "--account", account],
                    _ => Task.FromResult<string?>(null), _ => { });
                if (reply.Text("signed_out") != account)
                    throw new InvalidOperationException("Packaged private pipe did not respond.");
                using var fixture = JsonDocument.Parse("""
                    {"event":"ipa_download","client_id":"11111111111111111111111111111111",
                     "operation_id":"22222222222222222222222222222222","store_version":"1.2.0","account":"secret"}
                    """);
                var sanitised = Analytics.Sanitise(fixture.RootElement, "11111111111111111111111111111111");
                if (sanitised is null || sanitised.Contains("secret", StringComparison.Ordinal))
                    throw new InvalidOperationException("Analytics field filtering failed.");
                await ((ZagLoader.MainWindow)MainWindow).AccountSmokeAsync();
                if (Environment.GetEnvironmentVariable("ZAG_SMOKE_SCREENSHOTS") is { Length: > 0 } folder)
                    await ((ZagLoader.MainWindow)MainWindow).CaptureSmokeAsync(folder);
                Shutdown(0);
            }
            // l10n-exempt-end
        }
        catch (Exception error)
        {
            if (!smoke && !startupTest)
                MessageBox.Show(error.Message, "Zag Loader", MessageBoxButton.OK, MessageBoxImage.Error);
            else
                Console.Error.WriteLine(error);
            Shutdown(1);
        }
#endif
    }
}
