using Microsoft.Win32;
using System.Diagnostics;
using System.IO;
using System.Text.Json;
using System.Text.RegularExpressions;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;

namespace ZagLoader;

public sealed class MainWindow : Window
{
    private sealed class Preferences
    {
        public Preferences() { }
        public string Language { get; set; } = "en";
        public string Theme { get; set; } = "System";
        public string Channel { get; set; } = "beta";
        public List<string> Accounts { get; set; } = [];
        public string? Active { get; set; }
        public Dictionary<string, string> PendingSetup { get; set; } = new(StringComparer.OrdinalIgnoreCase);
        public string? AnalyticsClient { get; set; }
        public bool AnalyticsLaunchQueued { get; set; }
        public bool AnalyticsInstallQueued { get; set; }
    }

    private sealed record Device(string Id, string Transport, string Model, string Name,
                                 string Version, bool Trusted, bool DeveloperMode);
    private sealed record Account(string Email, string Team, long? Expires);

    private static string UserDirectory => Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Zag Loader");
    private static string PreferencesPath => Path.Combine(UserDirectory, "desktop.json");
    private readonly Localisation language = new();
    private readonly Analytics analytics = new(UserDirectory);
    private readonly DispatcherTimer analyticsTimer = new() { Interval = TimeSpan.FromSeconds(30) };
    private readonly Preferences preferences;
    private readonly DispatcherTimer refresh = new() { Interval = TimeSpan.FromSeconds(12) };
    private List<Device> devices = [];
    private List<Account> accounts = [];
    private Device? selected;
    private bool busy;
    private bool probing;
    private bool installEnabled;
    private bool signedUpdatesEnabled;
    private string? deviceWarning;
    private string? sessionEmail;
    private bool newAccount;
    private ListBox deviceList = null!;
    private ListBox accountList = null!;
    private WrapPanel accountActions = null!;
    private TextBlock status = null!;
    private ProgressBar progress = null!;
    private Button browse = null!;
    private Button official = null!;
    private Button? pair;
    private Button? resume;
    private BitmapImage artwork = null!;

    public MainWindow() : this(false) { }

    internal MainWindow(bool smoke)
    {
        preferences = smoke ? new() : LoadPreferences();
        language.Select(preferences.Language);
        ApplyTheme();
        Title = "Zag Loader";
        Width = 1000;
        Height = 720;
        MinWidth = 740;
        MinHeight = 600;
        WindowStartupLocation = WindowStartupLocation.CenterScreen;
        FontFamily = new FontFamily("Segoe UI Variable, Segoe UI");
        FontSize = 14;
        artwork = new BitmapImage(new Uri("pack://application:,,,/ZagLoader.png"));
        Icon = artwork;
        Render();
        if (smoke)
            return;
        Loaded += async (_, _) =>
        {
            await CheckUpdateCapabilityAsync();
            await RefreshDevicesAsync();
            await RefreshSessionsAsync();
            refresh.Start();
            ConfigureAnalytics();
            analyticsTimer.Start();
        };
        Closing += (_, e) => { if (busy) e.Cancel = true; };
        Closed += (_, _) =>
        {
            refresh.Stop();
            analyticsTimer.Stop();
            analytics.Dispose();
        };
        refresh.Tick += async (_, _) => await RefreshDevicesAsync();
        analyticsTimer.Tick += async (_, _) => await analytics.FlushAsync();
    }

    private string T(string phrase) => language.Get(phrase);

    private static Preferences LoadPreferences()
    {
        try
        {
            if (!File.Exists(PreferencesPath) || new FileInfo(PreferencesPath).Length > 64 * 1024)
                return new();
            var saved = JsonSerializer.Deserialize<Preferences>(File.ReadAllText(PreferencesPath));
            if (saved?.Accounts is null)
                return new();
            saved.Accounts = saved.Accounts.Where(ValidEmail).Distinct(StringComparer.OrdinalIgnoreCase).Take(32).ToList();
            if (!saved.Accounts.Contains(saved.Active ?? "", StringComparer.OrdinalIgnoreCase))
                saved.Active = saved.Accounts.FirstOrDefault();
            if (saved.Channel is not ("stable" or "beta" or "nightly"))
                saved.Channel = "beta";
            saved.PendingSetup = (saved.PendingSetup ?? []).Where(entry =>
                ValidDeviceId(entry.Key) && Regex.IsMatch(entry.Value, @"\A[A-Z0-9]{10}\z"))
                .Take(32).ToDictionary(entry => entry.Key.ToLowerInvariant(), entry => entry.Value);
            if (saved.AnalyticsClient is not null && !Regex.IsMatch(saved.AnalyticsClient, @"\A[a-f0-9]{32}\z"))
                saved.AnalyticsClient = null;
            return saved;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or JsonException)
        {
            return new();
        }
    }

