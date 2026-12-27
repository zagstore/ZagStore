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

using static ZagLoader.Refraction;

namespace ZagLoader;

public sealed partial class MainWindow : Window
{
    private sealed class Preferences
    {
        public Preferences() { }
        public string Language { get; set; } = "en";
        public string Theme { get; set; } = "System";
        public string Channel { get; set; } = "beta";
        // Zag Store configuration: Standard, or Containers (Personal Team runtime provisioning).
        public bool Containers { get; set; }
        public List<string> Accounts { get; set; } = [];
        public string? Active { get; set; }
        public Dictionary<string, string> PendingSetup { get; set; } = new(StringComparer.OrdinalIgnoreCase);
        // No identifier until the user agrees to share usage statistics.
        public string? AnalyticsClient { get; set; }
        public string? AnalyticsConsent { get; set; }
        public bool CompletionNotifications { get; set; }
        public bool AnalyticsLaunchQueued { get; set; }
        public bool AnalyticsInstallQueued { get; set; }
        public string? SkippedUpdate { get; set; }
        public string? UpdatedFrom { get; set; }
    }

    private sealed record Device(string Id, string Transport, string Model, string Name,
                                 string Version, bool Trusted, bool DeveloperMode);
    private sealed record Account(string Email, string Team, long? Expires);

    private static string UserDirectory => Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
#if UPDATE_REHEARSAL
        "Zag Loader Update Rehearsal");
#else
        "Zag Loader");
