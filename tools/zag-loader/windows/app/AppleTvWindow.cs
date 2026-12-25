using Microsoft.Win32;
using System.IO;
using System.Text.Json;
using System.Text.RegularExpressions;
using System.Windows;
using System.Windows.Controls;

namespace ZagLoader;

internal sealed class AppleTvWindow : Window
{
    private readonly Func<string, string> text;
    private readonly ListBox saved = new RefractionList() { MinHeight = 100, MaxHeight = 165 };
    private readonly ListBox nearby = new RefractionList() { MinHeight = 100, MaxHeight = 165 };
    private readonly TextBlock status = new() { TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 12, 0, 0) };
    private readonly Button refresh;
    private readonly Button pair;
    private readonly Button forget;
    private readonly Button install;
    private bool working;
    private bool canInstall;

    private sealed record Row(string Id, string Name, string Model);
    internal sealed record InstallSelection(string Record, string Udid, string Version, string Ipa);
    internal InstallSelection? Selection { get; private set; }

    internal AppleTvWindow(Window owner, Func<string, string> localise)
    {
        text = localise;
        Owner = owner;
        Background = owner.Background;
        Foreground = owner.Foreground;
        FontFamily = owner.FontFamily;
        Title = text("Apple TV");
        ShowInTaskbar = false;
        WindowStartupLocation = WindowStartupLocation.CenterOwner;
        Width = 610;
        Height = 585;
        MinHeight = 430;
        MinWidth = 475;
        var content = new StackPanel { Margin = new Thickness(22) };
        var header = new DockPanel { Margin = new Thickness(0,0,0,14) };
        var done = new RefractionButton { Content = text("Done"), IsCancel = true, Style = (Style)FindResource("Plain") };
        DockPanel.SetDock(done,Dock.Right);
        header.Children.Add(done);
        header.Children.Add(Refraction.Line(Refraction.Symbol("appletv",24,"Accent"),
            new TextBlock { Text = "  "+Title, FontSize = 26, FontWeight = FontWeights.Bold }));
        content.Children.Add(header);
        content.Children.Add(Heading("Paired Apple TVs"));
        content.Children.Add(saved);
        var savedActions = new WrapPanel { Margin = new Thickness(0, 9, 0, 16) };
        install = Action("Choose IPA…", async (_, _) => await ChooseAsync());
        forget = Action("Forget Apple TV", async (_, _) => await ForgetAsync());
        savedActions.Children.Add(install);
        savedActions.Children.Add(forget);
        content.Children.Add(savedActions);
        content.Children.Add(Heading("Nearby Apple TVs"));
        content.Children.Add(nearby);
        var nearbyActions = new WrapPanel { Margin = new Thickness(0, 9, 0, 0) };
        pair = Action("Pair Apple TV", async (_, _) => await PairAsync());
        refresh = Action("Refresh", async (_, _) => await RefreshAsync());
        nearbyActions.Children.Add(pair);
        nearbyActions.Children.Add(refresh);
        content.Children.Add(nearbyActions);
        content.Children.Add(status);
        ResizeMode = ResizeMode.CanResizeWithGrip;
        Sheets.Attach(this,new ScrollViewer { Content = content, VerticalScrollBarVisibility = ScrollBarVisibility.Auto });
        saved.SelectionChanged += (_, _) => UpdateActions();
        nearby.SelectionChanged += (_, _) => UpdateActions();
        Closing += (_, e) => { if (working) e.Cancel = true; };
        Loaded += async (_, _) => await RefreshAsync();
        UpdateActions();
    }

    private TextBlock Heading(string value) => new() { Text = text(value), FontWeight = FontWeights.SemiBold,
        FontSize = 18, Margin = new Thickness(0, 0, 0, 8) };

    private Button Action(string label, RoutedEventHandler handler)
    {
        var button = new RefractionButton { Content = text(label), Margin = new Thickness(0, 0, 8, 0),
                                  Padding = new Thickness(12, 6, 12, 6) };
        button.Click += handler;
        return button;
    }

    private void UpdateActions()
    {
        refresh.IsEnabled = !working;
        pair.IsEnabled = !working && nearby.SelectedItem is ListBoxItem;
        forget.IsEnabled = !working && saved.SelectedItem is ListBoxItem;
        install.Visibility = canInstall ? Visibility.Visible : Visibility.Collapsed;
        install.IsEnabled = !working && saved.SelectedItem is ListBoxItem;
        saved.IsEnabled = nearby.IsEnabled = !working;
    }

    private async Task ExecuteAsync(Func<Task> operation)
    {
        if (working)
            return;
        working = true;
        UpdateActions();
        try { await operation(); }
        catch (Exception error) when (error is IOException or InvalidOperationException or JsonException or
                                       OperationCanceledException or System.ComponentModel.Win32Exception)
        {
            status.Text = text(error is OperationCanceledException ? "Apple TV did not respond in time." : error.Message);
        }
        finally
        {
            working = false;
            UpdateActions();
        }
    }

    private static JsonElement RequireReport(JsonElement report)
    {
        if (!report.Flag("ok") || report.Text("schema") != "zag-tvos-diagnostics/1")
            throw new InvalidOperationException("The Apple TV helper could not complete the request.");
        return report;
    }

    private static IEnumerable<JsonElement> Rows(JsonElement report, string name)
    {
        var items = report.Field(name);
        return items.ValueKind == JsonValueKind.Array ? items.EnumerateArray().Take(32) : [];
    }

    private void ShowRows(ListBox list, IEnumerable<Row> entries)
    {
        list.Items.Clear();
        foreach (var item in entries)
        {
            var card = new StackPanel { Margin = new Thickness(6, 7, 6, 7) };
            card.Children.Add(new TextBlock { Text = item.Name, FontWeight = FontWeights.SemiBold,
                                             TextWrapping = TextWrapping.Wrap });
            if (item.Model.Length > 0)
                card.Children.Add(new TextBlock { Text = item.Model });
            list.Items.Add(new RefractionTile { Content = card, Tag = item });
        }
        if (list.Items.Count > 0)
            list.SelectedIndex = 0;
    }

    private async Task PopulateAsync()
    {
        var capabilities = RequireReport(await Engine.TvAsync("capabilities"));
        canInstall = capabilities.Flag("native_install_dev");
        var stored = RequireReport(await Engine.TvAsync("list"));
        ShowRows(saved, Rows(stored, "records")
            .Where(row => Regex.IsMatch(row.Text("id"), @"\A[a-f0-9]{16}\z") && row.Text("name").Length > 0)
            .Select(row => new Row(row.Text("id"), row.Text("name"), row.Text("model"))));
        var discovery = RequireReport(await Engine.TvAsync("discover", "--seconds", "6"));
        ShowRows(nearby, Rows(discovery, "manual_pairing")
            .Where(row => row.Flag("eligible") && row.Field("addresses").TryGetInt32(out var count) && count > 0)
            .Select(row => new Row(string.IsNullOrWhiteSpace(row.Text("identifier")) ? row.Text("instance") : row.Text("identifier"), row.Text("name", row.Text("instance")), row.Text("model")))
            .Where(row => row.Id is { Length: > 0 and < 96 } && !row.Id.Any(char.IsControl))
            .GroupBy(row => row.Id, StringComparer.Ordinal).Where(group => group.Count() == 1)
            .Select(group => group.Single()));
        status.Text = nearby.Items.Count == 0
            ? text("Open Remotes and Devices on Apple TV and refresh discovery.")
            : text("Select an Apple TV to pair.");
    }

    private Task RefreshAsync() => ExecuteAsync(async () =>
    {
        status.Text = text("Looking for Apple TVs…");
        await PopulateAsync();
    });

    private Task PairAsync() => ExecuteAsync(async () =>
    {
        if (nearby.SelectedItem is not ListBoxItem { Tag: Row row })
            return;
        status.Text = text("Connecting to Apple TV…");
        var paired = RequireReport(await Engine.PairTvAsync(row.Id, () =>
        {
            var prompt = new ReplyDialog(this, text, text("Enter the six-digit PIN shown on your Apple TV.") + "\n" + row.Name, secure: true, tv: true);
            var answered = prompt.ShowDialog() == true ? prompt.Answer.Trim() : null;
            prompt.ClearPassword();
            return answered is not null && Regex.IsMatch(answered, @"\A[0-9]{6}\z") ? answered : null;
        }));
        if (!Regex.IsMatch(paired.Field("record").Text("id"), @"\A[a-f0-9]{16}\z"))
            throw new InvalidOperationException("Apple TV pairing could not be verified.");
        await PopulateAsync();
        status.Text = text("Apple TV paired");
    });

    private Task ForgetAsync() => ExecuteAsync(async () =>
    {
        if (saved.SelectedItem is not ListBoxItem { Tag: Row row } ||
            Question.Show(this, text("Forget this Apple TV pairing?") + "\n" + row.Name, text("Forget Apple TV"),
                MessageBoxButton.OKCancel, MessageBoxImage.Question, MessageBoxResult.Cancel,
                action: "Forget") != MessageBoxResult.OK)
            return;
        var report = RequireReport(await Engine.TvAsync("forget", "--device", row.Id));
        if (report.Text("forgotten_record") != row.Id)
            throw new InvalidOperationException("The Apple TV pairing could not be removed.");
        await PopulateAsync();
        status.Text = text("Apple TV forgotten");
    });

    private Task ChooseAsync() => ExecuteAsync(async () =>
    {
        if (!canInstall || saved.SelectedItem is not ListBoxItem { Tag: Row row })
            return;
        var picker = new OpenFileDialog { Title = text("Choose tvOS IPA…"), Filter = "tvOS app (*.ipa)|*.ipa",
                                          CheckFileExists = true };
        if (picker.ShowDialog(this) != true)
            return;
        status.Text = text("Verifying Apple TV identity…");
        var report = RequireReport(await Engine.TvAsync("inspect", "--device", row.Id, "--seconds", "2"));
        var info = report.Field("device");
        var udid = info.Text("udid");
        var version = info.Text("tvos_version");
        if (report.Field("record").Text("id") != row.Id || info.Text("device_class") != "AppleTV"
            || !Regex.IsMatch(udid, @"\A(?:[0-9A-Fa-f]{40}|[0-9A-Fa-f]{8}-[0-9A-Fa-f]{16})\z")
            || !Regex.IsMatch(version, @"\A[0-9]+(?:\.[0-9]+){0,3}\z"))
            throw new InvalidOperationException("The selected Apple TV identity could not be verified.");
        Selection = new(row.Id, udid, version, picker.FileName);
        working = false;
        DialogResult = true;
    });
}