    private static bool ValidEmail(string email) =>
        email is { Length: > 0 and <= 320 } && email.Count(c => c == '@') == 1 &&
        email.All(c => c > ' ' && c < 127);

    private void SavePreferences()
    {
        Directory.CreateDirectory(UserDirectory);
        string temp = Path.Combine(UserDirectory, Guid.NewGuid().ToString("N") + ".tmp");
        try
        {
            File.WriteAllText(temp, JsonSerializer.Serialize(preferences));
            File.Move(temp, PreferencesPath, overwrite: true);
        }
        finally { File.Delete(temp); }
    }

    private void ApplyTheme() => ThemeMode = preferences.Theme switch
    {
        "Light" => System.Windows.ThemeMode.Light,
        "Dark" => System.Windows.ThemeMode.Dark,
        _ => System.Windows.ThemeMode.System
    };

    private static TextBlock Label(string text, double size = 14) =>
        new() { Text = text, FontSize = size, TextWrapping = TextWrapping.Wrap };
    private Button Action(string label, RoutedEventHandler click)
    {
        var button = new Button { Content = T(label), Padding = new Thickness(14, 7, 14, 7),
                                  Margin = new Thickness(0, 0, 8, 6) };
        button.Click += click;
        return button;
    }

    private void Render()
    {
        var shell = new DockPanel { Margin = new Thickness(28, 22, 28, 18) };
        var header = new DockPanel { Margin = new Thickness(0, 0, 0, 24) };
        var navigation = new WrapPanel { HorizontalAlignment = HorizontalAlignment.Right, MaxWidth = 490 };
        navigation.Children.Add(Action("Donate", (_, _) => OpenLink("https://zagstore.app/contribute")));
        navigation.Children.Add(Action("Discord", (_, _) => OpenLink("https://discord.zagstore.app")));
        navigation.Children.Add(Action("GitHub", (_, _) => OpenLink("https://github.com/zagstore/ZagLoader")));
        if (Engine.TvAvailable)
            navigation.Children.Add(Action("Apple TV", async (_, _) => await AppleTvAsync()));
        if (signedUpdatesEnabled)
            navigation.Children.Add(Action("Install signed update…", async (_, _) => await UpdateAsync()));
        navigation.Children.Add(Action("Settings", (_, _) => Settings()));
        DockPanel.SetDock(navigation, Dock.Right);
        header.Children.Add(navigation);
        var brand = new StackPanel { Orientation = Orientation.Horizontal };
        brand.Children.Add(new Image { Source = artwork, Width = 48, Height = 48, Margin = new Thickness(0, 0, 12, 0) });
        var brandText = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
        brandText.Children.Add(new TextBlock { Text = "Zag Loader", FontSize = 27, FontWeight = FontWeights.SemiBold });
        brandText.Children.Add(Label("1.2.0 (5)", 12));
        brand.Children.Add(brandText);
        header.Children.Add(brand);
        DockPanel.SetDock(header, Dock.Top);
        shell.Children.Add(header);

        var footer = new StackPanel { Margin = new Thickness(0, 16, 0, 0) };
        status = Label(T("Ready"));
        AutomationProperties.SetLiveSetting(status, AutomationLiveSetting.Polite);
        footer.Children.Add(status);
        progress = new ProgressBar { Height = 5, Maximum = 100, Visibility = Visibility.Collapsed,
                                     Margin = new Thickness(0, 9, 0, 0) };
        AutomationProperties.SetName(progress, T("Installation progress"));
        footer.Children.Add(progress);
        DockPanel.SetDock(footer, Dock.Bottom);
        shell.Children.Add(footer);

        var layout = new Grid();
        layout.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(255) });
        layout.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        var side = new DockPanel { Margin = new Thickness(0, 0, 22, 0) };
        var sideHeader = new StackPanel();
        sideHeader.Children.Add(new TextBlock { Text = T("Apple IDs"), FontSize = 21, FontWeight = FontWeights.SemiBold,
                                               Margin = new Thickness(0, 0, 0, 10) });
        accountActions = new WrapPanel();
        accountActions.Children.Add(Action("Add Apple ID", async (_, _) => await SignInAsync(true)));
        accountActions.Children.Add(Action("Sign In", async (_, _) => await SignInAsync(false)));
        accountActions.Children.Add(Action("Certificates", async (_, _) => await CertificatesAsync()));
        accountActions.Children.Add(Action("Sign Out", async (_, _) => await SignOutAsync()));
        sideHeader.Children.Add(accountActions);
        DockPanel.SetDock(sideHeader, Dock.Top);
        side.Children.Add(sideHeader);
        accountList = new ListBox();
        AutomationProperties.SetName(accountList, T("Apple IDs"));
        accountList.SelectionChanged += (_, _) =>
        {
            if (accountList.SelectedItem is ListBoxItem { Tag: Account account })
            {
                preferences.Active = account.Email;
                try { SavePreferences(); }
                catch (Exception error) when (error is IOException or UnauthorizedAccessException)
                { status.Text = T("Unable to save settings."); }
            }
        };
        side.Children.Add(accountList);
        layout.Children.Add(side);

        var main = new DockPanel();
        Grid.SetColumn(main, 1);
        var deviceHeader = new DockPanel { Margin = new Thickness(0, 0, 0, 10) };
        var reload = Action("Refresh", async (_, _) => await RefreshDevicesAsync());
        DockPanel.SetDock(reload, Dock.Right);
        deviceHeader.Children.Add(reload);
        deviceHeader.Children.Add(new TextBlock { Text = T("Devices"), FontSize = 21, FontWeight = FontWeights.SemiBold });
        DockPanel.SetDock(deviceHeader, Dock.Top);
        main.Children.Add(deviceHeader);
        var actions = new WrapPanel { Margin = new Thickness(0, 12, 0, 0) };
        official = Action("Install Zag Store", async (_, _) => await InstallAsync(null));
        official.Background = new LinearGradientBrush((Color)ColorConverter.ConvertFromString("#A92C65"),
                                                      (Color)ColorConverter.ConvertFromString("#6540A8"), 20);
        official.Foreground = Brushes.White;
        browse = Action("Choose IPA…", async (_, _) => await BrowseAsync());
        actions.Children.Add(official);
        actions.Children.Add(browse);
        pair = Action("Pair Device", async (_, _) => await PairDeviceAsync());
        pair.ToolTip = T("Pair or recover a USB device");
        actions.Children.Add(pair);
        resume = Action("Resume Signing Setup", async (_, _) => await ResumeSetupAsync());
        actions.Children.Add(resume);
        DockPanel.SetDock(actions, Dock.Bottom);
        main.Children.Add(actions);
        deviceList = new ListBox { AllowDrop = true };
        AutomationProperties.SetName(deviceList, T("Devices"));
        deviceList.SelectionChanged += (_, _) =>
        {
            selected = (deviceList.SelectedItem as ListBoxItem)?.Tag as Device;
            UpdateActions();
        };
        deviceList.PreviewDragOver += (_, e) =>
        {
            e.Effects = CanInstall && SingleIpa(e.Data) is not null ? DragDropEffects.Copy : DragDropEffects.None;
            e.Handled = true;
        };
        deviceList.Drop += async (_, e) =>
        {
            if (CanInstall && SingleIpa(e.Data) is { } file)
                await InstallAsync(file);
        };
        main.Children.Add(deviceList);
        layout.Children.Add(main);
        shell.Children.Add(layout);
        Content = shell;
        RenderAccounts();
        RenderDevices();
    }

    private void RenderAccounts()
    {
        accountList.Items.Clear();
        foreach (var account in accounts)
        {
            var card = new StackPanel { Margin = new Thickness(5, 6, 5, 6) };
            card.Children.Add(new TextBlock { Text = account.Email, TextTrimming = TextTrimming.CharacterEllipsis,
                                              FontWeight = FontWeights.SemiBold, ToolTip = account.Email });
            var available = account.Expires > DateTimeOffset.UtcNow.ToUnixTimeSeconds();
            card.Children.Add(Label(available ? (string.IsNullOrEmpty(account.Team) ? T("Signed In") : account.Team)
                                             : T("Sign In Required"), 12));
            var row = new ListBoxItem { Tag = account, Content = card };
            accountList.Items.Add(row);
            if (string.Equals(account.Email, preferences.Active, StringComparison.OrdinalIgnoreCase))
                accountList.SelectedItem = row;
        }
    }

    private void RenderDevices()
    {
        var previous = selected;
        deviceList.Items.Clear();
        foreach (var device in devices)
        {
            var card = new StackPanel { Margin = new Thickness(8, 9, 8, 9) };
            card.Children.Add(new TextBlock { Text = device.Name, FontSize = 17, FontWeight = FontWeights.SemiBold });
            card.Children.Add(Label(T(device.Transport == "usb" ? "USB" : "Wi-Fi")
                                        + (device.Model.Length > 0 ? $"  ·  {device.Model}" : "")
                                        + (device.Version.Length > 0 ? $"  ·  {device.Version}" : ""), 13));
            card.Children.Add(Label(T(!device.Trusted ? "Unlock and trust this device"
                : device.DeveloperMode ? "Ready" : "Developer Mode is required"), 12));
            var row = new ListBoxItem { Tag = device, Content = card };
            deviceList.Items.Add(row);
            if (previous is not null && previous.Id == device.Id && previous.Transport == device.Transport)
                deviceList.SelectedItem = row;
        }
        if (deviceList.SelectedItem is null && deviceList.Items.Count > 0)
            deviceList.SelectedIndex = 0;
        if (devices.Count == 0)
        {
            var item = new ListBoxItem { Content = Label(deviceWarning ?? T("Connect an iPhone or iPad to get started.")),
                                         IsEnabled = false, Padding = new Thickness(8, 12, 8, 12) };
            deviceList.Items.Add(item);
        }
        UpdateActions();
    }

    private bool CanInstall => !busy && installEnabled &&
                               selected is { Trusted: true, DeveloperMode: true };

    private void UpdateActions()
    {
        if (official is null)
            return;
        accountActions.IsEnabled = accountList.IsEnabled = deviceList.IsEnabled = !busy;
        official.IsEnabled = browse.IsEnabled = CanInstall;
        official.ToolTip = browse.ToolTip = !installEnabled ? T("Installation requires a write-enabled build.")
            : !CanInstall ? T("Select a trusted device with Developer Mode enabled.") : null;
        if (pair is not null)
        {
            pair.Visibility = installEnabled ? Visibility.Visible : Visibility.Collapsed;
            pair.IsEnabled = !busy && selected?.Transport == "usb";
        }
        if (resume is not null)
        {
            var known = selected is not null && preferences.PendingSetup.ContainsKey(selected.Id.ToLowerInvariant());
            resume.Visibility = known ? Visibility.Visible : Visibility.Collapsed;
            resume.IsEnabled = CanInstall && known && selected?.Transport == "usb";
        }
    }

    private async Task RefreshDevicesAsync()
    {
        if (busy || probing)
            return;
        probing = true;
        try
        {
            var cap = await Engine.DeviceAsync("capabilities");
            installEnabled = cap.Flag("native_install_dev");
            var discovery = await Engine.DeviceAsync("discover-devices");
            var rows = discovery.Field("devices");
            if (rows.ValueKind != JsonValueKind.Array)
                throw new InvalidOperationException("Invalid device discovery response.");
            var targets = rows.EnumerateArray().Select(row => (Id: row.Text("udid"), Transport: row.Text("connection")))
                .Where(row => row.Transport is "usb" or "network" && ValidDeviceId(row.Id))
                .Distinct().Take(16);
            var found = new List<Device>();
            foreach (var row in targets)
            {
                if (busy)
                    return;
                var metadata = await Engine.DeviceAsync("device-status", row.Id, row.Transport);
                var trusted = metadata.Flag("trust_verified") && metadata.Text("connection") == row.Transport;
                var details = metadata.Field("device");
                var kind = details.Text("DeviceClass");
                if (trusted && kind is not ("iPhone" or "iPad"))
                    continue;
                found.Add(new Device(row.Id, row.Transport, trusted ? details.Text("ProductType") : "",
                    trusted ? details.Text("DeviceName", kind) : T("Apple device"),
                    trusted ? details.Text("ProductVersion") : "", trusted, trusted && metadata.Flag("developer_mode")));
            }
            devices = found;
            deviceWarning = null;
        }
        catch (Exception error) when (error is IOException or InvalidOperationException or TimeoutException or
                                        OperationCanceledException or JsonException or System.ComponentModel.Win32Exception)
        {
            devices = [];
            deviceWarning = T("Apple Devices could not be reached. Install Apple Devices, then unlock and reconnect your device.");
        }
        finally
        {
            probing = false;
            if (!busy)
                RenderDevices();
        }
    }

    private static bool ValidDeviceId(string id) =>
        Regex.IsMatch(id, @"\A(?:[0-9A-Fa-f]{40}|[0-9A-Fa-f]{8}-[0-9A-Fa-f]{16})\z");

    private async Task RefreshSessionsAsync()
    {
        accounts = preferences.Accounts.Select(email => new Account(email, "", null)).ToList();
        if (accounts.Count > 0)
        {
            try
            {
                var response = await Engine.SessionsAsync(preferences.Accounts);
                if (response.ValueKind != JsonValueKind.Array)
                    return;
                var rows = response.EnumerateArray().ToArray();
                accounts = accounts.Select(account =>
                {
                    var found = rows.FirstOrDefault(row => string.Equals(row.Text("account"), account.Email, StringComparison.OrdinalIgnoreCase));
                    var expiry = found.Field("expires");
                    return new Account(account.Email, found.Text("name"),
                        expiry.ValueKind == JsonValueKind.Number && expiry.TryGetInt64(out long unix) ? unix : null);
                }).ToList();
            }
            catch (Exception error) when (error is IOException or InvalidOperationException or JsonException or
                                            OperationCanceledException or System.ComponentModel.Win32Exception)
            {
                status.Text = T("Could not read local Apple ID sessions.");
            }
        }
        RenderAccounts();
    }

    private async Task RunOperationAsync(Func<Task> execute)
    {
        if (busy)
            return;
        busy = true;
        progress.Visibility = Visibility.Visible;
        progress.IsIndeterminate = true;
        UpdateActions();
        try { await execute(); }
        catch (Exception error) when (error is IOException or InvalidOperationException or UnauthorizedAccessException
                                       or JsonException or OperationCanceledException or System.ComponentModel.Win32Exception)
        {
            status.Text = error is OperationCanceledException ? T("The helper did not respond in time.") : T(error.Message);
        }
        finally
        {
            newAccount = false;
            sessionEmail = null;
            busy = false;
            progress.Visibility = Visibility.Collapsed;
            UpdateActions();
        }
    }

    private Task<JsonElement> RunEngineAsync(IEnumerable<string> arguments, Action<JsonElement>? observe = null) =>
        Engine.RunAsync(arguments, PromptAsync, message =>
        {
            ObserveProgress(message);
            observe?.Invoke(message);
        }, analytics);

    private void ObserveProgress(JsonElement message)
    {
        if (message.Text("type") == "progress")
        {
            var stage = message.Text("stage");
            status.Text = T(stage switch
            {
                "installation" => "Installing on device…",
                "handoff" => "Setting up signing…",
                "preflight" => "Checking installation…",
                "signing" => "Signing app…",
                "download" => "Downloading Zag Store…",
                "provision" => "Preparing provisioning profiles…",
                _ => stage.Replace('_', ' ')
            });
            var percent = message.Field("percent");
            progress.IsIndeterminate = percent.ValueKind != JsonValueKind.Number;
            if (!progress.IsIndeterminate)
                progress.Value = Math.Clamp(percent.GetDouble(), 0, 100);
        }
        if (message.Text("type") == "handoff_phase")
            status.Text = T(message.Text("phase") switch
            {
                "delivering" => "Preparing Signing Setup…",
                "awaiting" => "Open Zag Store on the device to finish Signing Setup.",
                _ => "Setting up signing…"
            });
    }

    private Task<string?> PromptAsync(JsonElement prompt)
    {
        var message = prompt.Text("message");
        var confirmation = prompt.Text("confirmation");
        if (!string.IsNullOrEmpty(confirmation))
            return Task.FromResult(MessageBox.Show(this, T(message), Title,
                MessageBoxButton.OKCancel, MessageBoxImage.Question, MessageBoxResult.Cancel)
                == MessageBoxResult.OK ? confirmation : null);
        if (message is "Apple ID session credentials: " or "Apple ID credentials: " or "Apple ID session: ")
        {
            var login = new CredentialDialog(this, T, newAccount ? null : sessionEmail ?? preferences.Active,
                                             message != "Apple ID session: ");
            if (login.ShowDialog() != true)
                return Task.FromResult<string?>(null);
            var email = login.Email.Trim();
            if (!ValidEmail(email))
                return Task.FromResult<string?>(null);
            sessionEmail = email;
            string reply = message switch
            {
                "Apple ID session: " => JsonSerializer.Serialize(new { email, keep = login.Keep }),
                "Apple ID credentials: " => JsonSerializer.Serialize(new { email, password = login.Password }),
                _ => JsonSerializer.Serialize(new { email, password = login.Password, keep = login.Keep })
            };
            login.ClearPassword();
            return Task.FromResult<string?>(reply);
        }
        if (message.StartsWith("Apple verification options:", StringComparison.Ordinal))
        {
            var verification = new VerificationDialog(this, T, message);
            string? choice = verification.ShowDialog() == true ? verification.Answer : null;
            verification.ClearPassword();
            return Task.FromResult(choice);
        }
        var dialog = new ReplyDialog(this, T, T(message), prompt.Flag("secure"));
        string? answer = dialog.ShowDialog() == true ? dialog.Answer : null;
        dialog.ClearPassword();
        return Task.FromResult(answer);
    }

    private Task SignInAsync(bool add) => RunOperationAsync(async () =>
    {
        newAccount = add;
        status.Text = T("Signing in…");
        var result = await RunEngineAsync(["sign-in"]);
        if (result.Field("session").Text("account", sessionEmail ?? "") is { } email && ValidEmail(email))
        {
            if (!preferences.Accounts.Contains(email, StringComparer.OrdinalIgnoreCase) && preferences.Accounts.Count < 32)
                preferences.Accounts.Add(email);
            preferences.Active = email;
            SavePreferences();
        }
        await RefreshSessionsAsync();
        status.Text = T("Signed In");
    });

    private Task SignOutAsync() => RunOperationAsync(async () =>
    {
        if (preferences.Active is not { } email)
            return;
        if (MessageBox.Show(this, T("Sign out of this Apple ID?") + "\n" + email, Title,
                            MessageBoxButton.OKCancel, MessageBoxImage.Question, MessageBoxResult.Cancel) != MessageBoxResult.OK)
            return;
        await RunEngineAsync(["sign-out", "--account", email]);
        preferences.Accounts.RemoveAll(account => string.Equals(account, email, StringComparison.OrdinalIgnoreCase));
        preferences.Active = preferences.Accounts.FirstOrDefault();
        SavePreferences();
        await RefreshSessionsAsync();
        status.Text = T("Signed Out");
    });

    private Task CertificatesAsync() => RunOperationAsync(async () =>
    {
        var rows = new List<CertificateRow>();
        status.Text = T("Loading certificates…");
        var result = await RunEngineAsync(["certificates"], message =>
        {
            if (message.Text("type") != "certificate_inventory_row")
                return;
            var row = message.Field("row");
            var expires = row.Field("expires");
            if (expires.ValueKind != JsonValueKind.Number || !expires.TryGetInt64(out long expiry))
                return;
            rows.Add(new CertificateRow(row.Text("name"), row.Text("serial"), row.Text("fingerprint"),
                DateTimeOffset.FromUnixTimeSeconds(expiry).ToLocalTime(), row.Flag("key_available")));
        });
        var account = result.Text("account");
        var team = result.Text("team");
        var canRevoke = ValidEmail(account) && Regex.IsMatch(team, @"\A[A-Z0-9]{10}\z");
        var dialog = new CertificatesDialog(this, T, rows, permitRevocation: canRevoke);
        var selected = dialog.ShowDialog();
        status.Text = T("Ready");
        if (selected != true || !canRevoke)
            return;
        sessionEmail = account;
        if (dialog.Revoke is { } certificate)
        {
            status.Text = T("Revoking certificate…");
            await RunEngineAsync(["certificates", "--import-account", account, "--import-team", team,
                                  "--revoke-fingerprint", certificate.Fingerprint]);
            status.Text = T("Certificate revoked");
        }
        else if (dialog.Export is { } export)
        {
            var picker = new SaveFileDialog { Title = T("Export Certificate"), DefaultExt = ".p12",
                Filter = "PKCS#12 (*.p12)|*.p12", FileName = "ZagLoader-" + team + ".p12", AddExtension = true };
            if (picker.ShowDialog(this) != true)
                return;
            if (File.Exists(picker.FileName))
                throw new InvalidOperationException("Choose a new file for the certificate export.");
            status.Text = T("Exporting certificate…");
            await RunEngineAsync(["certificates", "--import-account", account, "--import-team", team,
                                  "--export-fingerprint", export.Fingerprint, "--export-path", picker.FileName]);
            status.Text = T("Certificate exported");
        }
    });

    private static string? SingleIpa(IDataObject data) =>
        data.GetDataPresent(DataFormats.FileDrop) &&
        data.GetData(DataFormats.FileDrop) is string[] { Length: 1 } paths &&
        paths[0].EndsWith(".ipa", StringComparison.OrdinalIgnoreCase) ? paths[0] : null;

    private async Task BrowseAsync()
    {
        if (!CanInstall)
            return;
        var picker = new OpenFileDialog { Filter = "iOS app (*.ipa)|*.ipa", CheckFileExists = true,
                                          Multiselect = false, Title = T("Choose IPA…") };
        if (picker.ShowDialog(this) == true)
            await InstallAsync(picker.FileName);
    }

    private Task InstallAsync(string? file)
    {
        if (!CanInstall || selected is not { } target)
            return Task.CompletedTask;
        return RunOperationAsync(async () =>
        {
            var arguments = new List<string> { "--usb-transport", "standalone", "--native-gui-dev",
                                               "--target-udid", target.Id, "--target-transport", target.Transport };
            if (file is null)
            {
                status.Text = T("Preparing Zag Store installation…");
                arguments.AddRange(["install", "--channel", preferences.Channel]);
            }
            else
            {
                status.Text = T("Inspecting IPA…");
                var ipa = await Engine.InspectIpaAsync(file);
                if (ipa.Text("bundle").Length == 0 || ipa.Text("version").Length == 0 || ipa.Text("build").Length == 0)
                    throw new InvalidOperationException("The IPA is missing required app metadata.");
                if (MessageBox.Show(this, $"{T("Install IPA")}\n\n{ipa.Text("name")}  {ipa.Text("version")} ({ipa.Text("build")})"
                        + $"\n{ipa.Text("bundle")}", Title, MessageBoxButton.OKCancel, MessageBoxImage.Question,
                        MessageBoxResult.Cancel) != MessageBoxResult.OK)
                {
                    status.Text = T("Installation cancelled.");
                    return;
                }
                arguments.AddRange(["install-imported", file, "--bundle", ipa.Text("bundle"),
                                    "--version", ipa.Text("version"), "--build", ipa.Text("build")]);
            }
            var result = await RunEngineAsync(arguments);
            if (file is null && Regex.Match(result.Text("installed_bundle"), @"\Aapp\.zagstore\.ios\.([A-Z0-9]{10})\z") is { Success: true } bundle)
            {
                var id = target.Id.ToLowerInvariant();
                if (result.Text("signing_setup") is "deferred" or "incomplete" or "requires_usb" &&
                    (preferences.PendingSetup.Count < 32 || preferences.PendingSetup.ContainsKey(id)))
                    preferences.PendingSetup[id] = bundle.Groups[1].Value;
                else
                    preferences.PendingSetup.Remove(id);
                SavePreferences();
            }
            status.Text = T(result.Text("signing_setup") switch
            {
                "incomplete" => "Installed. Signing setup is incomplete.",
                "deferred" => "Installed. Signing setup is pending.",
                "requires_usb" => "Installed over Wi-Fi. Connect through USB to resume Signing Setup.",
                _ => "Installation complete"
            });
            await RefreshSessionsAsync();
        });
    }

    private async Task PairDeviceAsync()
    {
        if (busy || !installEnabled || selected is not { Transport: "usb" } target)
            return;
        await RunOperationAsync(async () =>
        {
            if (MessageBox.Show(this, T("Pair this USB device? Unlock it and respond to the Trust prompt."),
                Title, MessageBoxButton.OKCancel, MessageBoxImage.Question, MessageBoxResult.Cancel) != MessageBoxResult.OK)
                return;
            status.Text = T("Checking device pairing…");
            var check = await Engine.DeviceAsync("--target", target.Id, "usb", "pairing-check", "CHECK-PAIRING");
            var response = check.Text("status") switch
            {
                "recovery_pending" => await Engine.DeviceAsync("--target", target.Id, "usb", "recover-pairing", "RECOVER-PAIRING"),
                "replacement_required" or "incomplete" => await Engine.DeviceAsync("--target", target.Id, "usb",
                    "pair-device", Guid.NewGuid().ToString("D").ToUpperInvariant(), "PAIR-DEVICE"),
                _ => check
            };
            status.Text = T("Pairing status") + "  ·  " + T(response.Text("status").Replace('_', ' '));
        });
        await RefreshDevicesAsync();
    }

    private Task ResumeSetupAsync()
    {
        if (!CanInstall || selected is not { Transport: "usb" } target ||
            !preferences.PendingSetup.TryGetValue(target.Id.ToLowerInvariant(), out var team))
            return Task.CompletedTask;
        return RunOperationAsync(async () =>
        {
            status.Text = T("Open Zag Store on the device to finish Signing Setup.");
            var result = await RunEngineAsync(["--usb-transport", "standalone", "--native-gui-dev",
                "--target-udid", target.Id, "--target-transport", target.Transport, "setup", "--team", team]);
            if (result.Text("signing_setup") == "incomplete")
                status.Text = T("Signing setup is incomplete.");
            else
            {
                preferences.PendingSetup.Remove(target.Id.ToLowerInvariant());
                SavePreferences();
                status.Text = T("Signing Setup complete");
            }
        });
    }

    private async Task AppleTvAsync()
    {
        if (busy)
            return;
        var tv = new AppleTvWindow(this, T);
        if (tv.ShowDialog() != true || tv.Selection is not { } target)
            return;
        await RunOperationAsync(async () =>
        {
            status.Text = T("Inspecting IPA…");
            using var source = new FileStream(target.Ipa, FileMode.Open, FileAccess.Read, FileShare.Read);
            if (source.Length is <= 0 or > 512L * 1024L * 1024L)
                throw new InvalidOperationException("The IPA is too large.");
            var sourceDigest = Convert.ToHexStringLower(await System.Security.Cryptography.SHA256.HashDataAsync(source));
            var ipa = await Engine.InspectIpaAsync(target.Ipa);
            if (ipa.Text("bundle").Length == 0 || ipa.Text("version").Length == 0 || ipa.Text("build").Length == 0)
                throw new InvalidOperationException("The IPA is missing required app metadata.");
            await Engine.InstallTvAsync(["--record", target.Record, "--udid", target.Udid,
                "--os", target.Version, "--ipa", target.Ipa, "--source-sha256", sourceDigest, "--bundle", ipa.Text("bundle"),
                "--version", ipa.Text("version"), "--build", ipa.Text("build")], PromptAsync, ObserveProgress);
            status.Text = T("Installation complete");
        });
    }

    private void ConfigureAnalytics()
    {
        analytics.Configure(preferences.AnalyticsClient);
        if (preferences.AnalyticsClient is null)
            return;
        try
        {
            bool changed = false;
            if (!preferences.AnalyticsLaunchQueued && analytics.QueueMilestone("loader_first_launch"))
            {
                preferences.AnalyticsLaunchQueued = true;
                changed = true;
            }
            if (!preferences.AnalyticsInstallQueued && File.Exists(Path.Combine(Engine.Root, "unins000.exe")) &&
                analytics.QueueMilestone("loader_installed"))
            {
                preferences.AnalyticsInstallQueued = true;
                changed = true;
            }
            if (changed)
                SavePreferences();
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
        _ = analytics.FlushAsync();
    }

    private async Task CheckUpdateCapabilityAsync()
    {
        try
        {
            signedUpdatesEnabled = await Engine.UpdateAvailableAsync();
            if (signedUpdatesEnabled)
                Render();
        }
        catch (Exception error) when (error is IOException or InvalidOperationException or JsonException or
                                       OperationCanceledException or System.ComponentModel.Win32Exception) { }
    }

    private Task UpdateAsync() => RunOperationAsync(async () =>
    {
        if (!signedUpdatesEnabled)
            return;
        var manifest = new OpenFileDialog { Title = T("Choose signed update manifest"),
            Filter = "Signed update JSON (*.json)|*.json", CheckFileExists = true };
        if (manifest.ShowDialog(this) != true)
            return;
        var installer = new OpenFileDialog { Title = T("Choose Windows update installer"),
            Filter = "Windows installer (*.exe)|*.exe", CheckFileExists = true };
        if (installer.ShowDialog(this) != true)
            return;
        status.Text = T("Verifying Windows update…");
        var current = typeof(MainWindow).Assembly.GetName().Version ??
            throw new InvalidOperationException("Could not read the installed version.");
        var verified = await Engine.VerifyUpdateAsync(manifest.FileName, installer.FileName,
            current.ToString(3), current.Revision);
        if (verified.Text("error") is { Length: > 0 } error)
            throw new InvalidOperationException(error);
        var hash = verified.Text("sha256");
        if (!Regex.IsMatch(hash, @"\A[a-f0-9]{64}\z"))
            throw new InvalidOperationException("The signed update did not verify.");
        var targetVersion = $"{verified.Text("version")} ({verified.Field("build").GetInt32()})";
        if (MessageBox.Show(this, T("Install the verified Zag Loader update?") + "\n" + targetVersion,
            Title, MessageBoxButton.OKCancel, MessageBoxImage.Question, MessageBoxResult.Cancel) != MessageBoxResult.OK)
            return;

        var staging = Path.Combine(UserDirectory, "Updates");
        Directory.CreateDirectory(staging);
        if (File.GetAttributes(staging).HasFlag(FileAttributes.ReparsePoint))
            throw new InvalidOperationException("The update staging folder could not be verified.");
        var staged = Path.Combine(staging, Guid.NewGuid().ToString("N") + ".exe");
        try
        {
            using var source = new FileStream(installer.FileName, FileMode.Open, FileAccess.Read, FileShare.Read);
            if (source.Length is <= 2 or > 512L * 1024L * 1024L)
                throw new InvalidOperationException("The signed update changed before installation.");
            await using (var target = new FileStream(staged, FileMode.CreateNew, FileAccess.Write, FileShare.None))
                await source.CopyToAsync(target);
            using var locked = new FileStream(staged, FileMode.Open, FileAccess.Read, FileShare.Read);
            var digest = await System.Security.Cryptography.SHA256.HashDataAsync(locked);
            if (!digest.SequenceEqual(Convert.FromHexString(hash)))
                throw new InvalidOperationException("The signed update changed before installation.");
            var start = new ProcessStartInfo(staged) { UseShellExecute = false, WorkingDirectory = staging };
            start.ArgumentList.Add("/DIR=" + Path.TrimEndingDirectorySeparator(Engine.Root));
            start.ArgumentList.Add("/CLOSEAPPLICATIONS");
            using var process = Process.Start(start) ?? throw new InvalidOperationException("Could not start the installer.");
        }
        catch
        {
            File.Delete(staged);
            throw;
        }
        busy = false;
        Application.Current.Shutdown();
    });

    private void Settings()
    {
        if (busy)
            return;
        var dialog = new SettingsDialog(this, T, language.Languages, preferences.Language,
                                        preferences.Theme, preferences.Channel, preferences.AnalyticsClient is not null);
        if (dialog.ShowDialog() != true)
            return;
        preferences.Language = dialog.LanguageTag;
        preferences.Theme = dialog.Appearance;
        preferences.Channel = dialog.Channel;
        if (dialog.ShareStatistics && preferences.AnalyticsClient is null)
            preferences.AnalyticsClient = Guid.NewGuid().ToString("N");
        else if (!dialog.ShareStatistics)
        {
            preferences.AnalyticsClient = null;
            preferences.AnalyticsLaunchQueued = false;
            preferences.AnalyticsInstallQueued = false;
        }
        try
        {
            SavePreferences();
            language.Select(preferences.Language);
            ApplyTheme();
            Render();
            ConfigureAnalytics();
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            status.Text = T("Unable to save settings.");
        }
    }

    private void OpenLink(string url)
    {
        try { Process.Start(new ProcessStartInfo(url) { UseShellExecute = true }); }
        catch (Exception error) when (error is InvalidOperationException or System.ComponentModel.Win32Exception)
        { status.Text = T("Could not open the link."); }
    }
}