#endif
    private static string PreferencesPath => Path.Combine(UserDirectory, "desktop.json");
    private readonly Localisation language = new();
    private readonly Analytics analytics = new(UserDirectory);
    private readonly DispatcherTimer analyticsTimer = new() { Interval = TimeSpan.FromSeconds(30) };
    private readonly Preferences preferences;
    private readonly DispatcherTimer refresh = new() { Interval = TimeSpan.FromSeconds(12) };
    private List<Device> devices = [];
    private List<Account> accounts = [];
    // Session refreshes: only the newest may change the list.
    private readonly AccountStartup.Generation sessionRefresh = new();
    private readonly TaskCompletionSource sessionsShown = new(TaskCreationOptions.RunContinuationsAsynchronously);
    // Smoke tests never read or write the user's saved settings.
    private readonly bool isolatedPreferences;
    private static PreferencesFile.State preferencesState;
    private static bool preferencesKeepPending;
    /// Installed startup test only (--startup-test): device discovery, the
    /// Apple TV list and the update check wait on this task, which never
    /// completes, to prove that accounts do not depend on them.
    internal static Task? StartupTestGate;
    private Device? selected;
    private bool busy;
    private bool probing;
    private bool installEnabled;
    private bool signedUpdatesEnabled;
    private string? deviceWarning;
    private string? sessionEmail;
    private string? automaticSessionAccount;
    private readonly AuthTimeline authTimeline = new();
    private Button addAccountCommand = null!;
    private Func<JsonElement, Task<string?>>? smokePrompt;
    // Installed smoke test only: answers the recovery offer (true = set up)
    // after the sheet has loaded, and observes the end of a recovery.
    private Func<bool>? smokeRecoveryChoice;
    private Action? smokeRecoveryFinished;
    // The Apple ID for which the engine signalled that a new authentication
    // device may help (-29004 with a saved device), and those already offered.
    private string? recoveryAccount;
    private readonly HashSet<string> recoveryOffered = new(StringComparer.OrdinalIgnoreCase);
    // Apple IDs the engine found eligible for a new authentication device in
    // this app session; offered from the notice and menu until resolved.
    private readonly HashSet<string> recoveryEligible = new(StringComparer.OrdinalIgnoreCase);
    private readonly RecoveryLog recoveryLog = new();
    private string diagnosticText = "";
    private Button copyDiagnostics = null!;
    private string search = "";
    private bool capturing;
    private bool newAccount;
    private ListBox deviceList = null!;
    private ListBox accountList = null!;
    private StackPanel accountActions = null!;
    private TextBlock status = null!;
    private TextBlock progressLabel = null!;
    private ProgressBar progress = null!;
    private Button browse = null!;
    private Button official = null!;
    private Button localZagStore = null!;
    private ZagSwitch containersOption = null!;
    private TextBlock containersNote = null!;
    private FrameworkElement containersPanel = null!;
    // Configuration of the local Zag Store IPA being installed (true = Containers), or null.
    private bool? detectedContainers;
    private Button? pair;
    private Button? resume, findRescue;
    private bool advancedExpanded, rescueExpanded;
    private string? rescueDeviceId, rescueTeam;
    private TextBlock? rescueSummary;
    private BitmapImage artwork = null!;

    public MainWindow() : this(false) { }

    internal MainWindow(bool smoke)
    {
        Engine.AuthHistoryPath = AuthHistoryPath;
        preferences = smoke ? new() : LoadPreferences();
        isolatedPreferences = smoke;
        // Remembered Apple IDs are shown from the first frame; sessions follow.
        accounts = ToAccounts(AccountStartup.Remembered(preferences.Accounts));
        language.Select(preferences.Language);
        ApplyTheme();
        Title = "Zag Loader";
        Width = Math.Min(1190, SystemParameters.WorkArea.Width);
        Height = Math.Min(800, SystemParameters.WorkArea.Height);
        MinWidth = Math.Min(930,SystemParameters.WorkArea.Width);
        MinHeight = 460;
        WindowStartupLocation = WindowStartupLocation.CenterScreen;
        FontFamily = new FontFamily("Segoe UI Variable, Segoe UI");
        FontSize = 14;
        artwork = new BitmapImage(new Uri("pack://application:,,,/ZagLoader.png"));
        Icon = artwork;
        LoaderWindowAppearance.Install();
        SourceInitialized += (_,_) => LoaderWindowAppearance.Apply(this);
        Activated += (_,_) => RefreshSystemAppearance();
        Closed += (_,_) => NativeCompletionNotifications.Clear();
        Render();
        if (smoke)
            return;
        Loaded += async (_, _) =>
        {
            _ = RefreshTranslationsOnLaunchAsync();
            _ = RefreshChannelCaptionAsync();
            // Independent: no slow, failing or unavailable step delays another.
            var startup = AccountStartup.RunIndependently(new Func<Task>[]
                { RefreshSessionsAsync, CheckUpdateCapabilityAsync, RefreshPairedTvRowsAsync, RefreshDevicesAsync },
                ReportUnexpected);
            refresh.Start();
            ReportPreferencesProblem();
            await startup;
            RequestAnalyticsConsent();
            ConfigureAnalytics();
            analyticsTimer.Start();
        };
        Closing += (_, e) => { if (busy) e.Cancel = true; };
        Closed += (_, _) =>
        {
            translationWindowClosed=true;
            translationApplyTimer?.Stop();
            refresh.Stop();
            analyticsTimer.Stop();
            analytics.Dispose();
        };
        PreviewKeyDown += async (_, e) =>
        {
            if (busy) return;
            var modifiers = System.Windows.Input.Keyboard.Modifiers;
            const System.Windows.Input.ModifierKeys controlShift =
                System.Windows.Input.ModifierKeys.Control | System.Windows.Input.ModifierKeys.Shift;
            if (modifiers == controlShift)
            {
                var command = e.Key switch
                {
                    System.Windows.Input.Key.A => appIdsCommand,
                    System.Windows.Input.Key.C => certificatesCommand,
                    _ => null
                };
                if (command is { IsEnabled: true })
                {
                    e.Handled = true;
                    command.RaiseEvent(new RoutedEventArgs(System.Windows.Controls.Primitives.ButtonBase.ClickEvent));
                }
                return;
            }
            if (modifiers != System.Windows.Input.ModifierKeys.Control) return;
            switch (e.Key)
            {
                case System.Windows.Input.Key.P when pair is { IsEnabled: true }:
                    e.Handled = true; pair.RaiseEvent(new RoutedEventArgs(System.Windows.Controls.Primitives.ButtonBase.ClickEvent)); break;
                case System.Windows.Input.Key.F when deviceFilter is not null:
                    e.Handled = true; deviceFilter.Visibility = Visibility.Visible; deviceFilter.Focus(); break;
                case System.Windows.Input.Key.R: e.Handled = true; await RefreshDevicesAsync(); break;
                case System.Windows.Input.Key.O: e.Handled = true; await BrowseAsync(); break;
                case System.Windows.Input.Key.OemComma: e.Handled = true; Settings(); break;
            }
        };
        refresh.Tick += async (_, _) => { if (!busy) _ = RefreshChannelCaptionAsync(); await RefreshPairedTvRowsAsync(); await RefreshDevicesAsync(); };
        analyticsTimer.Tick += async (_, _) => await analytics.FlushAsync();
    }

    // ZAG_TRANSLATION_COLD_START_121_20261215: independent from signing and native helpers.
    private bool translationLaunchChecked, translationWindowClosed;
    private JsonElement? pendingTranslationSnapshot;
    private DispatcherTimer? translationApplyTimer;

    private async Task RefreshTranslationsOnLaunchAsync()
    {
        if (translationLaunchChecked || capturing) return;
        translationLaunchChecked=true;
#if UPDATE_REHEARSAL
        // Update rehearsals must never touch the production user translation store.
        return;
#else
        // Local verified cache first. A cache failure must not skip the network check.
        foreach (bool check in new[] { false, true })
        {
            if (translationWindowClosed) break;
            try { QueueTranslationSnapshot(await Engine.TranslationCataloguesAsync(check)); }
            catch (Exception error) when (error is IOException or InvalidOperationException or JsonException or
                OperationCanceledException or UnauthorizedAccessException or System.ComponentModel.Win32Exception)
            { System.Diagnostics.Debug.WriteLine("Zag Loader translation check unavailable."); }
        }
#endif
    }

    private void QueueTranslationSnapshot(JsonElement snapshot)
    {
        if (translationWindowClosed || !snapshot.Flag("ok")) return;
        // A failed network check can still return the verified cache, never erase a good in-memory snapshot.
        if (snapshot.Text("error").Length != 0 && snapshot.Field("sequence").TryGetInt64(out long seq) && seq == 0)
            return;
        pendingTranslationSnapshot=snapshot;
        translationApplyTimer ??= new DispatcherTimer { Interval=TimeSpan.FromMilliseconds(350) };
        translationApplyTimer.Stop();
        translationApplyTimer.Tick -= ApplyPendingTranslations;
        translationApplyTimer.Tick += ApplyPendingTranslations;
        translationApplyTimer.Start();
        ApplyPendingTranslations(null,EventArgs.Empty);
    }

    private void ApplyPendingTranslations(object? sender, EventArgs e)
    {
        if (translationWindowClosed) { translationApplyTimer?.Stop(); return; }
        if (busy || probing || OwnedWindows.Cast<Window>().Any(w => w.IsVisible) ||
            (languageSelector?.ContextMenu?.IsOpen ?? false) || !IsLoaded) return;
        translationApplyTimer?.Stop();
        if (pendingTranslationSnapshot is not { } snapshot) return;
        pendingTranslationSnapshot=null;
        try
        {
            if (!language.ReplaceVerifiedCatalogues(snapshot)) return;
            // Keep the selected language, device, account and channel. Render() is the same
            // established path already used for user-initiated language changes.
            language.Select(preferences.Language);
            Render();
        }
        catch (Exception error) when (error is InvalidOperationException or JsonException or IOException or UnauthorizedAccessException)
        { System.Diagnostics.Debug.WriteLine("Zag Loader could not refresh translated labels."); }
    }

    internal string Translate(string phrase) => T(phrase);
    private string T(string phrase) => language.Get(phrase);

    private static Preferences LoadPreferences()
    {
        var (state, saved) = PreferencesFile.Read<Preferences>(PreferencesPath, value => value.Accounts is not null);
        preferencesState = state;
        preferencesKeepPending = state == PreferencesFile.State.Unreadable;
        if (saved is null)
            return new();
        try
        {
            saved.Accounts = saved.Accounts.Where(ValidEmail).Distinct(StringComparer.OrdinalIgnoreCase).Take(32).ToList();
            if (!saved.Accounts.Contains(saved.Active ?? "", StringComparer.OrdinalIgnoreCase))
                saved.Active = saved.Accounts.FirstOrDefault();
            if (saved.Channel is not ("stable" or "beta" or "nightly"))
                saved.Channel = "beta";
            saved.PendingSetup = (saved.PendingSetup ?? []).Where(entry =>
                ValidDeviceId(entry.Key) && Regex.IsMatch(entry.Value, @"\A[A-Z0-9]{10}\z"))
                .Take(32).ToDictionary(entry => entry.Key.ToLowerInvariant(), entry => entry.Value);
            saved.AnalyticsConsent = Analytics.NormaliseConsent(saved.AnalyticsConsent);
            saved.AnalyticsClient = Analytics.ConsentedClient(saved.AnalyticsConsent, saved.AnalyticsClient);
            if (saved.AnalyticsClient is null)
            {
                saved.AnalyticsLaunchQueued = false;
                saved.AnalyticsInstallQueued = false;
            }
            return saved;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or JsonException)
        {
            return new();
        }
    }

    internal static bool ValidEmail(string email) =>
        email is { Length: > 2 and <= 320 } && email.IndexOf('@') > 0 &&
        email.IndexOf('@') == email.LastIndexOf('@') && email[^1] != '@' &&
        email.All(c => c > ' ' && c < 127);

    private void SavePreferences()
    {
        if (capturing || isolatedPreferences) return;
        if (preferencesState == PreferencesFile.State.Unavailable)
            throw new IOException("Saved settings could not be opened at launch; they are not overwritten.");
        if (preferencesKeepPending)
        {
            // Keep the unreadable file under a new name before saving over its path.
            PreferencesFile.SetAside(PreferencesPath, DateTimeOffset.Now);
            preferencesKeepPending = false;
        }
        PreferencesFile.WriteAtomic(PreferencesPath, JsonSerializer.Serialize(preferences));
    }

    private void ApplyTheme()
    {
        bool dark = preferences.Theme == "Dark" || (preferences.Theme == "System" &&
            Registry.GetValue(@"HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize",
                              "AppsUseLightTheme", 1) is 0);
        var resources = Application.Current.Resources;
        void BrushFor(string key, string light, string night) =>
            resources[key] = new SolidColorBrush((Color)ColorConverter.ConvertFromString(dark ? night : light));
        night = dark;
        BrushFor("Subtle","#1A1E305A","#1AA0B4FF");
        BrushFor("SheetBorder","#2E1E305A","#33A0B4FF");
        BrushFor("Elevated","#FFFFFF","#0D1020");
        BrushFor("Tertiary","#5D6782","#8A92AA");
        BrushFor("Dialog","#F7F9FD","#05060C");
        BrushFor("CanvasColor", "#F7F9FD", "#0A1020");
        BrushFor("Surface", "#FFFFFF", "#141E33");
        BrushFor("Panel", "#F5F7FB", "#111A2C");
        BrushFor("TileSurface", "#FFFFFF", "#1C2940");
        BrushFor("Edge", "#DCDCDE", "#29374E");
        BrushFor("Ink", "#1D1D1F", "#E8EDF5");
        BrushFor("Title", "#1D1D1F", "#FFFFFF");
        BrushFor("Muted", "#77787C", "#A6B5D2");
        BrushFor("Secondary", "#4A5670", "#A9B0C6");
        BrushFor("Accent", "#2F4FD6", "#8EA3FF");
        BrushFor("Attention", "#946000", "#F0B85C");
        BrushFor("Ghost", "#8CFFFFFF", "#08FFFFFF");
        BrushFor("DisclosureHoverBrush", "#122F4FD6", "#128EA3FF");
        BrushFor("Live", "#28CD41", "#32D74B");
        BrushFor("Danger", "#C42B36", "#FF6B6B");
        // ZagSwitch: the website's --bg-sunken, --border-strong, --text-primary and --focus-ring.
        BrushFor("SwitchTrack", "#EEF2F9", "#03040A");
        BrushFor("SwitchEdge", "#2E1E305A", "#33A0B4FF");
        BrushFor("SwitchLabel", "#0F1729", "#F3F5FB");
        BrushFor("FocusRing", "#3A5CE8", "#8EA3FF");
        Background = (Brush)resources["CanvasColor"];
        Foreground = (Brush)resources["Ink"];
        LoaderWindowAppearance.Set(dark);
    }


    // ZAG_WINDOWS_UI_PARITY_V3: persistent, deduplicated notice cards.
    private enum DesktopNoticeKind { Information, Success, Warning, Error }
    private sealed record DesktopNotice(string Id, DesktopNoticeKind Kind, string Message, Action? Action = null, string? ActionTitle = null,
                                        Action? Secondary = null, string? SecondaryTitle = null);
    private readonly Dictionary<string,DesktopNotice> desktopNotices = new();
    private readonly Dictionary<string,string> dismissedNotices = new();
    private StackPanel? desktopNoticeStack;
    private void PostDesktopNotice(string id, DesktopNoticeKind kind, string message, Action? action = null, string? actionTitle = null,
                                   Action? secondary = null, string? secondaryTitle = null)
    {
        if (string.IsNullOrWhiteSpace(message)) return;
        if (dismissedNotices.TryGetValue(id,out var dismissed) && dismissed == message) return;
        dismissedNotices.Remove(id);
        if (desktopNotices.TryGetValue(id,out var old) && old.Kind == kind && old.Message == message &&
            old.SecondaryTitle == secondaryTitle) return;
        desktopNotices[id] = new DesktopNotice(id,kind,message,action,actionTitle,secondary,secondaryTitle);
        RenderDesktopNotices();
    }
    private void ClearDesktopNotice(string id)
    {
        dismissedNotices.Remove(id);
        if (desktopNotices.Remove(id)) RenderDesktopNotices();
    }
    private void RenderDesktopNotices()
    {
        if (desktopNoticeStack is null) return;
        desktopNoticeStack.Children.Clear();
        desktopNoticeStack.Visibility = desktopNotices.Count == 0 ? Visibility.Collapsed : Visibility.Visible;
        foreach (var entry in desktopNotices.Values)
        {
            string color = entry.Kind switch { DesktopNoticeKind.Success => "Live", DesktopNoticeKind.Warning => "Attention",
                DesktopNoticeKind.Error => "Danger", _ => "Accent" };
            // Use the same semantic palette as the existing WPF controls.
            Brush ink = entry.Kind == DesktopNoticeKind.Error ? new SolidColorBrush(Color.FromRgb(220,65,79)) : Paint(color);
            var card = new DockPanel { LastChildFill = true };
            var close = new RefractionButton { Content = "×", Cursor = System.Windows.Input.Cursors.Hand, Width = 28, Height = 28,
                MinHeight = 0, Padding = new Thickness(0), Style = (Style)FindResource("Plain"),
                ToolTip = T("Dismiss"), VerticalAlignment = VerticalAlignment.Top };
            close.Click += (_,_) => { dismissedNotices[entry.Id] = entry.Message; desktopNotices.Remove(entry.Id); RenderDesktopNotices(); };
            Docked(card,close,Dock.Right);
            var glyph = Symbol(entry.Kind switch { DesktopNoticeKind.Success => "checkcircle", DesktopNoticeKind.Warning => "warning",
                DesktopNoticeKind.Error => "alert", _ => "info" },20,entry.Kind == DesktopNoticeKind.Error ? "Attention" : color);
            glyph.VerticalAlignment = VerticalAlignment.Top; glyph.Margin = new Thickness(0,2,10,0);
            Docked(card,glyph,Dock.Left);
            var content = new StackPanel();
            var title = Label(T(entry.Kind switch { DesktopNoticeKind.Success => "Completed", DesktopNoticeKind.Warning => "Attention required",
                DesktopNoticeKind.Error => "Operation failed", _ => "Notice" }),13,"Ink",true);
            title.Foreground = ink; content.Children.Add(title);
            var message = Label(entry.Message,12,"Muted"); message.Margin = new Thickness(0,3,0,0); content.Children.Add(message);
            var actions = new WrapPanel { Margin = new Thickness(0,5,0,0) };
            foreach (var (run, label) in new[] { (entry.Secondary, entry.SecondaryTitle), (entry.Action, entry.ActionTitle) })
            {
                if (run is null || label is null) continue;
                var action = Action(label,(_,_) => run(),"Plain");
                action.Foreground = ink; action.Cursor = System.Windows.Input.Cursors.Hand; action.HorizontalAlignment = HorizontalAlignment.Left;
                action.Margin = new Thickness(0,0,12,0); actions.Children.Add(action);
            }
            if (actions.Children.Count > 0) content.Children.Add(actions);
            card.Children.Add(content);
            desktopNoticeStack.Children.Add(new Border { Background = Paint("Surface"), BorderBrush = ink,
                BorderThickness = new Thickness(1), CornerRadius = new CornerRadius(18), Padding = new Thickness(12),
                Margin = new Thickness(0,0,0,8), Child = card });
        }
        desktopNoticeStack.Visibility = desktopNoticeStack.Children.Count == 0 ? Visibility.Collapsed : Visibility.Visible;
    }
    private void FinishDesktopOperation(string priorStatus, bool failed, string? recoveryEmail = null)
    {
        if (capturing || status is null) return;
        string message = status.Text;
        if (message.Length == 0 || message == T("Ready") || (!failed && message == priorStatus)) return;
        var kind = failed ? DesktopNoticeKind.Error :
            message.StartsWith(T("Signing Setup incomplete"),StringComparison.CurrentCulture) ||
            message == T("Installed over Wi-Fi. Connect through USB to resume Signing Setup.") ||
            message == T("Installed. Signing Setup has not been verified.") ||
            diagnosticText.Contains("Signing Setup incomplete",StringComparison.Ordinal) ||
            message.Contains(T("cancelled"),StringComparison.CurrentCultureIgnoreCase) ||
            message == T(AdiRecovery.Recent) || message == T(AdiRecovery.Limit) ? DesktopNoticeKind.Warning :
            message == T("Installation complete") || message == T("Signing Setup complete") ||
            message.StartsWith(T("Apple TV connection verified"),StringComparison.CurrentCulture) ||
            message.StartsWith(T("Wi-Fi debugging enabled"),StringComparison.CurrentCulture) ? DesktopNoticeKind.Success : DesktopNoticeKind.Information;
        dismissedNotices.Remove("operation-result"); // each explicit operation gets its own result
        // Failures use the original red link below the main pill, not a duplicate
        // plain button in the notice. Non-fatal warnings may still copy details.
        Action? retry = kind == DesktopNoticeKind.Warning && (diagnosticText.Length > 0 || !recoveryLog.IsEmpty)
            ? () => { try { Clipboard.SetText(DiagnosticsReport()); } catch (System.Runtime.InteropServices.COMException) { } } : null;
        // Persistent on the error notice: independent of the list and of a dismissed modal.
        Action? recover = recoveryEmail is { } eligible ? () => { if (!busy) _ = OfferAdiRecoveryAsync(eligible, AdiRecovery.Source.Notice); } : null;
        PostDesktopNotice("operation-result",kind,message,retry,retry is null ? null : "Copy Diagnostics",
                          recover, recover is null ? null : AdiRecovery.Action);
        // Never include Apple IDs, PINs, device identifiers or raw helper errors in an OS notification.
        if (preferences.CompletionNotifications && kind != DesktopNoticeKind.Information &&
            !Application.Current.Windows.OfType<Window>().Any(w => w.IsActive))
        {
            string notification = kind == DesktopNoticeKind.Success ? "Your operation has completed." :
                kind == DesktopNoticeKind.Warning ? "Your operation needs attention. Open Zag Loader for details." :
                "Your operation did not complete. Open Zag Loader for details.";
            try { NativeCompletionNotifications.Show(this,T("Zag Loader"),T(notification),kind != DesktopNoticeKind.Success); }
            catch (Exception e) when (e is InvalidOperationException or System.ComponentModel.Win32Exception or System.Runtime.InteropServices.ExternalException) { }
        }
    }

    private sealed class NoticeVisibility(string ready) : System.Windows.Data.IValueConverter
    {
        public object Convert(object value,Type type,object parameter,System.Globalization.CultureInfo culture) =>
            value is string text && text.Length > 0 && text != ready ? Visibility.Visible : Visibility.Collapsed;
        public object ConvertBack(object value,Type type,object parameter,System.Globalization.CultureInfo culture) =>
            throw new NotSupportedException();
    }

    private Button languageSelector = null!;
    private bool night;
    private StackPanel channels = null!;
    private TextBlock deviceCount = null!;
    private TextBlock updateStatus = null!;
    private System.Windows.Shapes.Ellipse deviceDot = null!;
    private Button? appIdsCommand, certificatesCommand;
    private TextBox? deviceFilter;
    private TextBlock accountCount = null!;
    private static TextBlock Label(string text, double size = 14, string color = "Ink", bool bold = false) =>
        new() { Text = text, FontSize = size, Foreground = Paint(color), TextWrapping = TextWrapping.Wrap,
            VerticalAlignment = VerticalAlignment.Center, FontWeight = bold ? FontWeights.SemiBold : FontWeights.Normal };

    private Button Action(string label, RoutedEventHandler click, string style = "RefractionButton")
    {
        var button = new RefractionButton { Content = T(label), Style = (Style)FindResource(style) };
        AutomationProperties.SetName(button,T(label));
        button.Click += click;
        return button;
    }

    private static void Docked(DockPanel host, FrameworkElement child, Dock dock)
    {
        DockPanel.SetDock(child,dock);
        host.Children.Add(child);
    }

    private Button Glyph(string name, string title, RoutedEventHandler click)
    {
        var b = Action(title,click,"Plain");
        b.Content = Symbol(name);
        b.ToolTip = T(title);
        b.Width = b.Height = 32;
        return b;
    }

    // ZAG_LOADER_HEADER_PARITY_121: use the existing persistent appearance setting.
    private FrameworkElement? headerAppearance;
    private bool updatingAppearance;
    private bool SystemPrefersDark() => Registry.GetValue(
        @"HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize",
        "AppsUseLightTheme", 1) is 0;

    private void RefreshSystemAppearance()
    {
        if (updatingAppearance || busy || probing || !IsActive || preferences.Theme != "System" || night == SystemPrefersDark()) return;
        updatingAppearance = true;
        try { ApplyTheme(); Render(); }
        finally { updatingAppearance = false; }
    }

    private void ChangeHeaderAppearance(string theme)
    {
        if (busy || updatingAppearance || preferences.Theme == theme) return;
        if (theme is not ("Light" or "Dark" or "System")) return;
        var old = preferences.Theme;
        updatingAppearance = true;
        try
        {
            preferences.Theme = theme;
            SavePreferences();
            ApplyTheme(); Render();
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            preferences.Theme = old; ApplyTheme(); Render();
            status.Text = T("Unable to save settings.");
        }
        finally { updatingAppearance = false; }
    }

    // ZAG_WEBSITE_THEME_PARITY_121: production .appearance geometry and tokens.
    private int? websiteAppearanceIndex;
    private static Color WebsiteAppearanceColor(string hex) => (Color)ColorConverter.ConvertFromString(hex);
    private static SolidColorBrush WebsiteAppearanceBrush(string hex) => new(WebsiteAppearanceColor(hex));

    private static FrameworkElement WebsiteAppearanceGlyph(string icon, Brush ink)
    {
        var canvas = new Canvas { Width = 20, Height = 20, IsHitTestVisible = false };
        void Circle(double x, double y, double radius)
        {
            var circle = new System.Windows.Shapes.Ellipse { Width = radius*2+1.5, Height = radius*2+1.5,
                Stroke = ink, StrokeThickness = 1.5 };
            Canvas.SetLeft(circle,x-radius-.75); Canvas.SetTop(circle,y-radius-.75); canvas.Children.Add(circle);
        }
        void Shape(string data, bool fill = false, bool roundedCaps = false)
        {
            var shape = new System.Windows.Shapes.Path { Data = Geometry.Parse(data),
                Fill = fill ? ink : null, Stroke = fill ? null : ink, StrokeThickness = 1.5,
                StrokeLineJoin = PenLineJoin.Round,
                StrokeStartLineCap = roundedCaps ? PenLineCap.Round : PenLineCap.Flat,
                StrokeEndLineCap = roundedCaps ? PenLineCap.Round : PenLineCap.Flat,
                Stretch = Stretch.None };
            canvas.Children.Add(shape);
        }
        if (icon == "auto")
        {
            Circle(10,10,6.25);
            Shape("M10,3.75 A6.25,6.25 0 0 1 10,16.25 Z",true);
        }
        else if (icon == "sun")
        {
            Circle(10,10,3.4);
            Shape("M10,2.2 V4.1 M10,15.9 V17.8 M2.2,10 H4.1 M15.9,10 H17.8 M4.5,4.5 L5.8,5.8 M14.2,14.2 L15.5,15.5 M4.5,15.5 L5.8,14.2 M14.2,5.8 L15.5,4.5",roundedCaps:true);
        }
        else Shape("M16.2,12.4 A6.6,6.6 0 0 1 7.6,3.8 A6.6,6.6 0 1 0 16.2,12.4 Z");
        return new Viewbox { Child = canvas, Width = 16, Height = 16, Stretch = Stretch.Uniform,
            HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center,
            IsHitTestVisible = false };
    }

    private FrameworkElement AppearanceSwitcher()
    {
        var values = new[] { ("System", "Automatic", "auto"), ("Light", "Light", "sun"), ("Dark", "Dark", "moon") };
        int index = Math.Max(0,Array.FindIndex(values,v => v.Item1 == preferences.Theme));
        int previous = websiteAppearanceIndex ?? index;
        websiteAppearanceIndex = index;
        // CSS rgba tokens; alpha rounded only to the native 8-bit brush channel.
        var primary = WebsiteAppearanceColor(night ? "#F3F5FB" : "#0F1729");
        var tertiary = WebsiteAppearanceColor(night ? "#8A92AA" : "#5D6782");
        var focus = WebsiteAppearanceBrush(night ? "#8EA3FF" : "#3A5CE8");
        var rail = new Grid { Width = 90, Height = 30 };
        var selection = new Grid { Width = 30, Height = 30, HorizontalAlignment = HorizontalAlignment.Left,
            IsHitTestVisible = false };
        var fill = WebsiteAppearanceBrush(night ? "#0D1020" : "#FFFFFF");
        Border Face() => new() { Background = fill, CornerRadius = new CornerRadius(15) };
        if (!night)
        {
            // CSS elevation-1: 0 1px 2px / 0 4px 14px. Native blur kernels differ.
            var close = Face(); close.Effect = new System.Windows.Media.Effects.DropShadowEffect {
                Color = WebsiteAppearanceColor("#162246"), Opacity = .06, BlurRadius = 2, ShadowDepth = 1, Direction = 270 };
            var far = Face(); far.Effect = new System.Windows.Media.Effects.DropShadowEffect {
                Color = WebsiteAppearanceColor("#162246"), Opacity = .05, BlurRadius = 14, ShadowDepth = 4, Direction = 270 };
            selection.Children.Add(far); selection.Children.Add(close);
        }
        selection.Children.Add(Face());
        if (night)
        {
            selection.Children.Add(new Border { CornerRadius = new CornerRadius(16), Margin = new Thickness(-1),
                BorderThickness = new Thickness(1), BorderBrush = WebsiteAppearanceBrush("#1296AAFF") });
            var inset = new LinearGradientBrush(WebsiteAppearanceColor("#0FFFFFFF"),Colors.Transparent,90);
            selection.Children.Add(new Border { CornerRadius = new CornerRadius(15), BorderThickness = new Thickness(1), BorderBrush = inset });
        }
        var rim = new LinearGradientBrush { StartPoint = new Point(0,.5), EndPoint = new Point(1,.5), Opacity = night ? .8 : .3 };
        rim.GradientStops.Add(new GradientStop(WebsiteAppearanceColor("#13D5ED"),0));
        rim.GradientStops.Add(new GradientStop(WebsiteAppearanceColor("#4777F8"),.5));
        rim.GradientStops.Add(new GradientStop(WebsiteAppearanceColor("#BC44E5"),1));
        selection.Children.Add(new Border { CornerRadius = new CornerRadius(15), BorderThickness = new Thickness(1), BorderBrush = rim });
        var movement = new TranslateTransform(index*30,0);
        selection.RenderTransform = movement;
        rail.Children.Add(selection);
        if (previous != index && SystemParameters.ClientAreaAnimation)
        {
            var motion = new System.Windows.Media.Animation.DoubleAnimationUsingKeyFrames {
                Duration = TimeSpan.FromMilliseconds(520), FillBehavior = System.Windows.Media.Animation.FillBehavior.Stop };
            motion.KeyFrames.Add(new System.Windows.Media.Animation.DiscreteDoubleKeyFrame(previous*30,
                System.Windows.Media.Animation.KeyTime.FromTimeSpan(TimeSpan.Zero)));
            motion.KeyFrames.Add(new System.Windows.Media.Animation.SplineDoubleKeyFrame(index*30,
                System.Windows.Media.Animation.KeyTime.FromTimeSpan(TimeSpan.FromMilliseconds(520)),
                new System.Windows.Media.Animation.KeySpline(.16,1,.3,1)));
            movement.BeginAnimation(TranslateTransform.XProperty,motion);
        }

        // Local template avoids the generic RefractionButton tint and pressed scaling.
        var face = new FrameworkElementFactory(typeof(Border));
        face.SetValue(Border.BackgroundProperty,Brushes.Transparent);
        var presenter = new FrameworkElementFactory(typeof(ContentPresenter));
        presenter.SetValue(FrameworkElement.HorizontalAlignmentProperty,HorizontalAlignment.Center);
        presenter.SetValue(FrameworkElement.VerticalAlignmentProperty,VerticalAlignment.Center);
        face.AppendChild(presenter);
        var buttonTemplate = new ControlTemplate(typeof(Button)) { VisualTree = face };
        var outline = new FrameworkElementFactory(typeof(Border));
        outline.SetValue(Border.CornerRadiusProperty,new CornerRadius(19));
        outline.SetValue(Border.BorderThicknessProperty,new Thickness(2));
        outline.SetValue(Border.BorderBrushProperty,focus);
        outline.SetValue(FrameworkElement.MarginProperty,new Thickness(-4));
        var focusTemplate = new ControlTemplate { VisualTree = outline };
        var focusStyle = new Style(typeof(Control));
        focusStyle.Setters.Add(new Setter(Control.TemplateProperty,focusTemplate));
        var options = new System.Windows.Controls.Primitives.UniformGrid { Columns = 3 };
        foreach (var (theme,label,icon) in values)
        {
            bool current = preferences.Theme == theme;
            var ink = new SolidColorBrush(current ? primary : tertiary);
            var button = new Button { Template = buttonTemplate, FocusVisualStyle = focusStyle,
                Width = 30, Height = 30, MinHeight = 0, MinWidth = 0, Padding = new Thickness(0),
                Margin = new Thickness(0), BorderThickness = new Thickness(0), Background = Brushes.Transparent,
                Cursor = System.Windows.Input.Cursors.Hand, Content = WebsiteAppearanceGlyph(icon,ink), ToolTip = T(label) };
            void Highlight(bool hovering)
            {
                var color = current || hovering ? primary : tertiary;
                var from = ink.Color;
                ink.BeginAnimation(SolidColorBrush.ColorProperty,null); ink.Color = color;
                if (!SystemParameters.ClientAreaAnimation || from == color) return;
                var anim = new System.Windows.Media.Animation.ColorAnimationUsingKeyFrames {
                    Duration = TimeSpan.FromMilliseconds(380), FillBehavior = System.Windows.Media.Animation.FillBehavior.Stop };
                anim.KeyFrames.Add(new System.Windows.Media.Animation.DiscreteColorKeyFrame(from,
                    System.Windows.Media.Animation.KeyTime.FromTimeSpan(TimeSpan.Zero)));
                anim.KeyFrames.Add(new System.Windows.Media.Animation.SplineColorKeyFrame(color,
                    System.Windows.Media.Animation.KeyTime.FromTimeSpan(TimeSpan.FromMilliseconds(380)),
                    new System.Windows.Media.Animation.KeySpline(.25,1,.5,1)));
                ink.BeginAnimation(SolidColorBrush.ColorProperty,anim);
            }
            button.MouseEnter += (_,_) => Highlight(true);
            button.MouseLeave += (_,_) => Highlight(false);
            button.Click += (_,_) => ChangeHeaderAppearance(theme);
            AutomationProperties.SetName(button,T(label));
            AutomationProperties.SetItemStatus(button,current ? T("Selected") : "");
            options.Children.Add(button);
        }
        rail.Children.Add(options);
        var shell = new Border { Child = rail, CornerRadius = new CornerRadius(19), Width = 98, Height = 38,
            BorderBrush = WebsiteAppearanceBrush(night ? "#1AA0B4FF" : "#1A1E305A"), BorderThickness = new Thickness(1),
            Background = WebsiteAppearanceBrush(night ? "#8F121628" : "#9EFFFFFF"), Padding = new Thickness(3),
            VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0,0,16,0), IsEnabled = !busy };
        AutomationProperties.SetName(shell,T("Appearance"));
        headerAppearance = shell;
        return shell;
    }

    private FrameworkElement Header()
    {
        var header = new DockPanel { MinHeight = 64 };
        var brandArtwork = new Image { Width = 64, Height = 64, Margin = new Thickness(0,0,12,0),
            Source = new BitmapImage(new Uri("pack://application:,,,/" + (night ? "BrandDark" : "Brand") + ".png")),
            Stretch = System.Windows.Media.Stretch.Uniform,
            SnapsToDevicePixels = true, UseLayoutRounding = true,
            Tag = "ZagBrandArtwork" };
        // ZAG_HEADER_64_PARITY_V2
        brandArtwork.Clip = new RectangleGeometry(new Rect(0,0,64,64),18,18);
        RenderOptions.SetBitmapScalingMode(brandArtwork,BitmapScalingMode.HighQuality);
        Docked(header,brandArtwork,Dock.Left);
        var selector = languageSelector = Sheets.Languages(language.Languages,preferences.Language,T("Language"),tag =>
        {
            if (busy) return;
            var previous = preferences.Language;
            preferences.Language = tag;
            try { SavePreferences(); language.Select(tag); Render(); }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException)
            {
                preferences.Language = previous;
                language.Select(previous);
                Render();
                status.Text = T("Unable to save settings.");
            }
        });
        // A centred WPF element moves by half its asymmetric margin.
        // Match the Mac title alignment guide (+4) without changing row height.
        selector.Margin = new Thickness(16,0,0,0);
        // ZAG_SHARED_HEADER_ROW_121_R2: one common 38-point top row.
        var title = Label("Zag Loader",32,"Title",true);
        title.FontWeight = FontWeights.Bold;
        title.TextWrapping = TextWrapping.NoWrap;
        title.VerticalAlignment = VerticalAlignment.Center;
        title.RenderTransform = new TranslateTransform(0,-3); // Optical alignment with language flag.
        selector.VerticalAlignment = VerticalAlignment.Center;
        var titleRow = Line(title,selector);
        titleRow.Height = 38;
        titleRow.VerticalAlignment = VerticalAlignment.Center;
        var donate = Action("Donate",(_,_) => OpenLink("https://zagstore.app/contribute"));
        donate.Background = Paint("Donate");
        var donateLabel = new TextBlock { Text = T("Donate"), FontSize = 14, FontWeight = FontWeights.SemiBold,
            Foreground = Paint("White"), TextWrapping = TextWrapping.NoWrap, VerticalAlignment = VerticalAlignment.Center,
            TextAlignment = TextAlignment.Center, Margin = new Thickness(6,0,0,0), RenderTransform = new TranslateTransform(0,-0.5) };
        var donateContent = new Grid { Height = 38, VerticalAlignment = VerticalAlignment.Center };
        donateContent.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        donateContent.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var heart = Symbol("heart",12,"White"); heart.VerticalAlignment = VerticalAlignment.Center;
        donateContent.Children.Add(heart); Grid.SetColumn(donateLabel,1); donateContent.Children.Add(donateLabel);
        donate.Content = donateContent;
        donate.VerticalContentAlignment = VerticalAlignment.Center;
        donate.HorizontalContentAlignment = HorizontalAlignment.Center;
        donate.Padding = new Thickness(14,0,14,0);
        donate.BorderThickness = new Thickness(0);
        donate.MinHeight = 0;
        donate.Height = 38;
        var version = new Border { Background = Paint("Ghost"), BorderBrush = Paint("Edge"), BorderThickness = new Thickness(1),
            Height = 26, CornerRadius = new CornerRadius(13), Padding = new Thickness(10,0,10,0),
            Margin = new Thickness(0,0,16,0), Child = Label(T("Version")+" "+VersionLabel(CurrentVersion.ToString(3),CurrentVersion.Revision),11,"Secondary",true) };
        // The visible version comes from the same four-part assembly metadata
        // that the project below sets, not from a hard-coded label string.
        var loaderHeaderIdentity = typeof(MainWindow).Assembly.GetName().Version!;
        version.Child = Label(T("Version") + $" {loaderHeaderIdentity.ToString(3)} ({loaderHeaderIdentity.Revision})",11,"Secondary",true);
        version.Height = 24;
        version.CornerRadius = new CornerRadius(12);
        version.Margin = new Thickness(0,2,0,0);
        version.HorizontalAlignment = HorizontalAlignment.Left;
        brandArtwork.VerticalAlignment = VerticalAlignment.Top;
        var badges = Line(AppearanceSwitcher(),donate);
        badges.Height = 38;
        badges.Margin = new Thickness(8,0,0,0);
        badges.VerticalAlignment = VerticalAlignment.Center;
        donate.VerticalAlignment = VerticalAlignment.Center;
        // The sidebar and the header share their top origin in Render's grid.
        // Two rows, not two independently centred stacks. Only the title group
        // scales down at narrow widths; its centre remains on the same axis.
        var headerGrid = new Grid { Height = 64, VerticalAlignment = VerticalAlignment.Top };
        headerGrid.RowDefinitions.Add(new RowDefinition { Height = new GridLength(38) });
        headerGrid.RowDefinitions.Add(new RowDefinition { Height = new GridLength(26) });
        headerGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1,GridUnitType.Star) });
        headerGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var titleHost = new Viewbox { Child = titleRow, StretchDirection = StretchDirection.DownOnly,
            Stretch = Stretch.Uniform, Height = 38, HorizontalAlignment = HorizontalAlignment.Left,
            VerticalAlignment = VerticalAlignment.Center };
        headerGrid.Children.Add(titleHost);
        Grid.SetColumn(badges,1);
        headerGrid.Children.Add(badges);
        Grid.SetRow(version,1);
        headerGrid.Children.Add(version);
        header.Children.Add(headerGrid);
        return header;
    }

    private static void ShowMenu(ContextMenu menu, FrameworkElement target)
    {
        menu.PlacementTarget = target;
        menu.Placement = System.Windows.Controls.Primitives.PlacementMode.Bottom;
        menu.IsOpen = true;
    }

    private FrameworkElement Toolbar()
    {
        var bar = new DockPanel { Margin = new Thickness(17,16,0,12) };
        var reload = Glyph("refresh","Refresh",async (_,_) => await RefreshDevicesAsync());
        reload.Style = (Style)FindResource("RefractionButton");
        reload.Padding = new Thickness(0);
        reload.HorizontalContentAlignment = HorizontalAlignment.Left;
        reload.ClipToBounds = true;
        var refreshText = Label(T("Refresh"),13,"Muted",true);
        refreshText.TextWrapping = TextWrapping.NoWrap;
        refreshText.Margin = new Thickness(6,0,8,0);
        refreshText.Opacity = 0;
        var refreshMark = Symbol("refresh",17,"Muted");
        refreshMark.Margin = new Thickness(7,0,0,0);
        reload.Content = Line(refreshMark,refreshText);
        void RevealRefresh()
        {
            bool expanded = reload.IsMouseOver;
            refreshText.Measure(new Size(double.PositiveInfinity,double.PositiveInfinity));
            double width = expanded ? 32 + refreshText.DesiredSize.Width : 32;
            double previous = reload.ActualWidth > 0 ? reload.ActualWidth : 32;
            double opacity = refreshText.Opacity;
            reload.BeginAnimation(WidthProperty,null);
            refreshText.BeginAnimation(OpacityProperty,null);
            reload.Width = width;
            refreshText.Opacity = expanded ? 1 : 0;
            if (SystemParameters.ClientAreaAnimation)
            {
                reload.BeginAnimation(WidthProperty,new System.Windows.Media.Animation.DoubleAnimation(previous,width,TimeSpan.FromMilliseconds(220))
                    { EasingFunction = new System.Windows.Media.Animation.CubicEase { EasingMode = System.Windows.Media.Animation.EasingMode.EaseOut }, FillBehavior = System.Windows.Media.Animation.FillBehavior.Stop });
                refreshText.BeginAnimation(OpacityProperty,new System.Windows.Media.Animation.DoubleAnimation(opacity,expanded ? 1 : 0,TimeSpan.FromMilliseconds(160))
                    { FillBehavior = System.Windows.Media.Animation.FillBehavior.Stop });
            }
        }
        reload.MouseEnter += (_,_) => RevealRefresh();
        reload.MouseLeave += (_,_) => RevealRefresh();
        Docked(bar,reload,Dock.Left);
        if (Engine.TvAvailable || capturing)
        {
            var tv = Action("Pair Apple TV",async (_,_) => await AppleTvAsync());
            // ZAG_FINAL_TV_PILL_121: same 32-point artwork slot as macOS.
            tv.Content = Line(new Image { Width = 32, Height = 32, Stretch = Stretch.Uniform,
            VerticalAlignment = VerticalAlignment.Center,
            Source = new BitmapImage(new Uri("pack://application:,,,/AppleTVArtwork/PairAppleTV-"+(night ? "dark" : "light")+".png")) },Label(T("Pair Apple TV"),13,"Muted",true));
            tv.Padding = new Thickness(8,0,12,0);
            tv.Height = 32;
            Docked(bar,tv,Dock.Right);
        }
        var filter = new TextBox { Text = search, Width = 180, MinHeight = 32, Padding = new Thickness(10,3,10,3),
            ToolTip = T("Search devices"), Visibility = search.Length == 0 ? Visibility.Collapsed : Visibility.Visible };
        AutomationProperties.SetName(filter,T("Search devices"));
        filter.TextChanged += (_,_) => { search = filter.Text.Trim(); RenderDevices(); };
        filter.LostKeyboardFocus += (_,_) => { if (filter.Text.Length == 0) filter.Visibility = Visibility.Collapsed; };
        // macOS has no search control here; the filter is only reachable with Ctrl+F.
        deviceFilter = filter;
        bar.Children.Add(Line(filter));
        return bar;
    }

    private readonly Dictionary<string,TextBlock> channelCaptions = new();
    private readonly Dictionary<string,(string Text,DateTimeOffset Until,bool Verified)> releaseCaptions = new();
    private readonly HashSet<string> captionRequests = new();

    private void RenderChannelCaption()
    {
        foreach (var (name,caption) in channelCaptions)
        {
            string text = "";
            bool verified = false;
            if (name == preferences.Channel)
            {
                if (releaseCaptions.TryGetValue(name,out var value) && value.Until > DateTimeOffset.UtcNow)
                {
                    text = value.Verified ? value.Text : T(value.Text);
                    verified = value.Verified;
                }
                else text = T("Checking…");
            }
            if (caption.Text != text)
            {
                caption.Text = text;
                if (SystemParameters.ClientAreaAnimation && text.Length > 0)
                    caption.BeginAnimation(OpacityProperty,new System.Windows.Media.Animation.DoubleAnimation(0,1,TimeSpan.FromMilliseconds(220)));
            }
            caption.ToolTip = name != preferences.Channel ? null : T(verified ? "Verified release metadata" : "Signed release metadata is not yet available or could not be verified.");
        }
    }

    private async Task RefreshChannelCaptionAsync()
    {
        if (capturing) return;
        string channel = preferences.Channel;
        RenderChannelCaption();
        if (releaseCaptions.TryGetValue(channel,out var existing) && existing.Until > DateTimeOffset.UtcNow) return;
        if (!captionRequests.Add(channel)) return;
        try
        {
            var reply = await Engine.ReleaseCaptionAsync(channel);
            if (reply.Text("status") == "verified" && reply.Text("caption") is { Length: > 0 and <= 120 } text &&
                DateTimeOffset.TryParse(reply.Text("expires"),out var expires) && expires > DateTimeOffset.UtcNow)
            {
                var refreshAt = DateTimeOffset.UtcNow.AddMinutes(5);
                releaseCaptions[channel] = (text,expires < refreshAt ? expires : refreshAt,true);
            }
            else releaseCaptions[channel] = ("Release unavailable",DateTimeOffset.UtcNow.AddMinutes(1),false);
        }
        catch (Exception error) when (error is IOException or InvalidOperationException or JsonException or
            OperationCanceledException or System.ComponentModel.Win32Exception)
        { releaseCaptions[channel] = ("Release unavailable",DateTimeOffset.UtcNow.AddMinutes(1),false); }
        finally { captionRequests.Remove(channel); RenderChannelCaption(); }
    }

    private FrameworkElement ChannelPicker()
    {
        channels = new StackPanel { Margin = new Thickness(0,28,0,30) };
        var rail = new Grid();
        var selection = new Border { Background = Paint("DeviceSpectrum"), CornerRadius = new CornerRadius(15),
            HorizontalAlignment = HorizontalAlignment.Left, RenderTransform = new TranslateTransform(),
            Effect = new System.Windows.Media.Effects.DropShadowEffect { Color = Color.FromRgb(41,121,255),
                Opacity = .22, BlurRadius = 10, ShadowDepth = 2, Direction = 270 } };
        rail.Children.Add(selection);
        var tabs = new System.Windows.Controls.Primitives.UniformGrid { Columns = 3 };
        string[] names = ["stable","beta","nightly"];
        void Position(bool animate)
        {
            var transform = (TranslateTransform)selection.RenderTransform;
            var index = Array.IndexOf(names,preferences.Channel);
            double width = Math.Max(0,(rail.ActualWidth - 8)/3);
            var x = (width + 4) * index;
            selection.Width = width;
            var old = transform.X;
            transform.BeginAnimation(TranslateTransform.XProperty,null);
            transform.X = x;
            if (animate && SystemParameters.ClientAreaAnimation)
                transform.BeginAnimation(TranslateTransform.XProperty,new System.Windows.Media.Animation.DoubleAnimation(old,x,TimeSpan.FromSeconds(.38)) {
                    EasingFunction = new System.Windows.Media.Animation.BackEase { Amplitude = .35, EasingMode = System.Windows.Media.Animation.EasingMode.EaseOut } });
            foreach (Button b in tabs.Children)
            {
                string key = (string)b.Tag;
                var color = key == preferences.Channel ? "White" : "Muted";
                b.Content = Line(Symbol(key,15,color),Label("  "+T(char.ToUpperInvariant(key[0])+key[1..]),15,color,true));
                AutomationProperties.SetItemStatus(b,key == preferences.Channel ? T("Selected") : "");
            }
        }
        foreach (var name in names)
        {
            var tab = Action(name,(_,_) =>
            {
                if (busy || preferences.Channel == name) return;
                var old = preferences.Channel;
                preferences.Channel = name;
                try { SavePreferences(); Position(true); _ = RefreshChannelCaptionAsync(); }
                catch (Exception error) when (error is IOException or UnauthorizedAccessException)
                { preferences.Channel = old; status.Text = T("Unable to save settings."); }
            },"ChannelTab");
            tab.Tag = name;
            tab.Height = 30;
            tabs.Children.Add(tab);
        }
        rail.Children.Add(tabs);
        rail.SizeChanged += (_,_) => Position(false);
        channels.Children.Add(new Border { CornerRadius = new CornerRadius(18), BorderBrush = Paint("Edge"),
            BorderThickness = new Thickness(1), Background = Paint("Surface"), Padding = new Thickness(3), Child = rail });
        var captionRow = new System.Windows.Controls.Primitives.UniformGrid { Columns = 3, Margin = new Thickness(4,6,4,0) };
        channelCaptions.Clear();
        foreach (var name in names)
        {
            var caption = Label("",12.5,"Blue");
            caption.FontWeight = FontWeights.Thin;
            caption.TextAlignment = TextAlignment.Center;
            caption.TextWrapping = TextWrapping.NoWrap;
            caption.TextTrimming = TextTrimming.CharacterEllipsis;
            caption.Height = 18;
            channelCaptions[name] = caption;
            captionRow.Children.Add(caption);
        }
        channels.Children.Add(captionRow);
        RenderChannelCaption();
        if (IsLoaded && !capturing) _ = RefreshChannelCaptionAsync();
        return channels;
    }

    private FrameworkElement Sidebar()
    {
        var side = new StackPanel { Margin = new Thickness(15) };
        var heading = new DockPanel();
        accountCount = Label("0",13,"Ink",true);
        accountCount.HorizontalAlignment = HorizontalAlignment.Center;
        Docked(heading,new Border { Background = Paint("Edge"), CornerRadius = new CornerRadius(14),
            Width = 28, Height = 28, Child = accountCount },Dock.Right);
        heading.Children.Add(Line(Symbol("applelogo",21,"Ink"),Label("  "+T("Apple IDs"),23,"Ink",true)));
        side.Children.Add(heading);
        var hint = Label(T("Choose an account for your next installation."),14,"Muted");
        hint.Margin = new Thickness(0,14,0,10);
        side.Children.Add(hint);
        accountList = new RefractionList();
        // Scrolls (with the shared scrollbar style) instead of pushing the
        // account controls below it out of reach.
        accountList.MaxHeight = AccountStartup.ListMaxHeight;
        AutomationProperties.SetName(accountList,T("Apple IDs"));
        accountList.SelectionChanged += (_,_) =>
        {
            if (accountList.SelectedItem is not RefractionTile { Tag: Account account }) return;
            preferences.Active = account.Email;
            if (capturing) return;
            try { SavePreferences(); }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException)
            { status.Text = T("Unable to save settings."); }
        };
        side.Children.Add(accountList);
        accountActions = new StackPanel { Margin = new Thickness(0,10,0,0) };
        Button Command(string icon,string title,RoutedEventHandler execute,string? hint = null)
        {
            var b = Action(title,execute);
            b.Background = Brushes.Transparent;
            b.HorizontalContentAlignment = HorizontalAlignment.Stretch;
            b.Padding = new Thickness(12,0,12,0);
            b.MinHeight = 38;
            var line = new Grid();
            var mark = Symbol(icon,15,"Blue");
            mark.HorizontalAlignment = HorizontalAlignment.Left;
            line.Children.Add(mark);
            var text = Label(T(title),14,"Ink",true);
            text.TextAlignment = TextAlignment.Center;
            text.Margin = new Thickness(20,0,20,0);
            line.Children.Add(text);
            if (hint is not null)
            {
                var shortcut = Label(hint,10,"Muted");
                shortcut.HorizontalAlignment = HorizontalAlignment.Right;
                shortcut.VerticalAlignment = VerticalAlignment.Center;
                line.Children.Add(shortcut);
                AutomationProperties.SetAcceleratorKey(b,hint);
            }
            b.Content = line;
            b.Margin = new Thickness(0,0,0,14);
            accountActions.Children.Add(b);
            return b;
        }
        addAccountCommand = Command("plus","Apple ID",async (_,_) => await SignInAsync(true));
        accountActions.Children.Add(new Border { Height = 1, Background = Paint("Edge"), Margin = new Thickness(0,0,0,14) });
        appIdsCommand = Command("appids","Manage App IDs",(_,_) => _ = AppIdsAsync(),"Ctrl+Shift+A");
        pair = Command("pair","Manage Pairing File",async (_,_) => await PairDeviceAsync(),"Ctrl+P");
        pair.ToolTip = T("Pair or recover a USB device");
        certificatesCommand = Command("certificate","Manage Certificates",async (_,_) => await CertificatesAsync(),"Ctrl+Shift+C");
        side.Children.Add(accountActions);
        var note = new DockPanel();
        var personalTeamInfo = Symbol("info",12,"Blue");
        personalTeamInfo.VerticalAlignment = VerticalAlignment.Top;
        personalTeamInfo.Margin = new Thickness(0,1,0,0);
        Docked(note,personalTeamInfo,Dock.Left);
        var caption = Label(T("View your Personal Team’s registered IDs, available slots and expiry dates."),11,"Muted");
        caption.Margin = new Thickness(6,0,0,0);
        caption.VerticalAlignment = VerticalAlignment.Top;
        note.Children.Add(caption);
        side.Children.Add(note);
        return new Border { Background = Paint("Panel"), BorderBrush = Paint("Edge"), BorderThickness = new Thickness(1),
            CornerRadius = new CornerRadius(18), Child = side };
    }

    private FrameworkElement Footer()
    {
        var footer = new Grid { Margin = new Thickness(24,10,24,10), MinHeight = 30 };
        var tools = Line();
        tools.HorizontalAlignment = HorizontalAlignment.Left;
        // Same capsule and status line as the macOS footer.
        var check = new Button { Cursor = System.Windows.Input.Cursors.Hand, Height = 28,
            Padding = new Thickness(11,0,11,0), Background = Brushes.Transparent, BorderThickness = new Thickness(0),
            Content = Line(Symbol("refresh",11,"Blue"), updateButtonLabel = Label("  " + T(updateState == UpdateState.Available
                ? "View Update" : "Check for Updates"),12,"Blue",true)) };
        check.Template = CapsuleTemplate();
        check.Click += async (_,_) => await UpdateAsync();
        AutomationProperties.SetName(check,T("Check for Updates"));
        tools.Children.Add(check);
        updateStatus = Label(T(UpdateText(updateState)),12,"Muted");
        updateStatus.FontWeight = FontWeights.Medium;
        updateStatus.Margin = new Thickness(7,0,0,0);
        updateStatusMark = new ContentControl { Content = UpdateStatusGlyph(), Margin = new Thickness(10,0,0,0), VerticalAlignment = VerticalAlignment.Center };
        tools.Children.Add(updateStatusMark);
        tools.Children.Add(updateStatus);
        footer.Children.Add(tools);
        var social = Line();
        social.HorizontalAlignment = HorizontalAlignment.Center;
        foreach (var (icon,title,url) in new[] {
            ("language","Zag Store website","https://zagstore.app"),
            ("github","Zag Loader on GitHub","https://github.com/zagstore/ZagLoader"),
            ("reddit","Join the Zag Store Reddit Community","https://www.reddit.com/r/ZagStoreApp/"),
            ("discord","Join the Zag Store Discord","https://discord.zagstore.app") })
            social.Children.Add(Glyph(icon,title,(_,_) => OpenLink(url)));
        footer.Children.Add(social);
        deviceCount = Label("",12,"Muted");
        deviceCount.FontWeight = FontWeights.Medium;
        deviceDot = new System.Windows.Shapes.Ellipse { Width = 7, Height = 7, Margin = new Thickness(0,0,7,0),
            VerticalAlignment = VerticalAlignment.Center };
        var deviceStatus = Line(deviceDot,deviceCount);
        deviceStatus.HorizontalAlignment = HorizontalAlignment.Right;
        AutomationProperties.SetHelpText(deviceStatus,T("Status from the most recent local USB and Wi-Fi device discovery."));
        footer.Children.Add(deviceStatus);
        return new Border { BorderBrush = Paint("Edge"), BorderThickness = new Thickness(0,1,0,0), Child = footer };
    }

    private void Render()
    {
        var scene = Atmosphere(night);
        scene.Background = Paint("CanvasColor");
        var shell = new DockPanel();
        Docked(shell,Footer(),Dock.Bottom);
        var body = new StackPanel { Margin = new Thickness(24) };
        var columns = new Grid();
        columns.ColumnDefinitions.Add(new ColumnDefinition());
        columns.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(360) });
        var side = Sidebar();
        Grid.SetColumn(side,1);
        columns.Children.Add(side);
        var main = new DockPanel { Margin = new Thickness(0,0,20,0) };
        Docked(main,Header(),Dock.Top);
        Docked(main,Toolbar(),Dock.Top);
        official = Action("Install Zag Store",async (_,_) => { if (selected?.Transport == "tvos") { if (CanImportTv) await BrowseAsync(); } else if (CanInstall) await InstallAsync(null); },"Seal");
        official.Height = 60;
        official.FontSize = 20;
        var seal = new Grid { Height = 60 };
        seal.Children.Add(official);
        progress = new ProgressBar { Height = 60, Maximum = 100, Visibility = Visibility.Collapsed };
        AutomationProperties.SetName(progress,T("Installation progress"));
        seal.Children.Add(progress);
        progressLabel = Label("",19,"White",true);
        progressLabel.HorizontalAlignment = HorizontalAlignment.Center;
        progressLabel.SetBinding(VisibilityProperty,new System.Windows.Data.Binding("Visibility") { Source = progress });
        seal.Children.Add(progressLabel);
        cancelText = Label(T("Cancel installation"),13,"Blue",true);
        var cancel = new Button { Cursor = System.Windows.Input.Cursors.Hand, HorizontalAlignment = HorizontalAlignment.Center,
            Background = Brushes.Transparent, BorderThickness = new Thickness(0), Margin = new Thickness(0,8,0,0),
            Content = cancelText };
        cancel.Template = new ControlTemplate(typeof(Button)) { VisualTree = new FrameworkElementFactory(typeof(ContentPresenter)) };
        cancel.SetBinding(VisibilityProperty,new System.Windows.Data.Binding("Visibility") { Source = progress });
        cancel.Click += (_,_) =>
        {
            bool continuing = continuationProgress, retrying = developerRetryWaiting;
            if (!Engine.Cancel()) return;
            if (retrying)
            {
                // The engine stops with this process tree: the request is not repeated.
                developerRetryWaiting = false;
                authTimeline.App("developer_retry_cancelled");
                progressLabel.Text = status.Text = T("Cancelling sign-in.");
            }
            else if (continuing)
            {
                // The engine stops with this process tree: no further Apple request.
                authTimeline.App("reauth_continuation_cancelled");
                progressLabel.Text = status.Text = T("Cancelling sign-in.");
            }
            else
                progressLabel.Text = status.Text = T("Cancelling. Certificate requests may require reconciliation.");
        };
        cancelLink = cancel;
        AutomationProperties.SetName(cancel,T("Cancel installation"));
        var sealArea = new StackPanel();
        localZagStore = Action("Local Zag Store",async (_,_) => await BrowseLocalZagStoreAsync());
        localZagStore.HorizontalAlignment = HorizontalAlignment.Left;
        localZagStore.FontSize = 12;
        localZagStore.Height = 28;
        localZagStore.MinHeight = 28;
        localZagStore.Padding = new Thickness(11,0,11,0);
        localZagStore.Background = Brushes.Transparent;
        localZagStore.BorderThickness = new Thickness(0);
        localZagStore.Template = CapsuleTemplate();
        var localLabel = Label(T("Local Zag Store"),12,"Blue",true);
        localLabel.Margin = new Thickness(5,0,0,0);
        localZagStore.Content = Line(Symbol("zagmark",14,"Blue"),localLabel);
        localZagStore.Margin = new Thickness(0,0,0,12);
        localZagStore.ToolTip = T("Install an unpublished Zag Store candidate with full Signing Setup");
        // The website installation-page switch (ZagSwitch), as on macOS.
        var containers = new ZagSwitch { Content = T("Include Zag Containers"), IsChecked = preferences.Containers,
            VerticalAlignment = VerticalAlignment.Center,
            ToolTip = T("When upgrading, choose the configuration already installed so Containers is kept.") };
        AutomationProperties.SetName(containers, T("Include Zag Containers"));
        ToolTipService.SetShowOnDisabled(containers, true);
        containersOption = containers;
        containers.Click += (_,_) =>
        {
            var old = preferences.Containers;
            preferences.Containers = containers.IsChecked == true;
            try { SavePreferences(); }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException)
            { preferences.Containers = old; containers.IsChecked = old; status.Text = T("Unable to save settings."); }
        };
        // Same row as Local Zag Store, right-aligned; the reason or detected configuration below.
        localZagStore.Margin = new Thickness(0);
        localZagStore.VerticalAlignment = VerticalAlignment.Center;
        var optionsRow = new DockPanel { LastChildFill = false };
        DockPanel.SetDock(containers, Dock.Right);
        optionsRow.Children.Add(containers);
        DockPanel.SetDock(localZagStore, Dock.Left);
        optionsRow.Children.Add(localZagStore);
        containersNote = new TextBlock { FontSize = 12, TextAlignment = TextAlignment.Right, TextWrapping = TextWrapping.Wrap,
            HorizontalAlignment = HorizontalAlignment.Right, Margin = new Thickness(0,6,0,0), Visibility = Visibility.Collapsed };
        containersNote.SetResourceReference(TextBlock.ForegroundProperty, "Muted");
        var optionsPanel = new StackPanel { Margin = new Thickness(0,0,0,12) };
        optionsPanel.Children.Add(optionsRow);
        optionsPanel.Children.Add(containersNote);
        containersPanel = optionsPanel;
        sealArea.Children.Add(optionsPanel);
        desktopNoticeStack = new StackPanel { Visibility = Visibility.Collapsed };
        sealArea.Children.Add(desktopNoticeStack);
        RenderDesktopNotices();
        installReadinessCard = CreateInstallReadinessCard();
        sealArea.Children.Add(installReadinessCard);
        sealArea.Children.Add(seal);
        sealArea.Children.Add(cancel);
        copyDiagnostics = new Button { Cursor = System.Windows.Input.Cursors.Hand,
            HorizontalAlignment = HorizontalAlignment.Center, Background = Brushes.Transparent,
            BorderThickness = new Thickness(0), Margin = new Thickness(0,8,0,0),
            Content = Label(T("Copy Diagnostics"),13,"Danger",true), Visibility = Visibility.Collapsed };
        copyDiagnostics.Template = new ControlTemplate(typeof(Button)) { VisualTree = new FrameworkElementFactory(typeof(ContentPresenter)) };
        AutomationProperties.SetName(copyDiagnostics,T("Copy Diagnostics"));
        copyDiagnostics.Click += (_,_) =>
        {
            try { Clipboard.SetText(DiagnosticsReport()); }
            catch (System.Runtime.InteropServices.COMException) { status.Text = T("Clipboard unavailable"); }
        };
        sealArea.Children.Add(copyDiagnostics);
        Docked(main,sealArea,Dock.Bottom);
        Docked(main,ChannelPicker(),Dock.Bottom);
        deviceList = new RefractionList();
        AutomationProperties.SetName(deviceList,T("Devices"));
        deviceList.SelectionChanged += (_,_) =>
        {
            selected = (deviceList.SelectedItem as ListBoxItem)?.Tag as Device;
            UpdateActions();
            _ = RefreshSelectedTvIndicatorAsync();
        };
        main.Children.Add(deviceList);
        columns.Children.Add(main);
        body.Children.Add(columns);

        status = Label("");
        AutomationProperties.SetLiveSetting(status,AutomationLiveSetting.Polite);
        var notice = new DockPanel();
        notice.Children.Add(status);
        status.SetBinding(VisibilityProperty,new System.Windows.Data.Binding("Text") {
            Source = status, Converter = new NoticeVisibility(T("Ready")) });
        body.Children.Add(notice);
        void Divider() => body.Children.Add(new Border { Height = 1, Background = Paint("Edge"), Margin = new Thickness(0,16,0,16) });
        Divider();
        browse = Action("Import an IPA",async (_,_) => await BrowseAsync(),"DropZone");
        var drop = new DockPanel();
        Docked(drop,Symbol("box",26,"Blue"),Dock.Left);
        Docked(drop,Symbol("plus",22),Dock.Right);
        var detail = new StackPanel { Margin = new Thickness(18,0,18,0), VerticalAlignment = VerticalAlignment.Center };
        detail.Children.Add(Label(T("Import an IPA"),18,"Ink",true));
        detail.Children.Add(Label(T("Drag an IPA here or browse for an application package"),12,"Muted"));
        drop.Children.Add(detail);
        browse.Content = drop;
        body.Children.Add(browse);
        Divider();
        // Same outer measure as the adjacent Import surface. Keep the former
        // ten-point label inset inside the full-width disclosure, not outside it.
        browse.HorizontalAlignment = HorizontalAlignment.Stretch;
        var advancedInset = Math.Max(10,10-browse.Margin.Left);
        var advancedRightInset = Math.Max(0,10-browse.Margin.Right);
        var advancedTitle = Label(T("Advanced"),17,"Ink",true);
        advancedTitle.Margin = new Thickness(advancedInset,0,0,0);
        var advanced = new Expander { Header = advancedTitle, IsExpanded = advancedExpanded,
            HorizontalAlignment = HorizontalAlignment.Stretch, HorizontalContentAlignment = HorizontalAlignment.Stretch,
            Margin = new Thickness(browse.Margin.Left,0,browse.Margin.Right,0),
            Style = (Style)FindResource("ZagAdvancedDisclosure") };
        advanced.Expanded += (_,args) => { if (ReferenceEquals(args.OriginalSource,advanced)) advancedExpanded = true; };
        advanced.Collapsed += (_,args) => { if (ReferenceEquals(args.OriginalSource,advanced)) advancedExpanded = false; };
        var advancedContent = new StackPanel { Margin = new Thickness(16+advancedInset,10,advancedRightInset,0) };
        var rescue = new Expander { Header = Label(T("Zag Store Rescue"),14,"Ink",true), IsExpanded = rescueExpanded, Style = (Style)FindResource("RefractionDisclosure") };
        rescue.Expanded += (_,_) => rescueExpanded = true;
        rescue.Collapsed += (_,_) => rescueExpanded = false;
        var rescueContent = new StackPanel { Margin = new Thickness(16,8,0,8) };
        rescueContent.Children.Add(Label(T("Recover Signing Setup for an installed Personal Team copy without reinstalling or changing pairing."),12,"Muted"));
        findRescue = Action("Find Installed Zag Store",async (_,_) => await FindRescueAsync());
        findRescue.HorizontalAlignment = HorizontalAlignment.Left;
        findRescue.Margin = new Thickness(0,8,0,4);
        rescueContent.Children.Add(findRescue);
        rescueSummary = Label("",12,"Muted");
        rescueContent.Children.Add(rescueSummary);
        resume = Action("Resume Signing Setup",async (_,_) => await ResumeSetupAsync());
        resume.HorizontalAlignment = HorizontalAlignment.Left;
        resume.Margin = new Thickness(0,6,0,4);
        rescueContent.Children.Add(resume);
        rescue.Content = rescueContent;
        advancedContent.Children.Add(rescue);
        var settings = Action("Settings",(_,_) => Settings(),"Plain");
        settings.HorizontalAlignment = HorizontalAlignment.Left;
        settings.Margin = new Thickness(0,10,0,6);
        advancedContent.Children.Add(settings);
        advanced.Content = advancedContent;
        body.Children.Add(advanced);
        shell.Children.Add(new ScrollViewer { Content = body, VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled });
        shell.AllowDrop = true;
        shell.PreviewDragOver += (_,e) =>
        {
            e.Effects = CanImport && SingleIpa(e.Data) is not null ? DragDropEffects.Copy : DragDropEffects.None;
            e.Handled = true;
        };
        shell.Drop += async (_,e) =>
        {
            if (CanImport && SingleIpa(e.Data) is { } file) await InstallAsync(file);
        };
        scene.Children.Add(shell);
        Content = scene;
        RenderAccounts();
        RenderDevices();
    }

    private void RenderAccounts()
    {
        accountList.Items.Clear();
        bool Valid(Account a) => AccountMenu.Authenticated(a.Expires, DateTimeOffset.UtcNow);
        accountCount.Text = accounts.Count(Valid).ToString();
        if (accounts.Count == 0)
        {
            var empty = new StackPanel { Margin = new Thickness(0,20,0,20) };
            var icon = Symbol("person",36);
            icon.HorizontalAlignment = HorizontalAlignment.Center;
            empty.Children.Add(icon);
            foreach (var text in new[] { "No remembered accounts", "Remember an Apple ID when signing in." })
            {
                var caption = Label(T(text),empty.Children.Count == 1 ? 16 : 14,"Muted");
                caption.TextAlignment = TextAlignment.Center;
                caption.Margin = new Thickness(0,8,0,0);
                empty.Children.Add(caption);
            }
            accountList.Items.Add(new RefractionTile { Content = empty, IsEnabled = false });
        }
        foreach (var account in accounts)
        {
            var row = new RefractionTile { Tag = account, Account = true, Padding = new Thickness(9) };
            var tile = new DockPanel();
            var avatar = new Grid { Width = 44, Height = 44, Margin = new Thickness(0,0,9,0) };
            var face = new System.Windows.Shapes.Path { Data = Geometry.Parse(
                "F0 M18,0 A18,18 0 1 1 17.999,0 Z M18,7 A6,6 0 1 0 18.01,7 Z M5,28 C7,19 29,19 31,28 Q18,40 5,28 Z"),
                Width = 36, Height = 36, Stretch = Stretch.Uniform, Fill = Paint("Blue") };
            avatar.Children.Add(face);
            var pulse = Pulse(8);
            pulse.HorizontalAlignment = HorizontalAlignment.Right;
            pulse.VerticalAlignment = VerticalAlignment.Bottom;
            avatar.Children.Add(pulse);
            Docked(tile,avatar,Dock.Left);
            // Same actions, order and availability as macOS (AccountMenu).
            var menu = new ContextMenu();
            var email = account.Email;
            foreach (var action in AccountMenu.Actions(Valid(account), recoveryEligible.Contains(email)))
            {
                var item = new MenuItem { Header = T(AccountMenu.Title(action)) };
                // A resource reference never throws and follows Light/Dark changes.
                if (AccountMenu.Destructive(action)) item.SetResourceReference(ForegroundProperty, "Danger");
                item.Click += async (_,_) => { if (!busy) { row.IsSelected = true; await AccountActionAsync(action, email); } };
                menu.Items.Add(item);
            }
            row.ContextMenu = menu;
            var more = Glyph("more","Apple ID", (sender,_) => { row.IsSelected = true; ShowMenu(menu,(Button)sender); });
            more.Content = Symbol("more",14,"Blue");
            more.Width = more.Height = 21;
            more.BorderBrush = Paint("Blue");
            more.Style = (Style)FindResource("RefractionButton");
            more.Background = Brushes.Transparent;
            more.Padding = new Thickness(0);
            Docked(tile,more,Dock.Right);
            var labels = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
            labels.Children.Add(new TextBlock { Text = account.Email, FontSize = 15, FontWeight = FontWeights.Medium,
                TextTrimming = TextTrimming.CharacterEllipsis, ToolTip = account.Email });
            var state = Label("",12);
            state.Margin = new Thickness(0,3,0,0);
            labels.Children.Add(state);
            void Refresh()
            {
                bool active = Valid(account) && row.IsSelected;
                face.Opacity = active ? 1 : .55;
                face.Fill = Paint(Valid(account) ? "Blue" : "Muted");
                pulse.Visibility = active ? Visibility.Visible : Visibility.Collapsed;
                // Only the status is green; the trailing identity/team stays neutral.
                state.Foreground = Paint("Muted");
                state.Inlines.Clear();
                state.Inlines.Add(new System.Windows.Documents.Run(T(Valid(account) ? active ? "Active" : "Signed" : row.IsSelected ? "Sign-in required" : "Remembered"))
                    { Foreground = Paint(active ? "Live" : "Muted") });
                if (Valid(account) && account.Team.Length > 0)
                    state.Inlines.Add(new System.Windows.Documents.Run(" · "+account.Team) { Foreground = Paint("Muted") });
            }
            row.Selected += (_,_) => Refresh();
            row.Unselected += (_,_) => Refresh();
            Refresh();
            tile.Children.Add(labels);
            row.Content = tile;
            accountList.Items.Add(row);
            if (string.Equals(account.Email,preferences.Active,StringComparison.OrdinalIgnoreCase)) accountList.SelectedItem = row;
        }
    }

    private sealed record Model(string Name, string Face, double Width, double Height);
    private readonly Dictionary<string, Model> models = JsonSerializer.Deserialize<Dictionary<string, Model>>(
        File.ReadAllText(Path.Combine(Engine.Root, "DeviceModels.json"))) ?? throw new InvalidDataException();

    private FrameworkElement Illustration(Model model)
    {
        var ink = Paint("DeviceSpectrum");
        bool tablet = model.Face.StartsWith("tablet", StringComparison.Ordinal);
        bool home = model.Face is "tabletHome" or "homeButton";
        var face = new Grid { Width = model.Width, Height = model.Height, Margin = new Thickness(0) };
        face.Children.Add(new Border { BorderBrush = ink, BorderThickness = new Thickness(tablet ? 1.6 : 2),
            CornerRadius = new CornerRadius(tablet ? home ? 4 : 6 : 7) });
        face.Children.Add(new Border { Background = ink, Opacity = .12, CornerRadius = new CornerRadius(4),
            Margin = home ? new Thickness(3, 8, 3, 8) : new Thickness(2) });
        if (model.Face != "neutral")
            face.Children.Add(new Border { Background = ink, CornerRadius = new CornerRadius(3),
                Width = tablet ? 2 : model.Face == "notch" ? 14 : home || model.Face == "compactIsland" ? 8 : 11,
                Height = tablet || home ? 2 : 4, VerticalAlignment = model.Face == "tabletLandscape"
                    ? VerticalAlignment.Center : VerticalAlignment.Top,
                HorizontalAlignment = model.Face == "tabletLandscape" ? HorizontalAlignment.Right : HorizontalAlignment.Center,
                Margin = new Thickness(0, tablet ? 3 : model.Face == "notch" ? 2 : 5, 0, 0) });
        if (home || !tablet)
            face.Children.Add(new Border { BorderBrush = ink, BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(3), Width = home ? 5 : 12, Height = home ? 5 : 2,
                VerticalAlignment = VerticalAlignment.Bottom, Margin = new Thickness(0, 0, 0, home ? 2 : 4) });
        return new Border { Width = 44, Height = 54, Child = face, Margin = new Thickness(0,0,12,0) };
    }

    private void RenderDevices()
    {
        var shownDevices = devices.Concat(pairedTvDevices).ToList();
        var trusted = shownDevices.Count(d => d.Trusted);
        deviceCount.Text = shownDevices.Count == 0 ? T(deviceWarning is null ? "No devices connected" : "Discovery unavailable") :
            trusted == shownDevices.Count
                ? (trusted == 1 ? T("1 device connected") : T("{0} devices connected").Replace("{0}",trusted.ToString()))
                : (shownDevices.Count == 1 ? T("1 device detected") : T("{0} devices detected").Replace("{0}",shownDevices.Count.ToString()));
        deviceDot.Fill = trusted == 0 && deviceWarning is null && !devices.Any(d => !d.Trusted) ? Paint("Muted") :
            deviceWarning is not null || devices.Any(d => !d.Trusted) ? Paint("Attention") : new SolidColorBrush(Color.FromRgb(52,199,89));
        var previous = selected;
        var visible = shownDevices.Where(d => (d.Name + " " + d.Model + " " + d.Version)
            .Contains(search, StringComparison.CurrentCultureIgnoreCase)).ToList();
        string emptyText = shownDevices.Count > 0 ? T("No matching devices") : deviceWarning ?? T("No connected devices");
        foreach (var old in deviceList.Items.Cast<RefractionTile>().ToArray())
        {
            if (old.Tag is Device value)
            {
                if (!visible.Any(d => d.Id == value.Id && d.Transport == value.Transport)) deviceList.Items.Remove(old);
            }
            else if (visible.Count > 0 || old.Tag as string != emptyText) deviceList.Items.Remove(old);
        }
        foreach (var device in visible)
        {
            var existing = deviceList.Items.Cast<RefractionTile>().FirstOrDefault(r =>
                r.Tag is Device d && d.Id == device.Id && d.Transport == device.Transport);
            if (Equals(existing?.Tag,device)) continue;
            var row = existing ?? new RefractionTile();
            row.Tag = device;
            var model = models.GetValueOrDefault(device.Model) ?? new Model(device.Model, "neutral", 27, 49);
            var card = new StackPanel { VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0,0,8,0) };
            card.Children.Add(new TextBlock { Text = device.Name, TextTrimming = TextTrimming.CharacterEllipsis,
                FontSize = 19, FontWeight = FontWeights.SemiBold });
            string os = device.Model.StartsWith("iPad",StringComparison.Ordinal) ? "iPadOS " : "iOS ";
            var detail = Label(string.Join(" · ",new[] { model.Name, device.Version.Length > 0 ? os+device.Version : "",
                T(device.Transport == "tvos" ? "Paired · Check connection" : !device.Trusted ? "Unlock and trust this device" : device.DeveloperMode ? "Trusted connection" :
                    "Developer Mode is required") }.Where(x => x.Length > 0)),13,"Muted");
            detail.Margin = new Thickness(0,4,0,0);
            card.Children.Add(detail);
            var tile = new DockPanel();
            if (device.Transport == "tvos")
                Docked(tile,AppleTvArtwork.Create(device.Model),Dock.Left);
            else Docked(tile,Illustration(model),Dock.Left);
            var indicator = new Grid { Width = 22, Height = 22, Margin = new Thickness(12,0,0,0) };
            var circle = new System.Windows.Shapes.Ellipse { Stroke = Paint("Edge"), StrokeThickness = 1.5, Width = 19, Height = 19 };
            var mark = device.Transport == "tvos" || (device.Trusted && device.DeveloperMode) ? Pulse(10) : Symbol("alert",20,"Attention");
            indicator.Children.Add(circle);
            indicator.Children.Add(mark);
            void State()
            {
                bool readyMark = row.IsSelected && (device.Transport != "tvos" || TvIndicatorReady(device));
                circle.Visibility = readyMark ? Visibility.Hidden : Visibility.Visible;
                mark.Visibility = readyMark ? Visibility.Visible : Visibility.Hidden;
                if (device.Transport == "tvos") indicator.ToolTip = T(TvIndicatorReady(device)
                    ? "Apple TV connection verified" : "Paired · Check connection");
            }
            row.DetachIndicator?.Invoke();
            row.RefreshIndicator = State;
            void Change(object sender,RoutedEventArgs args) => State();
            row.Selected += Change;
            row.Unselected += Change;
            row.DetachIndicator = () => { row.Selected -= Change; row.Unselected -= Change; };
            State();
            Docked(tile,indicator,Dock.Right);
            Docked(tile,Symbol(device.Transport == "usb" ? "usb" : "wifi",17),Dock.Right);
            tile.Children.Add(card);
            var menu = new ContextMenu { MinWidth = 260 };
            MenuItem Item(string title,RoutedEventHandler click)
            {
                var icon = title switch
                {
                    "Copy UDID" => "copy", "Device Information" => "info",
                    "Installed Apps…" => "apps", "Check Connection" => "refresh", "Show Developer Mode" => "gear", _ => "pair"
                };
                var entry = new MenuItem { Header = T(title), Icon = Symbol(icon,15,"Ink") };
                entry.Click += click;
                menu.Items.Add(entry);
                return entry;
            }
            if (device.Transport == "tvos")
            {
                Item("Device Information",async (_,_) => await CheckTvConnectionAsync(device,true));
                Item("Manage Apple TV…",async (_,_) => await AppleTvAsync());
            }
            else
            {
                Item("Device Information",(_,_) => new ChoiceSheet(this,T,"Device Information",
                    $"{device.Name}\n{device.Model} · {device.Version}\n{device.Id}",[]).ShowDialog());
                Item("Copy UDID",(_,_) =>
                {
                    try { Clipboard.SetText(device.Id); }
                    catch (System.Runtime.InteropServices.COMException) { status.Text = T("Clipboard unavailable"); }
                });
                Item("Installed Apps…",async (_,_) => await InstalledAppsAsync(device)).IsEnabled = device.Trusted;
            }
            if (device.Transport == "usb" && installEnabled)
                Item("Manage Pairing File…",async (_,_) => { row.IsSelected = true; await PairDeviceAsync(); })
                    .InputGestureText = "Ctrl+P";
            if (device.Transport == "usb" && device.Trusted && installEnabled)
                Item("Enable Wi-Fi Debugging",async (_,_) => await EnableWifiDebuggingAsync(device));
            // Always listed for iPhone and iPad; available only over a trusted USB
            // connection (as on macOS). Apple TV never shows it.
            if (device.Transport != "tvos")
                Item("Show Developer Mode",async (_,_) => { row.IsSelected = true; await PrepareDeveloperModeAsync(device); await RefreshDevicesAsync(); })
                    .IsEnabled = device.Transport == "usb" && device.Trusted && IsPhoneOrPad(device);
            Item("Check Connection",async (_,_) => { if (device.Transport == "tvos") await CheckTvConnectionAsync(device); else await RefreshDevicesAsync(); });
            row.Content = tile;
            row.ContextMenu = menu;
            if (row.IsSelected) selected = device;
            if (existing is not null) continue;
            deviceList.Items.Add(row);
            if (SystemParameters.ClientAreaAnimation)
            {
                var shift = new TranslateTransform();
                row.RenderTransform = shift;
                shift.BeginAnimation(TranslateTransform.YProperty,new System.Windows.Media.Animation.DoubleAnimation(32,0,
                    TimeSpan.FromMilliseconds(280)) { EasingFunction = new System.Windows.Media.Animation.CubicEase() });
            }
        }
        if (previous is not null)
            deviceList.SelectedItem = deviceList.Items.Cast<RefractionTile>().FirstOrDefault(item =>
                item.Tag is Device d && previous.Id.Equals(d.Id,StringComparison.OrdinalIgnoreCase));
        if (deviceList.SelectedItem is null && visible.Count > 0 && search.Length == 0) deviceList.SelectedIndex = 0;
        if (visible.Count == 0 && deviceList.Items.Count == 0)
            deviceList.Items.Add(new RefractionTile { Tag = emptyText, Content = Line(Illustration(new Model("","neutral",27,49)),
                Label(emptyText,19,"Ink",true)), IsEnabled = false });
        UpdateActions();
    }

    private Task InstalledAppsAsync(Device target) => RunOperationAsync(async () =>
    {
        if (!target.Trusted || !devices.Contains(target) || !ValidDeviceId(target.Id))
            throw new InvalidOperationException("Select a trusted device.");
        status.Text = T("Reading installed apps…");
        var result = await Engine.DeviceAsync("--target",target.Id,target.Transport,"user-apps");
        var apps = result.Field("apps");
        if (!string.Equals(result.Text("udid"),target.Id,StringComparison.OrdinalIgnoreCase) ||
            apps.ValueKind != JsonValueKind.Array || apps.GetArrayLength() > 2000)
            throw new InvalidOperationException("Unable to verify the device app inventory.");
        var entries = apps.EnumerateArray().Select(app =>
            $"{app.Text("name")}  {app.Text("version")} ({app.Text("build")})\n{app.Text("bundle")}")
            .OrderBy(value => value,StringComparer.CurrentCultureIgnoreCase).ToArray();
        new InstalledAppsSheet(this,T,target.Name,entries).ShowDialog();
        status.Text = T("Ready");
    });

    private bool CanInstall => !busy && installEnabled &&
                               selected is { Transport: not "tvos", Trusted: true, DeveloperMode: true };

    // ZAG_TITLE_TV_NOTICES_121: selected-device readiness is a view state,
    // not a dismissible operation notification or an installation permission.
    private Border? installReadinessCard;
    private TextBlock? installReadinessTitle, installReadinessDetail;

    private Border CreateInstallReadinessCard()
    {
        var row = new DockPanel { LastChildFill = true };
        var glyph = Symbol("alert",18,"Attention");
        glyph.VerticalAlignment = VerticalAlignment.Top;
        glyph.Margin = new Thickness(0,0,8,0);
        Docked(row,glyph,Dock.Left);
        var labels = new StackPanel();
        installReadinessTitle = Label("",13,"Ink",true);
        installReadinessTitle.TextWrapping = TextWrapping.Wrap;
        installReadinessDetail = Label("",12,"Muted");
        installReadinessDetail.TextWrapping = TextWrapping.Wrap;
        installReadinessDetail.Margin = new Thickness(0,3,0,0);
        labels.Children.Add(installReadinessTitle);
        labels.Children.Add(installReadinessDetail);
        row.Children.Add(labels);
        return new Border { Child = row, Background = Paint("Surface"), BorderBrush = Paint("Edge"),
            BorderThickness = new Thickness(1), CornerRadius = new CornerRadius(18),
            Padding = new Thickness(10), Margin = new Thickness(0,0,0,8), Visibility = Visibility.Collapsed };
    }

    private void UpdateInstallationPresentation()
    {
        bool tv = selected?.Transport == "tvos";
        string action = T(tv ? "Import a tvOS IPA" : "Install Zag Store");
        if (!Equals(official.Content,action)) official.Content = action;
        AutomationProperties.SetName(official,action);
        official.IsEnabled = tv ? CanImportTv : CanInstall;
        if (tv)
        {
            official.ToolTip = T(CanImportTv ? "Choose a tvOS IPA…" : "Apple TV installation is unavailable.");
            AutomationProperties.SetHelpText(official, T("Apple TV requires a genuine tvOS application. iOS and iPadOS IPAs are not compatible."));
        }
        if (installReadinessCard is null || installReadinessTitle is null || installReadinessDetail is null) return;
        string? title = null, detail = null;
        if (!busy)
        {
            if (tv)
            {
                title = "Apple TV installation";
                detail = CanImportTv ? "Import a tvOS IPA to continue." : "Apple TV installation is unavailable.";
            }
            else if (selected is null)
            { title = "Select a device"; detail = "Select the device you want to install on."; }
            else if (!selected.Trusted)
            { title = "Trust required"; detail = "Unlock the device and approve Trust. Connect by USB if pairing is needed."; }
            else if (!selected.DeveloperMode)
            { title = "Developer Mode required"; detail = "Enable Developer Mode on the device and refresh its connection."; }
            else if (!installEnabled)
            { title = "Installation unavailable"; detail = "This build supports device discovery only."; }
        }
        if (title is null)
        {
            installReadinessCard.Visibility = Visibility.Collapsed;
            return;
        }
        installReadinessTitle.Text = T(title);
        installReadinessDetail.Text = T(detail!);
        installReadinessCard.Visibility = Visibility.Visible;
    }

    // Always shown; disabled with a reason where Containers can't apply, and showing the
    // configuration detected from a local Zag Store IPA (same rules and text as macOS).
    private void RefreshContainersOption()
    {
        containersOption.IsChecked = detectedContainers ?? preferences.Containers;
        containersOption.Locked = detectedContainers is not null;
        containersOption.IsEnabled = !busy && selected?.Transport != "tvos";
        string? note = selected?.Transport == "tvos" ? "Zag Containers is available for iPhone and iPad."
            : detectedContainers switch
            {
                true => "Containers configuration, detected from the selected IPA.",
                false => "Standard configuration, detected from the selected IPA.",
                null => null
            };
        containersNote.Text = note is null ? "" : T(note);
        containersNote.Visibility = note is null ? Visibility.Collapsed : Visibility.Visible;
        containersOption.ToolTip = T(note ?? "When upgrading, choose the configuration already installed so Containers is kept.");
    }

    /// The configuration a Zag Store IPA carries, from its extensions: true = Containers
    /// (only LiveProcess), false = Standard (none), null = anything else. The engine checks again.
    private static bool? LocalConfiguration(JsonElement ipa)
    {
        if (ipa.Field("unreadableExtensions") is { ValueKind: JsonValueKind.Number } unreadable && unreadable.GetInt32() != 0)
            return null;
        if (ipa.Field("extensions") is not { ValueKind: JsonValueKind.Array } extensions)
            return null;
        var identifiers = extensions.EnumerateArray().Select(e => e.ValueKind == JsonValueKind.String ? e.GetString() : null).ToList();
        return identifiers switch
        {
            [] => false,
            ["app.zagstore.ios.LiveProcess"] => true,
            _ => null
        };
    }

    private void UpdateActions()
    {
        if (official is null)
            return;
        if (headerAppearance is not null) headerAppearance.IsEnabled = !busy;
        channels.IsEnabled = accountActions.IsEnabled = accountList.IsEnabled = deviceList.IsEnabled = !busy;
        official.IsEnabled = CanInstall;
        browse.IsEnabled = CanImport;
        localZagStore.Visibility = installEnabled && selected?.Transport != "tvos" ? Visibility.Visible : Visibility.Collapsed;
        localZagStore.IsEnabled = CanInstall && selected?.Transport == "usb";
        if (!busy) detectedContainers = null;
        RefreshContainersOption();
        localZagStore.ToolTip = T(selected?.Transport == "usb"
            ? "Installation includes signing setup, pairing and, if needed, local Apple authentication provisioning and a first development certificate. On USB, the selected Apple ID session can be transferred if Zag Store has no accounts."
            : "Connect a trusted iPhone or iPad by USB to install a local Zag Store candidate.");
        official.ToolTip = selected?.Transport == "tvos" ? T("Zag Store requires an iPhone or iPad.") : !installEnabled ? T("Installation requires a write-enabled build.")
            : !CanInstall ? T("Select a trusted device with Developer Mode enabled.") : null;
        if (CanInstall && selected?.Transport == "usb") official.ToolTip = T("Installation includes signing setup, pairing and, if needed, local Apple authentication provisioning and a first development certificate. On USB, the selected Apple ID session can be transferred if Zag Store has no accounts.");
        browse.ToolTip = selected?.Transport == "tvos" ? T(CanImportTv ? "Choose a tvOS IPA…" : "Apple TV installation is unavailable.") : official.ToolTip;
        AutomationProperties.SetHelpText(official, CanInstall && selected?.Transport == "usb" ? T("Installation includes signing setup, pairing and, if needed, local Apple authentication provisioning and a first development certificate. On USB, the selected Apple ID session can be transferred if Zag Store has no accounts.") : "");
        if (pair is not null)
        {
            pair.Visibility = installEnabled ? Visibility.Visible : Visibility.Collapsed;
            pair.IsEnabled = !busy && selected?.Transport == "usb";
        }
        if (resume is not null)
        {
            var recoveryAvailable = installEnabled && selected is { Transport: "usb", Trusted: true, DeveloperMode: true };
            bool known = recoveryAvailable && selected is { } target && preferences.PendingSetup.ContainsKey(target.Id.ToLowerInvariant());
            bool checkedCopy = recoveryAvailable && selected?.Id == rescueDeviceId && rescueTeam is not null;
            resume.Visibility = known || checkedCopy ? Visibility.Visible : Visibility.Collapsed;
            resume.IsEnabled = CanInstall && recoveryAvailable && (known || checkedCopy);
            if (findRescue is not null) findRescue.IsEnabled = CanInstall && recoveryAvailable;
            if (rescueSummary is not null)
                rescueSummary.Text = checkedCopy ? T("Installed copy") + " · " + rescueTeam : known ? T("Signing setup is pending.") : "";
        }
        UpdateInstallationPresentation();
    }


    // ZAG_DIRECT_WIFI_INTEGRATION_V1
    // Store only device identifiers learned from verified USB/mux sessions.
    // Existing Apple pairing record filenames may seed candidates; their contents
    // are never read by this code. Native certificate/UDID verification is mandatory.
    private readonly HashSet<string> directKnownIds = new(StringComparer.OrdinalIgnoreCase);
    private bool directKnownLoaded;
    private int directProbeOffset;
    private string DirectKnownPath => Path.Combine(UserDirectory, "direct-wifi-devices.json");
    private void RememberDirectDevices(IEnumerable<Device> rows)
    {
        if (!directKnownLoaded)
        {
            directKnownLoaded = true;
            try
            {
                var file = new FileInfo(DirectKnownPath);
                if (file.Exists && file.Length <= 8192)
                    foreach (var id in JsonSerializer.Deserialize<string[]>(File.ReadAllText(file.FullName)) ?? [])
                        if (ValidDeviceId(id) && directKnownIds.Count < 64) directKnownIds.Add(id);
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException or JsonException) { }
            try
            {
                foreach (var vendor in new[] { "Apple", "Apple Computer" })
                {
                var dir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData), vendor, "Lockdown");
                if (Directory.Exists(dir))
                    foreach (var file in Directory.EnumerateFiles(dir, "*.plist").Take(128))
                    {
                        var id = Path.GetFileNameWithoutExtension(file);
                        if (ValidDeviceId(id) && directKnownIds.Count < 64) directKnownIds.Add(id);
                    }
                }
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        }
        bool changed = false;
        foreach (var device in rows.Where(d => d.Trusted && d.Transport is "usb" or "network"))
            if (directKnownIds.Count < 64 && ValidDeviceId(device.Id)) changed |= directKnownIds.Add(device.Id);
        if (!changed) return;
        try
        {
            Directory.CreateDirectory(UserDirectory);
            var temp = DirectKnownPath + "." + Guid.NewGuid().ToString("N") + ".tmp";
            try { File.WriteAllText(temp, JsonSerializer.Serialize(directKnownIds.OrderBy(x=>x).ToArray())); File.Move(temp, DirectKnownPath, true); }
            finally { if (File.Exists(temp)) File.Delete(temp); }
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }


    // ZAG_UNIFIED_DISCOVERY_V2
    private async Task AddDirectDevicesAsync(List<Device> found)
    {
        RememberDirectDevices(found);
        if (busy || directKnownIds.Count == 0) return;
        var ids = directKnownIds.Where(id=>!found.Any(d=>d.Trusted && d.Id.Equals(id,StringComparison.OrdinalIgnoreCase))).Take(64).ToArray();
        if (ids.Length==0) return;
        JsonElement report;
        try { report=await Engine.NativeDirectDiscoveryAsync(ids); }
        catch (Exception e) when (e is IOException or InvalidOperationException or TimeoutException or OperationCanceledException or JsonException or System.ComponentModel.Win32Exception)
        { if (!busy) await AddLegacyDirectDevicesAsync(found); return; }
        var rows=report.Field("devices");
        if (rows.ValueKind==JsonValueKind.Array && rows.GetArrayLength()<=128)
        {
            var known=ids.ToHashSet(StringComparer.OrdinalIgnoreCase);
            var candidates=rows.EnumerateArray().Select(r=>(Id:r.Text("udid"),Transport:r.Text("connection")))
                .Where(r=>known.Contains(r.Id) && r.Transport.StartsWith("direct-wifi@",StringComparison.Ordinal) && r.Transport.Length<=90)
                .GroupBy(r=>r.Transport,StringComparer.Ordinal).Where(g=>g.Select(r=>r.Id).Distinct(StringComparer.OrdinalIgnoreCase).Count()==1)
                .Select(g=>g.First()).GroupBy(r=>r.Id,StringComparer.OrdinalIgnoreCase).Take(16).ToArray();
            // Each task owns a different known identity. No parallel sessions to one endpoint.
            var verified=await Task.WhenAll(candidates.Select(async group=>
            {
                foreach (var row in group.OrderByDescending(r=>devices.Any(d=>d.Id.Equals(r.Id,StringComparison.OrdinalIgnoreCase)&&d.Transport==r.Transport))
                    .ThenBy(r=>r.Transport.Contains(':')?1:0).Take(2))
                {
                    if (busy) break;
                    try
                    {
                        var status=await Engine.DirectStatusAsync(row.Id,row.Transport);
                        if (!status.Flag("trust_verified") || status.Text("connection")!=row.Transport || !status.Text("udid").Equals(row.Id,StringComparison.OrdinalIgnoreCase)) continue;
                        var details=status.Field("device"); var kind=details.Text("DeviceClass");
                        if (kind is not ("iPhone" or "iPad")) continue;
                        return new Device(row.Id,row.Transport,details.Text("ProductType"),details.Text("DeviceName",kind),details.Text("ProductVersion"),true,status.Flag("developer_mode"));
                    }
                    catch (Exception e) when (e is IOException or InvalidOperationException or TimeoutException or OperationCanceledException or JsonException or System.ComponentModel.Win32Exception) { }
                }
                return (Device?)null;
            }));
            if (busy) return;
            foreach (var device in verified.OfType<Device>())
            {
                found.RemoveAll(d=>d.Id.Equals(device.Id,StringComparison.OrdinalIgnoreCase));
                found.Add(device);
            }
        }
        // Keep the physically proven legacy IPv4 route for devices whose older
        // advertisements do not contain a usable MAC/authTag or resolve natively.
        if (!busy && ids.Any(id=>!found.Any(d=>d.Trusted&&d.Id.Equals(id,StringComparison.OrdinalIgnoreCase))))
            await AddLegacyDirectDevicesAsync(found, report.Field("addresses"));
    }

    private Task EnableWifiDebuggingAsync(Device device) => RunOperationAsync(async ()=>
    {
        if (!device.Trusted || device.Transport!="usb" || !devices.Contains(device))
            throw new InvalidOperationException("Connect and trust the device by USB first.");
        var result=await Engine.DeviceAsync("--target",device.Id,"usb","enable-wifi-debugging","ENABLE-WIFI-DEBUGGING");
        if (!result.Flag("enabled") || !result.Text("udid").Equals(device.Id,StringComparison.OrdinalIgnoreCase))
            throw new InvalidOperationException("Wi-Fi debugging could not be enabled.");
        status.Text=T("Wi-Fi debugging enabled. You can disconnect USB.");
    });

    private static bool IsPhoneOrPad(Device device) =>
        device.Model.StartsWith("iPhone", StringComparison.Ordinal) || device.Model.StartsWith("iPad", StringComparison.Ordinal);

    // Explicit preparation only: asks the device to show the Developer Mode
    // option in Settings. The owner enables it and confirms the restart on the
    // device; Zag Loader never enables it.
    private Task PrepareDeveloperModeAsync(Device device) => RunOperationAsync(async ()=>
    {
        if (!device.Trusted || device.Transport!="usb" || !IsPhoneOrPad(device) || !devices.Contains(device))
            throw new InvalidOperationException("Connect and trust the device by USB first.");
        const string retry="Could not prepare Developer Mode. Unlock and reconnect the device using USB, then try again.";
        JsonElement result;
        try { result=await Engine.DeviceAsync("--target",device.Id,"usb","reveal-developer-mode"); }
        catch (InvalidOperationException) { throw new InvalidOperationException(retry); }
        if (!result.Text("udid").Equals(device.Id,StringComparison.OrdinalIgnoreCase))
            throw new InvalidOperationException(retry);
        switch (result.Text("result"))
        {
            case "already_enabled":
                status.Text=T("Developer Mode is already enabled. Refreshing the connection.");
                break;
            case "reveal_requested":
                status.Text=T("Request sent. Open Settings → Privacy & Security → Developer Mode on your device. Enable it, restart and confirm on the device.");
                break;
            default:
                throw new InvalidOperationException(retry);
        }
    });

    private async Task AddLegacyDirectDevicesAsync(List<Device> found, JsonElement nativeAddresses = default)
    {
        RememberDirectDevices(found);
        if (busy || directKnownIds.Count == 0) return;
        var ids = directKnownIds.Where(id => !found.Any(d=>d.Trusted && string.Equals(d.Id,id,StringComparison.OrdinalIgnoreCase))).Take(16).ToArray();
        if (ids.Length == 0) return;
        var addresses = nativeAddresses;
        if (addresses.ValueKind != JsonValueKind.Array || addresses.GetArrayLength() == 0)
        {
            var interfaces = System.Net.NetworkInformation.NetworkInterface.GetAllNetworkInterfaces()
                .Where(n => n.OperationalStatus == System.Net.NetworkInformation.OperationalStatus.Up &&
                    n.NetworkInterfaceType is System.Net.NetworkInformation.NetworkInterfaceType.Ethernet or
                    System.Net.NetworkInformation.NetworkInterfaceType.Wireless80211)
                .SelectMany(n=>n.GetIPProperties().UnicastAddresses)
                .Where(a=>a.Address.AddressFamily==System.Net.Sockets.AddressFamily.InterNetwork)
                .Select(a=>$"{a.Address}/{a.PrefixLength}").Distinct().Take(8).ToArray();
            if (interfaces.Length==0) return;
            var response = await Engine.DirectAddressesAsync(interfaces);
            addresses = response.Field("addresses");
        }
        if (addresses.ValueKind != JsonValueKind.Array || addresses.GetArrayLength()>64) return;
        // Try only fresh local discovery hints, never scan the subnet.
        var ips = addresses.EnumerateArray().Where(a=>a.ValueKind==JsonValueKind.String)
            .Select(a=>a.GetString()!).Where(a=>a.Length<=78 && System.Net.IPAddress.TryParse(a,out _))
            .Distinct(StringComparer.Ordinal).Take(64).ToArray();
        var prior = devices.Where(d=>d.Transport.StartsWith("direct-wifi@",StringComparison.Ordinal))
            .Select(d=>d.Transport[12..]).ToHashSet(StringComparer.Ordinal);
        // Small bounded batches. Do not allow two simultaneous sessions to the
        // same physical address. Reject ambiguous identities rather than guess.
        int attempts = 0;
        var started=System.Diagnostics.Stopwatch.StartNew();
        int offset=directProbeOffset++ & 0x7fffffff;
        var orderedIps=ips.Skip(ips.Length==0?0:offset%ips.Length).Concat(ips.Take(ips.Length==0?0:offset%ips.Length));
        foreach (var address in orderedIps.OrderByDescending(prior.Contains))
        {
            if (busy) return;
            foreach (var id in ids.Skip(offset%ids.Length).Concat(ids.Take(offset%ids.Length)).OrderByDescending(id=>devices.Any(d=>d.Id.Equals(id,StringComparison.OrdinalIgnoreCase) && d.Transport=="direct-wifi@"+address)))
            {
                if (busy) return;
                if (found.Any(d=>d.Trusted && d.Id.Equals(id,StringComparison.OrdinalIgnoreCase))) continue;
                if (++attempts>6 || started.Elapsed>TimeSpan.FromSeconds(18)) return;
                var transport="direct-wifi@"+address;
                JsonElement status;
                try { status=await Engine.DirectStatusAsync(id,transport); }
                catch (Exception e) when (e is IOException or InvalidOperationException or TimeoutException or OperationCanceledException or JsonException or System.ComponentModel.Win32Exception) { continue; }
                if (!status.Flag("trust_verified") || status.Text("connection")!=transport ||
                    !status.Text("udid").Equals(id,StringComparison.OrdinalIgnoreCase)) continue;
                var details=status.Field("device"); var kind=details.Text("DeviceClass");
                if (kind is not ("iPhone" or "iPad")) continue;
                found.RemoveAll(d=>d.Id.Equals(id,StringComparison.OrdinalIgnoreCase));
                found.Add(new Device(id,transport,details.Text("ProductType"),details.Text("DeviceName",kind),
                    details.Text("ProductVersion"),true,status.Flag("developer_mode")));
                break;
            }
        }
    }


    // ZAG_TV_MAIN_LIST_V1: saved TV trust is separate from a live RSD connection.
    private List<Device> pairedTvDevices = [];
    private bool tvListBusy, tvInstallEnabled;
    private bool CanImportTv => !busy && tvInstallEnabled && selected is { Transport: "tvos" } tv && pairedTvDevices.Contains(tv);
    private bool CanImport => CanInstall || CanImportTv;

    private async Task RefreshPairedTvRowsAsync()
    {
        if (busy || capturing || tvListBusy || !Engine.TvAvailable) return;
        tvListBusy = true;
        try
        {
            if (StartupTestGate is { } gate) await gate;
            var caps = await Engine.TvAsync("capabilities");
            tvInstallEnabled = caps.Flag("ok") && caps.Flag("native_install_dev");
            var report = await Engine.TvAsync("list");
            if (busy || !report.Flag("ok") || report.Text("schema") != "zag-tvos-diagnostics/1") return;
            var records = report.Field("records");
            if (records.ValueKind != JsonValueKind.Array || records.GetArrayLength() > 64) return;
            var updated = records.EnumerateArray()
                .Where(r => Regex.IsMatch(r.Text("id"), @"\A[a-f0-9]{16}\z") &&
                    Regex.IsMatch(r.Text("model"), @"\AAppleTV[0-9]+,[0-9]+\z"))
                .GroupBy(r => r.Text("id"), StringComparer.Ordinal).Where(g => g.Count() == 1)
                .Select(g => g.Single())
                .Select(r => new Device(r.Text("id"), "tvos", r.Text("model"),
                    r.Text("name").Length == 0 ? "Apple TV" : r.Text("name"), "", false, false))
                .OrderBy(d => d.Id, StringComparer.Ordinal).ToList();
            if (!updated.SequenceEqual(pairedTvDevices))
            {
                pairedTvDevices = updated;
                RenderDevices();
            }
            else UpdateActions();
        }
        catch (Exception e) when (e is IOException or InvalidOperationException or JsonException or
            OperationCanceledException or System.ComponentModel.Win32Exception)
        {
            // A saved pairing isn't proof of connectivity. Keep its card but
            // don't permit installation if the TV helper cannot be reached.
            tvInstallEnabled = false;
            if (!busy) UpdateActions();
        }
        finally { tvListBusy = false; _ = RefreshSelectedTvIndicatorAsync(); }
    }

    // ZAG_TV_VISUAL_PARITY_121: presentation cache only, never installation authority.
    private readonly System.Threading.SemaphoreSlim tvInspectionGate = new(1,1);
    private string? tvVerifiedRecord, tvLastCheckedRecord;
    private DateTimeOffset tvVerifiedUntil, tvLastCheckedAt;
    private bool tvIndicatorChecking;
    private bool TvIndicatorReady(Device target) => tvVerifiedRecord == target.Id &&
        DateTimeOffset.UtcNow < tvVerifiedUntil;
    private void UpdateTvIndicators()
    {
        if (deviceList is null) return;
        foreach (var row in deviceList.Items.OfType<RefractionTile>())
            if (row.Tag is Device { Transport: "tvos" }) row.RefreshIndicator?.Invoke();
    }
    private async Task RefreshSelectedTvIndicatorAsync()
    {
        if (busy || capturing || !IsActive || tvIndicatorChecking || !Engine.TvAvailable ||
            selected is not { Transport: "tvos" } target || !pairedTvDevices.Contains(target)) return;
        var now = DateTimeOffset.UtcNow;
        if (tvLastCheckedRecord == target.Id && now - tvLastCheckedAt < TimeSpan.FromSeconds(30))
        { UpdateTvIndicators(); return; }
        tvLastCheckedRecord = target.Id;
        tvLastCheckedAt = now;
        tvIndicatorChecking = true;
        try { await VerifySelectedTvAsync(target, false); }
        catch (Exception e) when (e is IOException or InvalidOperationException or JsonException or
            TimeoutException or OperationCanceledException or System.ComponentModel.Win32Exception or UnauthorizedAccessException)
        { /* Offline or unverified: leave the circle empty. */ }
        finally { tvIndicatorChecking = false; UpdateTvIndicators(); }
    }

    private async Task<(string Udid, string Version, string Model)> VerifySelectedTvAsync(Device target, bool showStatus = true)
    {
        await tvInspectionGate.WaitAsync();
        try
        {
            if (target.Transport != "tvos" || !pairedTvDevices.Contains(target) ||
                !Regex.IsMatch(target.Id, @"\A[a-f0-9]{16}\z"))
                throw new InvalidOperationException("Select a saved Apple TV pairing.");
            if (showStatus) status.Text = T("Verifying Apple TV identity…");
            var report = await Engine.TvAsync("inspect", "--device", target.Id, "--seconds", "6");
            var info = report.Field("device");
            var udid = info.Text("udid");
            var version = info.Text("tvos_version");
            var model = info.Text("product_type");
            if (!report.Flag("ok") || report.Text("schema") != "zag-tvos-diagnostics/1" ||
                report.Field("record").Text("id") != target.Id || info.Text("device_class") != "AppleTV" ||
                !ValidDeviceId(udid) || !Regex.IsMatch(version, @"\A[0-9]+(?:\.[0-9]+){0,3}\z") ||
                !model.Equals(target.Model, StringComparison.Ordinal))
                throw new InvalidOperationException("The saved Apple TV connection could not be verified.");
            tvVerifiedRecord = target.Id;
            tvVerifiedUntil = DateTimeOffset.UtcNow.AddSeconds(45);
            return (udid, version, model);
        }
        catch
        {
            if (tvVerifiedRecord == target.Id) tvVerifiedUntil = DateTimeOffset.MinValue;
            throw;
        }
        finally
        {
            tvInspectionGate.Release();
            UpdateTvIndicators();
        }
    }

    private Task CheckTvConnectionAsync(Device target, bool showInfo = false) => RunOperationAsync(async () =>
    {
        var info = await VerifySelectedTvAsync(target);
        status.Text = T("Apple TV connection verified") + " · tvOS " + info.Version;
        if (showInfo) new ChoiceSheet(this,T,"Device Information",
            $"{target.Name}\n{info.Model} · tvOS {info.Version}\n{info.Udid}",[]).ShowDialog();
    });

    private Task InstallSelectedTvAsync(Device target, string file) => RunOperationAsync(OperationScope.Installation, async () =>
    {
        var info = await VerifySelectedTvAsync(target);
        await InstallTvPackageAsync(new AppleTvWindow.InstallSelection(target.Id, info.Udid, info.Version, file));
    });

    private async Task RefreshDevicesAsync()
    {
        RefreshSystemAppearance();
        if (busy || probing)
            return;
        probing = true;
        var previousRows = devices;
        var lastWarning = deviceWarning;
        try
        {
            if (StartupTestGate is { } gate) await gate;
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
            // Prefer a trusted USB row, then an existing Apple network row.
            found = found.GroupBy(d=>d.Id,StringComparer.OrdinalIgnoreCase)
                .Select(g=>g.OrderByDescending(d=>d.Trusted).ThenBy(d=>d.Transport=="usb"?0:1).First()).ToList();
            try { await AddDirectDevicesAsync(found); }
            catch (Exception e) when (e is IOException or InvalidOperationException or TimeoutException or OperationCanceledException or JsonException or System.ComponentModel.Win32Exception or System.Net.NetworkInformation.NetworkInformationException) { }
            if (busy) return;
            if (found.Count == devices.Count && deviceWarning is null && found.All(devices.Contains))
                return;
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
            if (deviceWarning is not null) PostDesktopNotice("device-discovery",DesktopNoticeKind.Warning,deviceWarning,
                () => { _ = RefreshDevicesAsync(); },"Refresh");
            else ClearDesktopNotice("device-discovery");
            if (!busy)
            {
                if (!ReferenceEquals(previousRows, devices) || deviceWarning != lastWarning) RenderDevices();
                else UpdateActions();
            }
        }
    }

    /// Installed smoke test of the Apple ID UI path (CI only). It uses the
    /// packaged engine with a synthetic account and in-memory preferences.
    /// Every prompt is cancelled. On a runner with no ADI profile, the first
    /// prompt is the local ADI consent, which comes before any Apple request.
    private static string SettingsFingerprint() => File.Exists(PreferencesPath)
        ? Convert.ToHexString(System.Security.Cryptography.SHA256.HashData(File.ReadAllBytes(PreferencesPath))) : "absent";

    private static T? Descendant<T>(DependencyObject root) where T : DependencyObject
    {
        for (int i = 0; i < VisualTreeHelper.GetChildrenCount(root); i++)
        {
            var child = VisualTreeHelper.GetChild(root, i);
            if (child is T found) return found;
            if (Descendant<T>(child) is { } nested) return nested;
        }
        return null;
    }

    /// Installed startup test (CI only, --startup-test): real saved settings,
    /// with device discovery, Apple TV and update checks held pending.
    // l10n-exempt-begin smoke tests: CI and developer output, never shown to users
    internal async Task StartupSmokeAsync(int expected, bool unreadable)
    {
        static void Require(bool ok, string what)
        {
            if (!ok) throw new InvalidOperationException("Startup test: " + what);
        }
        int Rows() => accountList.Items.OfType<RefractionTile>().Count(tile => tile.Tag is Account);
        Require(Rows() == expected && preferences.Accounts.Count == expected,
                $"{Rows()} of {expected} remembered Apple IDs shown at launch");
        Require(StartupTestGate is { IsCompleted: false }, "device discovery should still be pending");
        var shown = await Task.WhenAny(sessionsShown.Task, Task.Delay(TimeSpan.FromSeconds(45)));
        Require(shown == sessionsShown.Task, "session status was not restored while device discovery was pending");
        Require(Rows() == expected, "remembered Apple IDs after session status");
        // Upgrade test: Apple IDs with a saved session from the previous
        // candidate are shown signed in, the others signed out; none offers
        // recovery at startup.
        int signedIn = 0;
        int.TryParse(Environment.GetEnvironmentVariable("ZAG_STARTUP_SIGNED_IN"), out var expectedSignedIn);
        foreach (var tile in accountList.Items.OfType<RefractionTile>().Where(tile => tile.Tag is Account))
        {
            bool valid = AccountMenu.Authenticated(((Account)tile.Tag).Expires, DateTimeOffset.UtcNow);
            if (valid) signedIn++;
            var menu = AccountMenu.Actions(valid).Select(action => T(AccountMenu.Title(action)));
            Require(tile.ContextMenu.Items.OfType<MenuItem>().Select(item => (string)item.Header).SequenceEqual(menu),
                    "an account keeps the menu for its saved session");
        }
        Require(signedIn == expectedSignedIn, $"{signedIn} of {expectedSignedIn} saved sessions restored after the upgrade");
        if (expected > 5)
        {
            UpdateLayout();
            Require(Descendant<ScrollViewer>(accountList) is { ScrollableHeight: > 0 }
                    && accountList.ActualHeight <= AccountStartup.ListMaxHeight + 1, "the Apple ID list scrolls");
            Require(addAccountCommand.IsVisible && addAccountCommand.TranslatePoint(
                        new Point(0, addAccountCommand.ActualHeight), accountList).Y <= AccountStartup.ListMaxHeight + 120,
                    "account controls stay directly below the list");
        }
        if (unreadable)
        {
            Require(preferencesState == PreferencesFile.State.Unreadable, "unreadable settings detected");
            SavePreferences();
        }
        Console.Error.WriteLine($"PASS: startup shows {expected} remembered Apple ID(s) immediately, {signedIn} signed in; sessions restored while discovery is pending"
            + (unreadable ? "; unreadable settings kept" : ""));
    }

    internal async Task AccountSmokeAsync()
    {
        static void Require(bool ok, string what)
        {
            if (!ok) throw new InvalidOperationException("Account smoke test: " + what);
        }
        string[] Menu(int row) => ((FrameworkElement)accountList.Items[row]).ContextMenu.Items
            .OfType<MenuItem>().Select(item => (string)item.Header).ToArray();
        string[] Expected(bool signedIn) => AccountMenu.Actions(signedIn).Select(a => T(AccountMenu.Title(a))).ToArray();

        var savedSettings = SettingsFingerprint();
        var email = $"zag-smoke-{Guid.NewGuid():N}@example.invalid";
        preferences.Accounts = [email];
        preferences.Active = email;
        // Real session status from the packaged engine, then the real rows.
        // This is the path that crashed at launch with a remembered account.
        await RefreshSessionsAsync();
        Require(accountList.Items.Count == 1 && Menu(0).SequenceEqual(Expected(false)), "signed-out account menu");
        accounts = [new Account(email, "", DateTimeOffset.UtcNow.AddDays(1).ToUnixTimeSeconds())];
        foreach (var theme in new[] { "Light", "Dark" })
        {
            preferences.Theme = theme;
            ApplyTheme();
            RenderAccounts();
            Require(Menu(0).SequenceEqual(Expected(true)), "signed-in account menu (" + theme + ")");
        }

        // The sign-in dialog itself can be created, shown and closed.
        var dialog = new CredentialDialog(this, T, null, true, preferences.Accounts);
        dialog.Show();
        dialog.UpdateLayout();
        Require(dialog.IsLoaded, "Apple ID dialog did not load");
        dialog.Close();

        // + Apple ID through the real button and command handler.
        bool installationUi = false;
        var prompts = new List<string>();
        smokePrompt = prompt =>
        {
            prompts.Add(prompt.Text("message"));
            installationUi |= progress.Visibility == Visibility.Visible;
            return Task.FromResult<string?>(null);
        };
        try
        {
            var peer = new System.Windows.Automation.Peers.ButtonAutomationPeer(addAccountCommand);
            ((System.Windows.Automation.Provider.IInvokeProvider)peer.GetPattern(
                System.Windows.Automation.Peers.PatternInterface.Invoke)!).Invoke();
            var wait = Stopwatch.StartNew();
            do
            {
                await Task.Delay(100);
                installationUi |= progress.Visibility == Visibility.Visible;
            } while ((busy || prompts.Count == 0) && wait.Elapsed < TimeSpan.FromSeconds(90));
        }
        finally
        {
            smokePrompt = null;
        }
        Require(prompts.Count > 0, "+ Apple ID never reached a sign-in prompt");
        Require(!busy, "+ Apple ID did not finish after Cancel");
        Require(!installationUi && progress.Visibility != Visibility.Visible,
                "+ Apple ID showed installation progress or Cancel installation");
        Require(preferences.Accounts.SequenceEqual([email]) && preferences.Active == email,
                "cancelling sign-in changed the remembered accounts");

        // The packaged recovery mode answers without changing anything when
        // the Apple ID has no saved device; the offer sheet can be created.
        var recovery = await RunEngineAsync(["adi-recover", "--account", email]);
        Require(!recovery.Flag("recovered") && recovery.Text("reason") == "no_profile", "authentication device recovery mode");
        var offer = new ChoiceSheet(this, T, AdiRecovery.Title, T(AdiRecovery.Explanation), [(AdiRecovery.Title, "recover")]);
        offer.Show();
        offer.UpdateLayout();
        Require(offer.IsLoaded, "recovery offer did not load");
        offer.Close();

        await RecoverySmokeAsync(email);
        ContinuationSmoke();

        // Sign Out keeps the account; the window is still alive afterwards.
        await SignOutAsync(email, forget: false);
        Require(preferences.Accounts.SequenceEqual([email]) && preferences.Active == email, "Sign Out removed the account");
        Require(progress.Visibility != Visibility.Visible, "Sign Out showed installation progress");
        Require(SettingsFingerprint() == savedSettings, "the smoke test changed the user's saved settings");
        Console.Error.WriteLine("PASS: account UI smoke test (" + prompts.Count + " prompt(s) cancelled; user settings untouched)");
    }

    /// Installed continuation smoke test (CI only): the engine's continuation
    /// messages, replayed, show the localised finishing status with a Cancel
    /// link during the wait, keep the window responsive, and clear afterwards.
    private void ContinuationSmoke()
    {
        static void Require(bool ok, string what)
        {
            if (!ok) throw new InvalidOperationException("Continuation smoke test: " + what);
        }
        static JsonElement Message(string json) => JsonDocument.Parse(json).RootElement.Clone();
        Require(progress.Visibility != Visibility.Visible, "progress shown before the wait");
        ObserveProgress(Message("{\"type\":\"auth_continuation\",\"phase\":\"scheduled\",\"status\":503,\"delay\":10,\"retry_after\":\"absent\"}"));
        UpdateLayout();
        Require(status.Text == T("Verification accepted. Finishing sign-in…") && progressLabel.Text == status.Text,
                "finishing status not shown");
        Require(progress.Visibility == Visibility.Visible && cancelText.Text == T("Cancel"), "Cancel not offered during the wait");
        ObserveProgress(Message("{\"type\":\"auth_continuation\",\"phase\":\"resuming\"}"));
        ObserveProgress(Message("{\"type\":\"auth_continuation\",\"phase\":\"outcome\",\"outcome\":\"signed_in\",\"status\":null}"));
        Require(progress.Visibility != Visibility.Visible && cancelText.Text == T("Cancel installation"), "wait UI not cleared");
        const string unavailable = "Your verification code was accepted, but Apple's sign-in service is temporarily unavailable. Please wait a few minutes and try signing in again.";
        var catalogue = new Localisation();
        foreach (var tag in catalogue.Languages)
        {
            catalogue.Select(tag);
            bool english = tag.StartsWith("en", StringComparison.Ordinal);
            foreach (var phrase in new[] { "Verification accepted. Finishing sign-in…", unavailable })
                Require(english == (catalogue.Get(phrase) == phrase), $"{tag}: untranslated continuation phrase");
        }
        var pt = new Localisation();
        pt.Select("pt-BR");
        Require(pt.Get("Verification accepted. Finishing sign-in…") == "Verificação aceita. Concluindo o início de sessão…",
                "Portuguese finishing status");
        Require(pt.Get("Sign In") == "Iniciar sessão" && pt.Get("Sign Out") == "Encerrar sessão", "Portuguese account terms");
        status.Text = T("Ready");
        Console.Error.WriteLine("PASS: continuation smoke test (finishing status, Cancel during the wait, cleared afterwards, Portuguese)");
        DeveloperRetrySmoke();
    }

    /// Installed developer-access retry smoke test (CI only): the engine's retry
    /// messages, replayed, show the localised retry status with a Cancel link
    /// during the wait and clear afterwards; the phrase is translated everywhere.
    private void DeveloperRetrySmoke()
    {
        static void Require(bool ok, string what)
        {
            if (!ok) throw new InvalidOperationException("Developer retry smoke test: " + what);
        }
        static JsonElement Message(string json) => JsonDocument.Parse(json).RootElement.Clone();
        const string retrying = "Apple's developer service is temporarily unavailable. Zag Loader is retrying automatically…";
        Require(progress.Visibility != Visibility.Visible, "progress shown before the wait");
        ObserveProgress(Message("{\"type\":\"service_retry\",\"phase\":\"scheduled\",\"operation\":\"list-teams\",\"status\":503,\"delay\":10,\"retry_after\":\"absent\"}"));
        UpdateLayout();
        Require(status.Text == T(retrying) && progressLabel.Text == status.Text, "retry status not shown");
        Require(progress.Visibility == Visibility.Visible && cancelText.Text == T("Cancel") && developerRetryWaiting,
                "Cancel not offered during the wait");
        ObserveProgress(Message("{\"type\":\"service_retry\",\"phase\":\"resuming\",\"operation\":\"list-teams\"}"));
        ObserveProgress(Message("{\"type\":\"service_retry\",\"phase\":\"outcome\",\"operation\":\"list-teams\",\"outcome\":\"succeeded\",\"status\":null}"));
        Require(progress.Visibility != Visibility.Visible && cancelText.Text == T("Cancel installation") && !developerRetryWaiting,
                "wait UI not cleared");
        // An unknown operation is ignored, never shown.
        ObserveProgress(Message("{\"type\":\"service_retry\",\"phase\":\"scheduled\",\"operation\":\"submitCSR\",\"status\":503,\"delay\":10,\"retry_after\":\"absent\"}"));
        Require(progress.Visibility != Visibility.Visible && !developerRetryWaiting, "unknown operation shown");
        var catalogue = new Localisation();
        foreach (var tag in catalogue.Languages)
        {
            catalogue.Select(tag);
            Require(tag.StartsWith("en", StringComparison.Ordinal) == (catalogue.Get(retrying) == retrying), $"{tag}: untranslated retry phrase");
        }
        status.Text = T("Ready");
        Console.Error.WriteLine("PASS: developer retry smoke test (retry status, Cancel during the wait, cleared afterwards, 40 catalogues)");
    }

    /// Installed recovery smoke test (CI only). Packaged window, catalogues and
    /// engine; synthetic Apple IDs; the engine's recovery signal is replayed
    /// after a synthetic -29004 failure, so no Apple request is made. Proves:
    /// the offer stays reachable after the modal is dismissed (notice and
    /// menu) and for an Apple ID that is not in the list; a cancelled sign-in
    /// keeps it; a second failure suppresses the modal only; the signed-in
    /// account is unaffected; the full lifecycle and the failure report
    /// survive the recovery operation; Copy Diagnostics names this build's
    /// revision and no Apple ID; Portuguese recovery controls and errors.
    private async Task RecoverySmokeAsync(string signedIn)
    {
        static void Require(bool ok, string what)
        {
            if (!ok) throw new InvalidOperationException("Recovery smoke test: " + what);
        }
        FrameworkElement Row(string email) => accountList.Items.OfType<FrameworkElement>()
            .Single(row => row.Tag is Account account && account.Email == email);
        string[] Menu(string email) => Row(email).ContextMenu.Items.OfType<MenuItem>().Select(item => (string)item.Header).ToArray();
        string[] Expected(bool valid, bool recovery) => AccountMenu.Actions(valid, recovery).Select(a => T(AccountMenu.Title(a))).ToArray();
        DesktopNotice? Notice() => desktopNotices.GetValueOrDefault("operation-result");
        bool NoticeOffers() => Notice() is { Secondary: not null, SecondaryTitle: AdiRecovery.Action };
        async Task Idle(Func<bool> done, string what)
        {
            var wait = Stopwatch.StartNew();
            while ((busy || !done()) && wait.Elapsed < TimeSpan.FromSeconds(90)) await Task.Delay(100);
            Require(!busy && done(), what);
        }
        const string failure = "Apple declined this sign-in at its first step, before checking the password. " +
                               "Apple did not give Zag Loader a reason. Avoid repeated sign-in attempts. (Apple code -29004)";
        Task Fail(string email) => RunOperationAsync(OperationScope.Account, () =>
        {
            sessionEmail = email;
            using (var signal = JsonDocument.Parse("""{"type":"adi_recovery_available"}"""))
                ObserveProgress(signal.RootElement);
            throw new InvalidOperationException(failure);
        });

        var revision = Environment.GetEnvironmentVariable("ZAG_EXPECTED_REVISION");
        Require(BuildRevision.Current != "unknown", "the packaged build does not record its source revision");
        Require(string.IsNullOrEmpty(revision) || revision.StartsWith(BuildRevision.Current, StringComparison.Ordinal),
                "the packaged revision is not the candidate revision");

        var savedAccounts = preferences.Accounts.ToList();
        var savedActive = preferences.Active;
        var savedRows = accounts.ToList();
        var listed = $"zag-recovery-{Guid.NewGuid():N}@example.invalid";
        var absent = $"zag-recovery-{Guid.NewGuid():N}@example.invalid";
        preferences.Accounts = [signedIn, listed];
        // The list shows session rows: the signed-in row and a signed-out one.
        accounts = [.. savedRows.Where(row => row.Email == signedIn), new Account(listed, "", null)];
        RenderAccounts();
        Require(Menu(signedIn).SequenceEqual(Expected(true, false)) && Menu(listed).SequenceEqual(Expected(false, false)),
                "account rows before the recovery test");
        int offers = 0, prompts = 0;
        string? afterRecovery = null;
        smokePrompt = _ => { prompts++; return Task.FromResult<string?>(null); };
        smokeRecoveryFinished = () => afterRecovery = DiagnosticsReport();
        try
        {
            // 1. Listed Apple ID: the modal once, dismissed; notice and menu keep it.
            smokeRecoveryChoice = () => { offers++; return false; };
            await Fail(listed);
            Require(offers == 1, "the automatic offer was not shown");
            Require(recoveryEligible.Contains(listed) && NoticeOffers(), "dismissing the offer removed the notice action");
            Require(Menu(listed).SequenceEqual(Expected(false, true)), "the account menu does not offer recovery after dismissal");
            Require(Menu(signedIn).SequenceEqual(Expected(true, false)), "the signed-in account menu changed");

            // 2. A cancelled sign-in keeps recovery available.
            await SignInAsync(false, listed);
            Require(prompts > 0 && recoveryEligible.Contains(listed) && Menu(listed).SequenceEqual(Expected(false, true)),
                    "cancelling a sign-in removed recovery");

            // 3. Second failure, in Portuguese: no second modal; localised notice, menu and error.
            var portuguese = new Localisation();
            portuguese.Select("pt-BR");
            language.Select("pt-BR");
            try
            {
                await Fail(listed);
                Require(offers == 1, "the automatic offer was shown twice in one session");
                Require(NoticeOffers() && Notice()!.Message == EngineMessage.Translate(failure, portuguese.Get),
                        "the Portuguese failure notice or its recovery action is missing");
                Require(Menu(listed).Contains("Configurar novo dispositivo de autenticação…"), "Portuguese recovery menu item");
            }
            finally
            {
                language.Select(preferences.Language);
                RenderAccounts();
            }

            // 4. Apple ID not in the list: the modal, dismissed; the notice keeps it.
            await Fail(absent);
            Require(offers == 2 && !preferences.Accounts.Contains(absent) && NoticeOffers(),
                    "no recovery for an Apple ID that is not in the list");

            // 5. Accept from the notice (packaged engine: no saved device, nothing changes).
            smokeRecoveryChoice = () => { offers++; return true; };
            afterRecovery = null;
            Notice()!.Secondary!();
            await Idle(() => afterRecovery is not null, "recovery from the notice did not finish");
            Require(!recoveryEligible.Contains(absent), "a resolved Apple ID still offers recovery");
            Require(afterRecovery!.Contains("InvalidOperationException", StringComparison.Ordinal)
                    && afterRecovery.Contains("Apple code -29004", StringComparison.Ordinal),
                    "the failure report did not survive the recovery operation");

            // 6. Accept from the account menu.
            afterRecovery = null;
            Row(listed).ContextMenu.Items.OfType<MenuItem>().Single(item => (string)item.Header == T(AdiRecovery.Action))
                .RaiseEvent(new RoutedEventArgs(MenuItem.ClickEvent));
            await Idle(() => afterRecovery is not null, "recovery from the menu did not finish");
            Require(!recoveryEligible.Contains(listed) && Menu(listed).SequenceEqual(Expected(false, false)),
                    "the menu still offers recovery after it was resolved");
            Require(Menu(signedIn).SequenceEqual(Expected(true, false)), "the signed-in account menu changed");

            // 7. Copy Diagnostics: revision and the whole lifecycle, no Apple ID.
            var report = DiagnosticsReport();
            Require(report.Contains("\nRevision " + BuildRevision.Current + "\n", StringComparison.Ordinal), "Copy Diagnostics revision");
            Require(!report.Contains('@'), "an Apple ID appeared in Copy Diagnostics");
            var lifecycle = report[(report.IndexOf("\nRecovery:\n", StringComparison.Ordinal) + 11)..]
                .Split('\n', StringSplitOptions.RemoveEmptyEntries).Select(line => line[(line.IndexOf(" ms ", StringComparison.Ordinal) + 4)..]);
            string[] expected =
            [
                "recovery_available", "recovery_presented source=automatic", "recovery_dismissed source=automatic",
                "recovery_suppressed reason=already_presented",
                "recovery_available", "recovery_presented source=automatic", "recovery_dismissed source=automatic",
                "recovery_presented source=notice", "recovery_accepted source=notice", "recovery_outcome result=no_profile",
                "recovery_presented source=menu", "recovery_accepted source=menu", "recovery_outcome result=no_profile",
            ];
            Require(lifecycle.SequenceEqual(expected), "recovery lifecycle in Copy Diagnostics:\n" + string.Join("\n", lifecycle));
        }
        finally
        {
            smokePrompt = null;
            smokeRecoveryChoice = null;
            smokeRecoveryFinished = null;
            preferences.Accounts = savedAccounts;
            preferences.Active = savedActive;
            accounts = savedRows;
            ClearDesktopNotice("operation-result");
            RenderAccounts();
        }

        // 8. Every packaged catalogue carries the recovery and authentication phrases.
        var catalogue = new Localisation();
        foreach (var tag in catalogue.Languages)
        {
            catalogue.Select(tag);
            bool english = tag is "en" or "en-US";
            foreach (var phrase in new[] { AdiRecovery.Action, AdiRecovery.Title, AdiRecovery.Explanation, AdiRecovery.Ready,
                                           AdiRecovery.Recent, AdiRecovery.Limit, "Copy Diagnostics", "Dismiss" })
                Require(english == (catalogue.Get(phrase) == phrase), $"{tag}: untranslated recovery phrase");
            Require(english == (EngineMessage.Translate(failure, catalogue.Get) == failure), $"{tag}: untranslated -29004 message");
            Require(EngineMessage.Translate(failure, catalogue.Get).Contains("-29004", StringComparison.Ordinal), $"{tag}: Apple code lost");
        }
        Require(catalogue.Languages.Length >= 40, "packaged catalogues missing");
        var pt = new Localisation();
        pt.Select("pt-BR");
        Require(pt.Get(AdiRecovery.Action) == "Configurar novo dispositivo de autenticação…" &&
                pt.Get("Include Zag Containers") == "Incluir Zag Containers" &&
                EngineMessage.Translate(failure, pt.Get) == "A Apple recusou este início de sessão na primeira etapa, antes de verificar a senha. " +
                    "A Apple não informou um motivo ao Zag Loader. Evite tentativas repetidas de início de sessão. (código Apple -29004)",
                "Portuguese recovery control or authentication error");
        Console.Error.WriteLine($"PASS: recovery smoke test ({offers} offers; notice, menu, unlisted Apple ID, suppression, " +
                                $"lifecycle and revision {BuildRevision.Current}; {catalogue.Languages.Length} catalogues)");
    }

    internal async Task CaptureSmokeAsync(string directory)
    {
        // Only used with empty in-memory preferences and synthetic data.
        capturing = true;
        Directory.CreateDirectory(directory);
        installEnabled = true;
        preferences.Active = "sample@example.invalid";
        accounts = [new Account(preferences.Active, "", DateTimeOffset.UtcNow.AddDays(1).ToUnixTimeSeconds())];
        devices = [new Device("fixture", "usb", "iPad11,6", "iPad", "26.7.3", true, true),
                   new Device("fixture2", "network", "iPhone15,2", "iPhone", "26.7", true, false)];
        foreach (var theme in new[] { "Light", "Dark" })
#if VISUAL_REVIEW
        foreach (var scale in new[] { 2.0, 1.5, 1.0 })
#else
        foreach (var scale in new[] { 1.0, 1.5 })
#endif
        {
            preferences.Theme = theme;
            Width = scale == 1.5 ? 930 : 1190;
            Height = scale == 1.5 ? 650 : 800;
            ApplyTheme();
            Render();
            var original = deviceList.Items[0];
            RenderDevices();
            if (!ReferenceEquals(original, deviceList.Items[0])) throw new InvalidOperationException("Unstable device row");
            if (deviceList.SelectedItem is null && deviceList.Items.Count > 0) deviceList.SelectedIndex = 0;
            await Task.Delay(350);
            UpdateLayout();
            if (deviceList.SelectedItem is RefractionTile tile) tile.ApplyTemplate();
            official.ApplyTemplate();
            UpdateLayout();
            var image = new RenderTargetBitmap((int)(ActualWidth * scale), (int)(ActualHeight * scale),
                96 * scale, 96 * scale, PixelFormats.Pbgra32);
            if (deviceList.SelectedItem is not RefractionTile selectedTile ||
                selectedTile.Template.FindName("Ring", selectedTile) is not SelectionRing { IsVisible: true } ||
                official.Template.FindName("Face", official) is not Border)
                throw new InvalidOperationException("Missing Refraction selection or action template");
            image.Render(this);
            var encoder = new PngBitmapEncoder();
            encoder.Frames.Add(BitmapFrame.Create(image));
            using (var output = File.Create(Path.Combine(directory, $"{theme}-{scale*100:0}.png")))
                encoder.Save(output);
            if (scale == 1.0) await CaptureContainersSwitch(Path.Combine(directory, "switch"), theme);
#if VISUAL_REVIEW
            if (scale == 2) await CaptureSheets(directory,theme,selectedTile);
#endif
        }
    }

    // The Local Zag Store row in each Include Zag Containers state, at 2x, for comparison
    // with macOS. Synthetic state only; written to a subfolder (the smoke test counts four
    // window captures).
    private async Task CaptureContainersSwitch(string directory, string theme)
    {
        Directory.CreateDirectory(directory);
        var device = selected;
        var saved = preferences.Containers;
        var states = new (string Name, bool Containers, bool? Detected, Device? Target)[]
        {
            ("off", false, null, device), ("on", true, null, device), ("detected-containers", false, true, device),
            ("disabled-appletv", true, null, new Device("fixture-tv", "tvos", "AppleTV11,1", "Apple TV", "26.7", true, false))
        };
        foreach (var state in states)
        {
            preferences.Containers = state.Containers;
            detectedContainers = state.Detected;
            selected = state.Target;
            RefreshContainersOption();
            await Task.Delay(700);
            UpdateLayout();
            double w = containersPanel.ActualWidth, h = containersPanel.ActualHeight;
            var visual = new DrawingVisual();
            using (var context = visual.RenderOpen())
            {
                context.DrawRectangle((Brush)Application.Current.Resources["CanvasColor"], null, new Rect(0, 0, w + 24, h + 24));
                context.DrawRectangle(new VisualBrush(containersPanel) { Stretch = Stretch.None, AlignmentX = AlignmentX.Left, AlignmentY = AlignmentY.Top },
                                      null, new Rect(12, 12, w, h));
            }
            var image = new RenderTargetBitmap((int)((w + 24) * 2), (int)((h + 24) * 2), 192, 192, PixelFormats.Pbgra32);
            image.Render(visual);
            var encoder = new PngBitmapEncoder();
            encoder.Frames.Add(BitmapFrame.Create(image));
            using var output = File.Create(Path.Combine(directory, $"{theme}-{state.Name}.png"));
            encoder.Save(output);
        }
        preferences.Containers = saved;
        detectedContainers = null;
        selected = device;
        RefreshContainersOption();
    }

    // l10n-exempt-end
    private static bool ValidDeviceId(string id) =>
        Regex.IsMatch(id, @"\A(?:[0-9A-Fa-f]{40}|[0-9A-Fa-f]{8}-[0-9A-Fa-f]{16})\z");

    /// Remembered accounts are rendered at once; the engine's session status
    /// only adds details afterwards and never removes an account. A newer
    /// refresh discards an older reply.
    private async Task RefreshSessionsAsync()
    {
        var remembered = preferences.Accounts.ToList();
        var generation = sessionRefresh.Next();
        accounts = ToAccounts(AccountStartup.Keeping(remembered, accounts.Select(a => new AccountStartup.Row(a.Email, a.Team, a.Expires))));
        RenderAccounts();
        try
        {
            if (remembered.Count == 0)
                return;
            JsonElement response;
            try { response = await Engine.SessionsAsync(remembered); }
            catch (Exception error) when (error is IOException or InvalidOperationException or JsonException or
                                            OperationCanceledException or System.ComponentModel.Win32Exception)
            {
                if (!sessionRefresh.IsCurrent(generation)) return;
                status.Text = T("Could not read local Apple ID sessions.");
                accounts = ToAccounts(AccountStartup.Remembered(remembered));
                RenderAccounts();
                return;
            }
            if (!sessionRefresh.IsCurrent(generation))
                return;
            if (response.ValueKind != JsonValueKind.Array)
                status.Text = T("Could not read local Apple ID sessions.");
            accounts = ToAccounts(AccountStartup.WithSessions(remembered, response));
            RenderAccounts();
        }
        finally { sessionsShown.TrySetResult(); }
    }

    private static List<Account> ToAccounts(IEnumerable<AccountStartup.Row> rows) =>
        rows.Select(row => new Account(row.Email, row.Team, row.Expires)).ToList();

    private void ReportPreferencesProblem()
    {
        var message = preferencesState switch
        {
            PreferencesFile.State.Unreadable => PreferencesFile.UnreadableMessage,
            PreferencesFile.State.Unavailable => PreferencesFile.UnavailableMessage,
            _ => null
        };
        if (message is null || isolatedPreferences) return;
        status.Text = T(message);
        if (StartupTestGate is null)
            Question.Show(this, T(message), "Zag Loader", MessageBoxButton.OK, MessageBoxImage.Warning, MessageBoxResult.OK);
        else
            Console.Error.WriteLine("Startup test: settings problem reported (" + preferencesState + ")"); // l10n-exempt test output
    }

    private Task RunOperationAsync(Func<Task> execute) => RunOperationAsync(OperationScope.Device, execute);

    private async Task RunOperationAsync(OperationScope scope, Func<Task> execute, bool preserveDiagnostics = false)
    {
        if (busy)
            return;
        busy = true;
        operationScope = scope;
        string priorStatus = status.Text;
        bool operationFailed = false, promptCancelled = false;
        ClearDesktopNotice("operation-result");
        if (!preserveDiagnostics)
        {
            diagnosticText = "";
            authTimeline.Clear();
        }
        recoveryAccount = null;
        copyDiagnostics.Visibility = Visibility.Collapsed;
        if (OperationUi.ShowsInstallationProgress(scope))
        {
            progressLabel.Text = T("Preparing…");
            progress.Visibility = Visibility.Visible;
            progress.IsIndeterminate = true;
        }
        UpdateActions();
        try
        {
            if (OperationUi.WaitsForDeviceDiscovery(scope))
            {
                var wait = System.Diagnostics.Stopwatch.StartNew();
                while (probing && wait.Elapsed < TimeSpan.FromSeconds(50)) await Task.Delay(50);
                if (probing) throw new InvalidOperationException("Device discovery is still finishing. Retry the operation.");
            }
            await execute();
        }
        catch (Engine.CancelledException) when (scope != OperationScope.Installation)
        {
            promptCancelled = true;
            status.Text = T("Operation cancelled");
        }
        catch (CredentialPromptCancelledException)
        {
            // No credentials were submitted to the engine. Returning from
            // the account dialog is not an authentication or engine failure.
            promptCancelled = true;
            status.Text = priorStatus;
        }
        catch (Exception error) when (error is IOException or InvalidOperationException or UnauthorizedAccessException
                                       or JsonException or OperationCanceledException or System.ComponentModel.Win32Exception)
        {
            operationFailed = true;
            status.Text = error is OperationCanceledException ? T("The helper did not respond in time.") : EngineMessage.Translate(error.Message, T);
            // Diagnostics: whether this window changed the engine's message.
            authTimeline.App("engine_message", ("terms_adjusted", Engine.LastFailureAdjusted),
                ("translated", status.Text != error.Message), ("apple_text_in_status", false));
            diagnosticText = (diagnosticText.StartsWith(DiagnosticsHeader(),StringComparison.Ordinal) ? diagnosticText : DiagnosticsHeader() + diagnosticText)
                             + error.GetType().Name;
            foreach (Match step in Regex.Matches(error.Message, @"(?:lookup|(?:reauth-)?srp-(?:init|complete)|verification-request|code-submission|apptokens|teams) [1-5]\d\d|Apple code -?\d{1,10}|[a-z_]+\.py:\d{1,6}"))
                if (diagnosticText.Length < 2048) diagnosticText += "\n" + step.Value;
            // The ordered ADI / sign-in timeline: phases, times and status codes only.
            if (!authTimeline.IsEmpty) diagnosticText += "\nTimeline:\n" + authTimeline.Text;
            copyDiagnostics.Visibility = Visibility.Visible;
        }
        catch (Exception error) when (error is not (OutOfMemoryException or StackOverflowException))
        {
            // Any other failure ends this operation with a report; it never
            // closes the application.
            operationFailed = true;
            ReportUnexpected(error);
        }
        finally
        {
            string? noticeRecovery = null;
            if (operationFailed && recoveryAccount is { } signalled)
            {
                if (recoveryEligible.Add(signalled)) recoveryLog.Add("recovery_available");
                noticeRecovery = AdiRecovery.NoticeAccount(operationFailed, signalled, recoveryEligible);
            }
            else if (!operationFailed && !promptCancelled && sessionEmail is { } succeeded)
                recoveryEligible.Remove(succeeded); // signed in: nothing to recover (a cancelled prompt keeps it)
            newAccount = false;
            sessionEmail = null;
            automaticSessionAccount = null;
            busy = false;
            EndContinuationProgress();
            progress.Visibility = Visibility.Collapsed;
            FinishDesktopOperation(priorStatus,operationFailed,noticeRecovery);
            if (noticeRecovery is not null) RenderAccounts();
            if (desktopNotices.ContainsKey("operation-result"))
            {
                status.Text = T("Ready");
                copyDiagnostics.Visibility = operationFailed ? Visibility.Visible : Visibility.Collapsed;
            }
            UpdateActions();
        }
        var offer = recoveryAccount;
        recoveryAccount = null;
        switch (AdiRecovery.Decide(operationFailed, offer, recoveryOffered))
        {
            case AdiRecovery.Presentation.Automatic:
                recoveryOffered.Add(offer!);
                await OfferAdiRecoveryAsync(offer!, AdiRecovery.Source.Automatic);
                break;
            case AdiRecovery.Presentation.Suppressed:
                // Shown once per session; the notice and the menu still offer it.
                recoveryLog.Add("recovery_suppressed", ("reason", "already_presented"));
                break;
        }
    }

    private string DiagnosticsHeader() =>
        "Zag Loader " + VersionLabel(CurrentVersion.ToString(3),CurrentVersion.Revision) + " Windows\nRevision " + BuildRevision.Current + "\n";

    /// Copy Diagnostics: the failure report and this session's recovery lifecycle.
    private static string AuthHistoryPath => Path.Combine(UserDirectory, "Diagnostics", "auth-history.jsonl");

    private string DiagnosticsReport()
    {
        var report = diagnosticText.Length > 0 ? diagnosticText : DiagnosticsHeader();
        // Earlier launches: the bounded, sanitised history, read only when copying.
        var history = AuthTimeline.HistoryText(AuthHistoryPath);
        report = report.TrimEnd('\n') + "\nEarlier sign-in history (this PC, newest last):\n" + (history.Length > 0 ? history : "none") + "\n";
        // Recovery stays the last section.
        return recoveryLog.IsEmpty ? report : report.TrimEnd('\n') + "\nRecovery:\n" + recoveryLog.Text;
    }

    private Task<JsonElement> RunEngineAsync(IEnumerable<string> arguments, Action<JsonElement>? observe = null) =>
        Engine.RunAsync(arguments, PromptAsync, message =>
        {
            ObserveProgress(message);
            observe?.Invoke(message);
        }, analytics);

    /// True while the progress area is shown for a post-verification continuation.
    private bool continuationProgress;
    private TextBlock cancelText = null!;
    private FrameworkElement? cancelLink;

    /// The visible text and the screen-reader name always say the same.
    private void SetCancelLabel(string key)
    {
        cancelText.Text = T(key);
        if (cancelLink is not null) AutomationProperties.SetName(cancelLink, cancelText.Text);
    }
    /// The running operation, for prompt titles (installation wording only while installing).
    private OperationScope operationScope = OperationScope.Installation;

    /// Apple accepted the code; the engine waits once before finishing sign-in.
    /// The progress area (and its Cancel link) is shown for the wait.
    private void ObserveContinuation(JsonElement message)
    {
        switch (message.Text("phase"))
        {
            case "scheduled" or "resuming":
                status.Text = T("Verification accepted. Finishing sign-in…");
                if (progress.Visibility != Visibility.Visible)
                {
                    continuationProgress = true;
                    SetCancelLabel("Cancel");
                    progress.IsIndeterminate = true;
                    progress.Visibility = Visibility.Visible;
                }
                if (continuationProgress) progressLabel.Text = status.Text;
                break;
            case "declined" or "outcome":
                EndContinuationProgress();
                break;
        }
    }

    /// True while the engine waits to repeat a developer-access request once.
    private bool developerRetryWaiting;

    private void ObserveDeveloperRetry(JsonElement message)
    {
        if (message.Text("operation") is not ("apptokens" or "list-teams")) return;
        switch (message.Text("phase"))
        {
            case "scheduled" or "resuming":
                developerRetryWaiting = true;
                status.Text = T("Apple's developer service is temporarily unavailable. Zag Loader is retrying automatically…");
                if (progress.Visibility != Visibility.Visible)
                {
                    continuationProgress = true;
                    SetCancelLabel("Cancel");
                    progress.IsIndeterminate = true;
                    progress.Visibility = Visibility.Visible;
                }
                if (continuationProgress) progressLabel.Text = status.Text;
                break;
            case "declined" or "outcome":
                developerRetryWaiting = false;
                EndContinuationProgress();
                break;
        }
    }

    private void EndContinuationProgress()
    {
        if (!continuationProgress) return;
        continuationProgress = false;
        progress.Visibility = Visibility.Collapsed;
        SetCancelLabel("Cancel installation");
    }

    private void ObserveProgress(JsonElement message)
    {
        authTimeline.Observe(message);
        if (message.Text("type") == "auth_continuation")
            ObserveContinuation(message);
        if (message.Text("type") == "service_retry")
            ObserveDeveloperRetry(message);
        if (message.Text("type") == "adi_recovery_available" && sessionEmail is { } submitted)
            recoveryAccount = submitted;
        var phase = message.Text("phase");
        if (diagnosticText.Length < 1024)
        {
            if (message.Text("type") == "session_diagnostic" && phase is
                "credentials_keep" or "credentials_no_keep" or "keychain_found" or "keychain_missing" or
                "keychain_invalid" or "keychain_write" or "keychain_readback" or "developer_authenticated" or
                "session_saved" or "session_not_saved")
                diagnosticText += phase.Replace("keychain", "credential_store") + "\n";
            if (message.Text("type") == "certificate_diagnostic" && phase is
                "initial inventory" or "after Apple refusal" or "after accepted request")
                diagnosticText += $"Certificates {phase}, pending={message.Flag("pending")}, primary={message.Flag("primary")}\n";
            if (message.Text("type") == "handoff_phase" && phase is
                "delivering" or "awaiting_app" or "transferring_account" or "transferring_identity" or
                "awaiting_confirmation" or "awaiting_replacement_approval" or "replacing_identity" or
                "awaiting_pairing" or "preparing_pairing" or "awaiting_pairing_validation" or "pairing_staged")
                diagnosticText += phase + "\n";
        }
        if (message.Text("type") == "progress")
        {
            var stage = message.Text("stage");
            if (stage is "preflight" or "authentication" or "provisioning" or "signing" or "installation" or "handoff")
                if (!diagnosticText.EndsWith(stage + "\n") && diagnosticText.Length < 1024) diagnosticText += stage + "\n";
            status.Text = T(stage switch
            {
                "installation" => "Installing on device…",
                "handoff" => "Setting up signing…",
                "preflight" => "Checking installation…",
                "signing" => "Signing app…",
                "download" => "Downloading Zag Store…",
                "authentication" => "Signing in…",
                "provision" or "provisioning" => "Preparing provisioning profiles…",
                _ => stage.Replace('_', ' ')
            });
            var percent = message.Field("percent");
            progress.IsIndeterminate = percent.ValueKind != JsonValueKind.Number;
            if (!progress.IsIndeterminate)
                progress.Value = Math.Clamp(percent.GetDouble(), 0, 100);
            progressLabel.Text = status.Text + (progress.IsIndeterminate ? "" : $"  {progress.Value:0}%");
        }
        if (message.Text("type") == "handoff_phase")
        {
            status.Text = T(message.Text("phase") switch
            {
                "delivering" => "Preparing Signing Setup…",
                "awaiting_app" => "Open Zag Store on your device",
                "transferring_account" => "Transferring Apple ID",
                "transferring_identity" => "Transferring signing identity",
                "awaiting_confirmation" => "Verifying signing identity on your device",
                "awaiting_replacement_approval" => "Approve signing identity replacement on your device",
                "replacing_identity" => "Replacing signing identity",
                "awaiting_pairing" => "Checking installation pairing",
                "preparing_pairing" => "Preparing dedicated pairing",
                "awaiting_pairing_validation" => "Pairing confirmation pending",
                "pairing_staged" => "Enable LocalDevVPN on your device",
                _ => "Setting up signing…"
            });
            progress.IsIndeterminate = true;
            progressLabel.Text = status.Text;
        }
    }

    /// An unexpected exception, shown in place of a crash. Copy Diagnostics
    /// gets the exception type and stack frames (code locations only, no
    /// message text, which could carry data) and the sign-in timeline.
    internal void ReportUnexpected(Exception error)
    {
        status.Text = T("Unexpected Zag Loader engine failure.");
        var frames = string.Join("\n", (error.StackTrace ?? "").Split('\n').Select(line => line.Trim()).Take(12));
        diagnosticText = DiagnosticsHeader() +
                         diagnosticText + error.GetType().FullName + "\n" + frames;
        if (!authTimeline.IsEmpty) diagnosticText += "\nTimeline:\n" + authTimeline.Text;
        copyDiagnostics.Visibility = Visibility.Visible;
    }

    private Task<string?> PromptAsync(JsonElement prompt)
    {
        if (smokePrompt is { } smokeAnswer)
            return smokeAnswer(prompt);
        var message = prompt.Text("message");
        var confirmation = prompt.Text("confirmation");
        if (!string.IsNullOrEmpty(confirmation))
        {
            // The running operation's own title and the engine's action (as on macOS).
            var confirm = new ChoiceSheet(this, T, Confirmations.Title(confirmation, operationScope),
                EngineMessage.Translate(message, T), [(Confirmations.Action(prompt.Text("action")), confirmation)]);
            return Task.FromResult(confirm.ShowDialog() == true && confirm.Answer == confirmation ? confirmation : null);
        }
        if (message == SessionReuse.Prompt && prompt.Flag("secure") && automaticSessionAccount is { } reuse)
        {
            // Answered once per operation, exactly like macOS.
            automaticSessionAccount = null;
            sessionEmail = reuse;
            return Task.FromResult<string?>(SessionReuse.Reply(reuse));
        }
        if (message is "Apple ID session credentials: " or "Apple ID credentials: " or "Apple ID session: ")
        {
            var login = new CredentialDialog(this, T, newAccount ? null : sessionEmail ?? preferences.Active,
                                             message != "Apple ID session: ", sessionEmail == null ? preferences.Accounts : []);
            try
            {
                if (login.ShowDialog() != true)
                    return Task.FromResult<string?>(null);
                var email = login.Email.Trim();
                // Diagnostics: the typed Apple ID's shape, never the address.
                authTimeline.App("apple_id_typed", ("outer_whitespace", login.Email != email),
                    ("uppercase", email != email.ToLowerInvariant()), ("ascii", email.All(char.IsAscii)));
                if (!ValidEmail(email))
                    throw new InvalidOperationException(T("Enter a valid Apple ID email address."));
                sessionEmail = email;
                string reply = message switch
                {
                    "Apple ID session: " => JsonSerializer.Serialize(new { email, keep = login.Keep }),
                    "Apple ID credentials: " => JsonSerializer.Serialize(new { email, password = login.Password }),
                    _ => JsonSerializer.Serialize(new { email, password = login.Password, keep = login.Keep })
                };
                return Task.FromResult<string?>(reply);
            }
            finally { login.ClearPassword(); }
        }
        if (message == "Apple verification code: " || message.StartsWith("Apple verification options:", StringComparison.Ordinal))
        {
            var verification = new VerificationDialog(this, T, message);
            string? choice = verification.ShowDialog() == true ? verification.Answer : null;
            verification.ClearPassword();
            return Task.FromResult(choice);
        }
        Task<string?> Choose(string title, string detail, IEnumerable<(string, string)> options, bool revoke = false)
        {
            var sheet = new ChoiceSheet(this, T, title, detail, options, revoke);
            return Task.FromResult(sheet.ShowDialog() == true ? sheet.Answer : null);
        }
        if (message == "Existing development certificate (.p12): ")
        {
            var picker = new OpenFileDialog { Title = T("Import Certificate"), CheckFileExists = true,
                Filter = "PKCS#12 (*.p12, *.pfx)|*.p12;*.pfx" };
            return Task.FromResult(picker.ShowDialog(this) == true ? picker.FileName : null);
        }
        var lines = message.Split('\n');
        if (lines[0] == "Apple certificate replacement:")
        {
            var options = new List<(string, string)>();
            foreach (var line in lines.Skip(1))
            {
                var fields = line.Split('\t');
                if (fields.Length != 4 || fields[0] != options.Count.ToString() || options.Count >= 64)
                    throw new InvalidOperationException(T("Invalid replacement certificate inventory"));
                options.Add(($"{fields[1]}\n{T("Expires {0}").Replace("{0}",fields[2])}\n{T("Serial ending {0}").Replace("{0}",fields[3])}", "revoke:" + fields[0]));
            }
            return Choose("Replace development certificate", "No matching signing key was found for this Apple ID’s existing development certificates. Choose a certificate to replace.", options, true);
        }
        if (lines[0] is "Select your Personal Team by number, or Enter to cancel:" or
            "Select Personal Team by number:" or "Choose a Personal Team by number:")
            return Choose("Personal Team", "Choose your Personal Team", lines.Skip(1).Select((line, i) =>
                line.StartsWith($"{i+1}. ", StringComparison.Ordinal)
                    ? (line[(line.IndexOf(' ') + 1)..], (i+1).ToString())
                    : throw new InvalidOperationException(T("Invalid Personal Team selection"))));
        if (message is "Apple existing certificate options: " or "Apple development certificate choice: " or
            "Apple development certificate recovery: " or "Apple pending certificate recovery: " or
            "Apple pending certificate retry: ")
        {
            var pending = message.StartsWith("Apple pending", StringComparison.Ordinal);
            var options = new List<(string, string)>();
            if (message != "Apple pending certificate retry: ")
                options.Add((message == "Apple existing certificate options: " ? "Import Certificate (.p12)…" : "Import Certificate", "import"));
            if (pending) options.Add(("Retry with the same key", "retry"));
            if (message == "Apple development certificate choice: ") options.Add(("Create Certificate", "create"));
            if (message == "Apple existing certificate options: ") options.Add(("Create a New Certificate on This PC", "continue"));
            // Identity continuity: a Zag Store copy set up from another computer
            // keeps that computer's certificate and refuses a different one.
            return Choose("Signing Identity", pending ? "Apple has not confirmed the earlier certificate request."
                : message == "Apple existing certificate options: "
                    ? "Apple already lists a development certificate for this Personal Team, but this PC does not hold its private key, " +
                      "and Apple never provides private keys. If you have a PKCS#12 export of that certificate, import it. " +
                      "Otherwise create a new certificate on this PC. A device already set up with the older certificate keeps it " +
                      "until you revoke that certificate in Manage Certificates and confirm the replacement on the device."
                    : "To reuse an existing certificate, import its password-protected signing identity for this Apple ID and Personal Team.", options);
        }
        if (message.EndsWith("? Type HANDOFF: ", StringComparison.Ordinal))
            return Choose("Signing Setup", message.Split(" Type HANDOFF")[0], [("Transfer signing key", "HANDOFF")]);
        if (!prompt.Flag("secure") && message != "Apple ID: " && !message.Contains("24-character verification code", StringComparison.Ordinal))
            throw new InvalidOperationException(T("Unrecognised request. The operation was cancelled."));
        var dialog = new ReplyDialog(this, T, EngineMessage.Translate(message, T), prompt.Flag("secure") || message.Contains("verification code"),
            title: message.Contains("24-character verification code", StringComparison.Ordinal) ? "Signing Setup" : "Zag Loader");
        string? answer = dialog.ShowDialog() == true ? dialog.Answer : null;
        dialog.ClearPassword();
        return Task.FromResult(answer);
    }

    private Task AccountActionAsync(AccountAction action, string email) => action switch
    {
        AccountAction.SignIn => SignInAsync(false, email),
        AccountAction.CheckAppIds => AppIdsAsync(email),
        AccountAction.ManageCertificates => CertificatesAsync(email),
        AccountAction.SignOut => SignOutAsync(email, forget: false),
        AccountAction.SignOutAndForget => SignOutAsync(email, forget: true),
        AccountAction.SetUpNewDevice => OfferAdiRecoveryAsync(email, AdiRecovery.Source.Menu),
        _ => Task.CompletedTask
    };

    /// The selected Apple ID's valid saved session, as for installation. The
    /// engine still validates it with Apple; a rejected or expired session
    /// produces the normal password and two-factor prompts.
    private string? ReusableSession(string? email) =>
        SessionReuse.Account(email, accounts.Select(a => (a.Email, a.Expires)), DateTimeOffset.UtcNow);

    private Task AppIdsAsync(string? account = null) => RunOperationAsync(OperationScope.Account, async () =>
    {
        var entries = new List<string>();
        sessionEmail = account ?? preferences.Active;
        automaticSessionAccount = ReusableSession(sessionEmail);
        var inventory = await RunEngineAsync(["app-ids"], item =>
        {
            if (item.Text("type") == "app_id_row")
                entries.Add(item.Field("row").Text("name") + "\n" + item.Field("row").Text("identifier"));
        });
        await RefreshSessionsAsync();
        new ChoiceSheet(this,T,"App IDs",inventory.Text("team")+"\n\n"+string.Join("\n\n",entries),[]).ShowDialog();
        status.Text = T("Ready");
    });

    private Task SignInAsync(bool add, string? account = null) => RunOperationAsync(OperationScope.Account, async () =>
    {
        newAccount = add;
        if (account is not null) sessionEmail = account;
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

    /// Explicit, confirmed recovery for one Apple ID; see AdiRecovery. Cancel
    /// changes nothing. On success the normal sign-in starts, which shows the
    /// native ADI consent dialog for the new device.
    private async Task OfferAdiRecoveryAsync(string email, AdiRecovery.Source source)
    {
        if (busy) return;
        var from = ("source", AdiRecovery.Name(source));
        recoveryLog.Add("recovery_presented", from);
        var sheet = new ChoiceSheet(this, T, AdiRecovery.Title, T(AdiRecovery.Explanation) + "\n\n" + email,
                                    [(AdiRecovery.Title, "recover")]);
        bool accepted;
        if (smokeRecoveryChoice is { } choose)
        {
            sheet.Show();
            sheet.UpdateLayout();
            bool loaded = sheet.IsLoaded;
            sheet.Close();
            accepted = choose() && loaded;
        }
        else accepted = sheet.ShowDialog() == true && sheet.Answer == "recover";
        if (!accepted)
        {
            // Still eligible: the notice and the menu keep offering it.
            recoveryLog.Add("recovery_dismissed", from);
            return;
        }
        recoveryLog.Add("recovery_accepted", from);
        bool signIn = false;
        string? outcome = null;
        await RunOperationAsync(OperationScope.Account, async () =>
        {
            var result = await RunEngineAsync(["adi-recover", "--account", email]);
            bool recovered = result.Flag("recovered");
            string reason = result.Text("reason");
            outcome = AdiRecovery.OutcomeName(recovered, reason);
            var (message, start) = AdiRecovery.Outcome(recovered, reason);
            if (AdiRecovery.Resolved(recovered, reason)) recoveryEligible.Remove(email);
            signIn = start;
            status.Text = T(message);
        }, preserveDiagnostics: true);
        recoveryLog.Add("recovery_outcome", ("result", outcome ?? "failed"));
        smokeRecoveryFinished?.Invoke();
        RenderAccounts();
        if (signIn)
            await SignInAsync(false, email);
    }

    /// Sign Out removes only the saved session and keeps the account in the
    /// list (as on macOS). Sign Out & Forget, after confirmation, also removes
    /// this one account from the list. Neither revokes certificates, deletes
    /// apps or touches another account. If the engine cannot confirm the
    /// session was removed, nothing is removed from the list.
    private Task SignOutAsync(string email, bool forget) => RunOperationAsync(OperationScope.Account, async () =>
    {
        if (forget)
        {
            var confirm = new ChoiceSheet(this, T, AccountMenu.Title(AccountAction.SignOutAndForget),
                T(AccountMenu.ForgetConfirmation) + "\n\n" + email,
                [(AccountMenu.Title(AccountAction.SignOutAndForget), "forget")]);
            if (confirm.ShowDialog() != true || confirm.Answer != "forget")
                return;
        }
        await RunEngineAsync(["sign-out", "--account", email]);
        var remaining = AccountMenu.Remembered(preferences.Accounts, email, forget);
        preferences.Accounts = remaining;
        preferences.Active = AccountMenu.Active(preferences.Active, remaining);
        SavePreferences();
        await RefreshSessionsAsync();
        status.Text = T("Signed out locally");
    });

    private Task CertificatesAsync(string? requestedAccount = null) => RunOperationAsync(OperationScope.Account, async () =>
    {
        var rows = new List<CertificateRow>();
        status.Text = T("Loading certificates…");
        sessionEmail = requestedAccount ?? preferences.Active;
        automaticSessionAccount = ReusableSession(sessionEmail);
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
        var dialog = new CertificatesDialog(this,T,rows,account,team,permitRevocation:canRevoke);
        var selected = dialog.ShowDialog();
        status.Text = T("Ready");
        if (selected != true || !canRevoke)
            return;
        sessionEmail = account;
        automaticSessionAccount = ReusableSession(account);
        if (dialog.Import)
        {
            await RunEngineAsync(["certificates", "--import-account", account, "--import-team", team]);
            status.Text = T("Certificate imported");
        }
        else if (dialog.Revoke is { } certificate)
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
        if (!CanImport || selected is not { } target)
            return;
        var picker = new OpenFileDialog { Filter = selected?.Transport == "tvos" ? "tvOS app (*.ipa)|*.ipa" : "iOS app (*.ipa)|*.ipa", CheckFileExists = true,
                                          Multiselect = false, Title = T("Choose IPA…") };
        if (picker.ShowDialog(this) == true && CanImport && selected is { } current &&
            current.Id == target.Id && current.Transport == target.Transport)
            await InstallAsync(picker.FileName);
    }

    private async Task BrowseLocalZagStoreAsync()
    {
        if (!CanInstall || selected is not { Transport: "usb" } target)
            return;
        var picker = new OpenFileDialog { Filter = "Zag Store candidate (*.ipa)|*.ipa", CheckFileExists = true,
            Multiselect = false, Title = T("Choose Local Zag Store") };
        if (picker.ShowDialog(this) == true && selected == target)
            await InstallAsync(picker.FileName, localCandidate: true);
    }

    private Task InstallAsync(string? file, bool localCandidate = false)
    {
        if (!localCandidate && file is not null && CanImportTv && selected is { Transport: "tvos" } tv)
            return InstallSelectedTvAsync(tv,file);
        if (!CanInstall || selected is not { } target ||
            (localCandidate && (file is null || target.Transport != "usb")))
            return Task.CompletedTask;
        return RunOperationAsync(OperationScope.Installation, async () =>
        {
            var arguments = new List<string> { "--usb-transport", "standalone", "--native-gui-dev",
                                               "--target-udid", target.Id, "--target-transport", target.Transport };
            if (file is null)
            {
                status.Text = T("Preparing Zag Store installation…");
                if (target.Transport == "usb")
                    arguments.Add("--automatic-setup-consent");
                arguments.AddRange(["install", "--channel", preferences.Channel,
                                    "--edition", preferences.Containers ? "containers" : "standard"]);
            }
            else if (localCandidate)
            {
                status.Text = T("Checking local Zag Store…");
                progressLabel.Text = status.Text;
                // Deny concurrent writes/deletion during preview and digest calculation.
                // The engine independently snapshots and validates the selected bytes.
                await using var source = new FileStream(file, FileMode.Open, FileAccess.Read, FileShare.Read,
                    1024 * 1024, FileOptions.Asynchronous | FileOptions.SequentialScan);
                if (source.Length <= 0 || source.Length > 512L * 1024 * 1024)
                    throw new InvalidOperationException("Local candidate must be a nonempty IPA within the size limit.");
                var ipa = await Engine.InspectIpaAsync(file);
                if (ipa.Text("bundle") != "app.zagstore.ios" || ipa.Text("version").Length == 0 || ipa.Text("build").Length == 0)
                    throw new InvalidOperationException("Choose an unsigned Zag Store candidate, not an ordinary IPA.");
                if (LocalConfiguration(ipa) is not bool containersBuild)
                    throw new InvalidOperationException("This IPA is neither the Standard nor the Containers configuration. Apple ID installations support only these two.");
                var checksum = new LocalChecksumDialog(this, T);
                if (checksum.ShowDialog() != true)
                {
                    status.Text = T("Installation cancelled.");
                    return;
                }
                var digest = checksum.Digest;
                detectedContainers = containersBuild;
                RefreshContainersOption();
                arguments.Add("--automatic-setup-consent");
                arguments.AddRange(["install-local-candidate", file, "--sha256", digest,
                                    "--version", ipa.Text("version"), "--build", ipa.Text("build"),
                                    "--edition", containersBuild ? "containers" : "standard"]);
            }
            else
            {
                status.Text = T("Inspecting IPA…");
                var ipa = await Engine.InspectIpaAsync(file);
                if (ipa.Text("bundle").Length == 0 || ipa.Text("version").Length == 0 || ipa.Text("build").Length == 0)
                    throw new InvalidOperationException("The IPA is missing required app metadata.");
                var options = new IpaDialog(this, T, ipa);
                if (options.ShowDialog() != true)
                {
                    status.Text = T("Installation cancelled.");
                    return;
                }
                arguments.AddRange(["install-imported", file, "--bundle", ipa.Text("bundle"),
                                    "--version", ipa.Text("version"), "--build", ipa.Text("build")]);
                arguments.AddRange(options.Arguments);
            }
            automaticSessionAccount = SessionReuse.Account(preferences.Active,
                accounts.Select(a => (a.Email, a.Expires)), DateTimeOffset.UtcNow);
            JsonElement result;
            try { result = await RunEngineAsync(arguments); }
            finally { automaticSessionAccount = null; }
            if ((file is null || localCandidate) && Regex.Match(result.Text("installed_bundle"), @"\Aapp\.zagstore\.ios\.([A-Z0-9]{10})\z") is { Success: true } bundle)
            {
                var id = target.Id.ToLowerInvariant();
                if (result.Text("signing_setup") is "verified" or "unsupported")
                    preferences.PendingSetup.Remove(id);
                else if (preferences.PendingSetup.Count < 32 || preferences.PendingSetup.ContainsKey(id))
                    preferences.PendingSetup[id] = bundle.Groups[1].Value;
                SavePreferences();
            }
            if (result.Text("signing_identity") is "rejected" or "unconfirmed" && result.Text("identity_guidance") is { Length: > 0 } guidance)
                Question.Show(this, T(guidance), T("Signing Setup Incomplete"), MessageBoxButton.OK, MessageBoxImage.Warning, MessageBoxResult.OK);
            status.Text = T(result.Text("signing_identity") switch
            {
                "kept_existing" => "Installed. Zag Store kept its own working signing identity.",
                "rejected" => "Installed. The signing identity was not adopted; see Signing Setup on the device.",
                "unconfirmed" => "Installed. Signing identity delivered but not yet confirmed by Zag Store.",
                _ => ""
            } is { Length: > 0 } identityStatus ? identityStatus : result.Text("signing_setup") switch
            {
                "incomplete" => "Installed. Signing setup is incomplete.",
                "deferred" => "Installed. Signing setup is pending.",
                "requires_usb" => "Installed over Wi-Fi. Connect through USB to resume Signing Setup.",
                _ => "Installation complete"
            });
            if ((file is null || localCandidate) && result.Text("signing_setup") is not ("verified" or "unsupported"))
            {
                if (result.Text("signing_setup") is not ("incomplete" or "deferred" or "requires_usb"))
                    status.Text = T("Installed. Signing Setup has not been verified.");
                if (diagnosticText.Length < 1800) diagnosticText += "Signing Setup incomplete\n";
                copyDiagnostics.Visibility = Visibility.Visible;
            }
            await RefreshSessionsAsync();
        });
    }

    private async Task PairDeviceAsync()
    {
        if (busy || !installEnabled || selected is not { Transport: "usb" } target)
            return;
        await RunOperationAsync(async () =>
        {
            if (Question.Show(this, T("Pair this USB device? Unlock it and respond to the Trust prompt."),
                T("Pair Device"), MessageBoxButton.OKCancel, MessageBoxImage.Question, MessageBoxResult.Cancel,
                action: "Pair Device") != MessageBoxResult.OK)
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
            if (response.Flag("live_session_verified") || response.Text("status")=="already_trusted")
            {
                try
                {
                    var wifi=await Engine.DeviceAsync("--target",target.Id,"usb","enable-wifi-debugging","ENABLE-WIFI-DEBUGGING");
                    if (wifi.Flag("enabled")) status.Text=T("Wi-Fi debugging enabled. You can disconnect USB.");
                }
                catch (Exception error) when (error is IOException or InvalidOperationException or OperationCanceledException or JsonException or System.ComponentModel.Win32Exception)
                { status.Text += " · " + T("Wi-Fi debugging could not be enabled."); }
            }
        });
        await RefreshDevicesAsync();
    }

    private Task FindRescueAsync()
    {
        if (!CanInstall || selected is not { Transport: "usb" } target) return Task.CompletedTask;
        return RunOperationAsync(OperationScope.Installation, async () =>
        {
            rescueDeviceId = null; rescueTeam = null;
            var inventory = await Engine.DeviceAsync("--target",target.Id,"usb","inventory");
            var rows = inventory.Field("zag_apps");
            if (rows.ValueKind != JsonValueKind.Array) throw new InvalidOperationException("Installed Zag Store inventory could not be verified.");
            var options = rows.EnumerateArray().Select(row => (Match:Regex.Match(row.Text("bundleIdentifier"),@"\Aapp\.zagstore\.ios\.([A-Z0-9]{10})\z"),
                Version:row.Text("version"),Build:row.Text("bundleVersion")))
                .Where(row => row.Match.Success && Regex.IsMatch(row.Version,@"\A[0-9.]{1,32}\z") && Regex.IsMatch(row.Build,@"\A[0-9.]{1,32}\z"))
                .Select(row => (Label:"Zag Store · "+row.Version+" ("+row.Build+") · "+row.Match.Groups[1].Value, Value:row.Match.Groups[1].Value))
                .Distinct().ToArray();
            if (options.Length == 0) throw new InvalidOperationException("No Personal Team Zag Store installation was found on this device.");
            string? chosen = options[0].Value;
            if (options.Length > 1)
            {
                var chooser = new ChoiceSheet(this,T,"Zag Store Rescue","Select a copy",options);
                chosen = chooser.ShowDialog() == true ? chooser.Answer : null;
            }
            if (chosen is not null && options.Any(option => option.Value == chosen))
            { rescueDeviceId = target.Id; rescueTeam = chosen; status.Text = T("Installed copy"); }
        });
    }

    private Task ResumeSetupAsync()
    {
        if (!CanInstall || selected is not { Transport: "usb" } target)
            return Task.CompletedTask;
        return RunOperationAsync(OperationScope.Installation, async () =>
        {
            var id = target.Id.ToLowerInvariant();
            status.Text = T("Checking existing Zag Store installation…");
            progressLabel.Text = status.Text;
            var inventory = await Engine.DeviceAsync("--target", target.Id, "usb", "inventory");
            var rows = inventory.Field("zag_apps");
            if (rows.ValueKind != JsonValueKind.Array)
                throw new InvalidOperationException("Installed Zag Store inventory could not be verified.");
            var teams = rows.EnumerateArray()
                .Select(row => Regex.Match(row.Text("bundleIdentifier"), @"\Aapp\.zagstore\.ios\.([A-Z0-9]{10})\z"))
                .Where(match => match.Success).Select(match => match.Groups[1].Value).Distinct().ToArray();
            string team;
            if (rescueDeviceId == target.Id && rescueTeam is { } chosenTeam)
            {
                if (!teams.Contains(chosenTeam)) throw new InvalidOperationException("The selected Zag Store installation changed. Find Installed Zag Store again.");
                team = chosenTeam;
            }
            else if (preferences.PendingSetup.TryGetValue(id, out var savedTeam) && teams.Contains(savedTeam))
                team = savedTeam;
            else if (teams.Length == 1)
                team = teams[0];
            else
                throw new InvalidOperationException(teams.Length == 0
                    ? "No Personal Team Zag Store installation was found on this device."
                    : "Multiple Zag Store installations were found. Resume the original verified installation from its Loader.");
            if (preferences.PendingSetup.Count < 32 || preferences.PendingSetup.ContainsKey(id))
            {
                preferences.PendingSetup[id] = team;
                SavePreferences();
            }
            status.Text = T("Open Zag Store on the device to finish Signing Setup.");
            var result = await RunEngineAsync(["--usb-transport", "standalone", "--native-gui-dev",
                "--target-udid", target.Id, "--target-transport", target.Transport,
                "--automatic-setup-consent", "setup", "--team", team]);
            if (result.Text("signing_setup") == "verified")
            {
                preferences.PendingSetup.Remove(id);
                rescueDeviceId = null; rescueTeam = null;
                SavePreferences();
                status.Text = T("Signing Setup complete");
            }
            else
            {
                status.Text = T("Signing setup is incomplete. Resume Signing Setup to try again.");
                if (diagnosticText.Length < 1800)
                    diagnosticText += "Signing Setup incomplete\n";
                copyDiagnostics.Visibility = Visibility.Visible;
            }
        });
    }

    private async Task AppleTvAsync()
    {
        if (busy)
            return;
        var tv = new AppleTvWindow(this, T);
        var accepted = tv.ShowDialog() == true;
        await RefreshPairedTvRowsAsync();
        if (!accepted || tv.Selection is not { } target)
            return;
        await RunOperationAsync(OperationScope.Installation, () => InstallTvPackageAsync(target));
    }

    private async Task InstallTvPackageAsync(AppleTvWindow.InstallSelection target)
    {
            status.Text = T("Inspecting IPA…");
            using var source = new FileStream(target.Ipa, FileMode.Open, FileAccess.Read, FileShare.Read);
            if (source.Length is <= 0 or > 512L * 1024L * 1024L)
                throw new InvalidOperationException("The IPA is too large.");
            var sourceDigest = Convert.ToHexStringLower(await System.Security.Cryptography.SHA256.HashDataAsync(source));
            var ipa = await Engine.InspectIpaAsync(target.Ipa);
            if (ipa.Text("bundle").Length == 0 || ipa.Text("version").Length == 0 || ipa.Text("build").Length == 0)
                throw new InvalidOperationException("The IPA is missing required app metadata.");
            automaticSessionAccount = ReusableSession(preferences.Active);
            await Engine.InstallTvAsync(["--record", target.Record, "--udid", target.Udid,
                "--os", target.Version, "--ipa", target.Ipa, "--source-sha256", sourceDigest, "--bundle", ipa.Text("bundle"),
                "--version", ipa.Text("version"), "--build", ipa.Text("build")], PromptAsync, ObserveProgress);
            await RefreshSessionsAsync();
            status.Text = T("Installation complete");
    }

    // Ask once, as macOS does: both choices are equal, and closing the sheet
    // records nothing, so the question returns on the next launch.
    private void RequestAnalyticsConsent()
    {
        if (capturing || preferences.AnalyticsConsent is not null)
            return;
        var sheet = new ConsentSheet(this, T);
        if (sheet.ShowDialog() == true && sheet.Allowed is { } allowed)
            SetAnalyticsConsent(allowed);
    }

    private void SetAnalyticsConsent(bool allowed)
    {
        if (allowed)
        {
            if (Analytics.ConsentedClient(preferences.AnalyticsConsent, preferences.AnalyticsClient) is null)
            {
                analytics.Configure(null);
                preferences.AnalyticsClient = Guid.NewGuid().ToString("N");
                preferences.AnalyticsLaunchQueued = false;
                preferences.AnalyticsInstallQueued = false;
            }
            preferences.AnalyticsConsent = "allowed";
        }
        else
        {
            preferences.AnalyticsConsent = "declined";
            preferences.AnalyticsClient = null;
            preferences.AnalyticsLaunchQueued = false;
            preferences.AnalyticsInstallQueued = false;
        }
        try { SavePreferences(); }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
        ConfigureAnalytics();
    }

    private void ConfigureAnalytics()
    {
        preferences.AnalyticsClient = Analytics.ConsentedClient(preferences.AnalyticsConsent, preferences.AnalyticsClient);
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

    private static ControlTemplate CapsuleTemplate()
    {
        var border = new FrameworkElementFactory(typeof(Border));
        border.SetValue(Border.CornerRadiusProperty, new CornerRadius(14));
        border.SetValue(Border.BorderThicknessProperty, new Thickness(1));
        border.SetValue(Border.BorderBrushProperty, new SolidColorBrush(Color.FromArgb(61, 41, 121, 255)));
        border.SetValue(Border.BackgroundProperty, new SolidColorBrush(Color.FromArgb(15, 41, 121, 255)));
        border.SetValue(Border.PaddingProperty, new TemplateBindingExtension(Control.PaddingProperty));
        var content = new FrameworkElementFactory(typeof(ContentPresenter));
        content.SetValue(FrameworkElement.VerticalAlignmentProperty, VerticalAlignment.Center);
        border.AppendChild(content);
        return new ControlTemplate(typeof(Button)) { VisualTree = border };
    }

    private void Settings()
    {
        if (busy)
            return;
        var dialog = new SettingsDialog(this, T, language.Languages, preferences.Language,
                                        preferences.Theme, preferences.Channel, preferences.AnalyticsConsent == "allowed", preferences.CompletionNotifications);
        if (dialog.ShowDialog() != true)
            return;
        preferences.Language = dialog.LanguageTag;
        preferences.Theme = dialog.Appearance;
        preferences.Channel = dialog.Channel;
        preferences.CompletionNotifications = dialog.NotifyOnCompletion;
        // Only a changed checkbox is a decision; an untouched one leaves an
        // unanswered first-launch question unanswered.
        if (dialog.ShareStatistics != (preferences.AnalyticsConsent == "allowed"))
            SetAnalyticsConsent(dialog.ShareStatistics);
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
