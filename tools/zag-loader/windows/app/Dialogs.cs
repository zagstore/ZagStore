using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;

namespace ZagLoader;

internal class FormDialog : Window
{
    protected readonly StackPanel Form = new() { Margin = new Thickness(22) };
    protected readonly Func<string, string> Text;

    protected FormDialog(Window owner, Func<string, string> text, string title)
    {
        Text = text;
        Title = title;
        Owner = owner;
        ThemeMode = owner.ThemeMode;
        ShowInTaskbar = false;
        WindowStartupLocation = WindowStartupLocation.CenterOwner;
        ResizeMode = ResizeMode.NoResize;
        SizeToContent = SizeToContent.Height;
        Width = 490;
        MaxHeight = SystemParameters.WorkArea.Height * 0.9;
        Content = new ScrollViewer { Content = Form, VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
    }

    protected void Row(string label, Control field)
    {
        var caption = new TextBlock { Text = label, Margin = new Thickness(0, 8, 0, 5),
                                      TextWrapping = TextWrapping.Wrap };
        Form.Children.Add(caption);
        AutomationProperties.SetLabeledBy(field, caption);
        AutomationProperties.SetName(field, label);
        field.MinHeight = 34;
        Form.Children.Add(field);
    }

    protected void Actions(string okay, Func<bool>? valid = null)
    {
        var buttons = new StackPanel { Orientation = Orientation.Horizontal,
            HorizontalAlignment = HorizontalAlignment.Right, Margin = new Thickness(0, 18, 0, 0) };
        var cancel = new Button { Content = Text("Cancel"), IsCancel = true, MinWidth = 92,
                                 Margin = new Thickness(0, 0, 8, 0) };
        var accept = new Button { Content = Text(okay), IsDefault = true, MinWidth = 92 };
        accept.Click += (_, _) =>
        {
            if (valid is null || valid())
                DialogResult = true;
        };
        buttons.Children.Add(cancel);
        buttons.Children.Add(accept);
        Form.Children.Add(buttons);
    }
}

internal sealed class CredentialDialog : FormDialog
{
    private readonly TextBox email;
    private readonly PasswordBox password = new() { MaxLength = 1024 };
    private readonly CheckBox keep;

    internal CredentialDialog(Window owner, Func<string, string> text, string? account, bool askPassword)
        : base(owner, text, text("Sign In"))
    {
        email = new TextBox { Text = account ?? "", MaxLength = 320 };
        keep = new CheckBox { Content = Text("Keep me signed in"), IsChecked = true,
                              Margin = new Thickness(0, 12, 0, 0) };
        Row(Text("Apple ID"), email);
        if (askPassword)
        {
            Row(Text("Password"), password);
            Form.Children.Add(new TextBlock
            {
                Text = Text("Leave the password blank to reuse a saved session."),
                Margin = new Thickness(0, 7, 0, 0), TextWrapping = TextWrapping.Wrap
            });
        }
        Form.Children.Add(keep);
        Actions("Continue", () =>
        {
            if (Email.Trim().Contains('@'))
                return true;
            MessageBox.Show(this, Text("Enter your Apple ID email address."));
            email.Focus();
            return false;
        });
        Loaded += (_, _) => { if (account is not null && askPassword) password.Focus(); else email.Focus(); };
    }

    internal string Email => email.Text;
    internal string Password => password.Password;
    internal bool Keep => keep.IsChecked == true;
    internal void ClearPassword() => password.Clear();
}

internal sealed class ReplyDialog : FormDialog
{
    private readonly TextBox plain = new() { MaxLength = 2048 };
    private readonly PasswordBox password = new() { MaxLength = 2048 };
    private readonly bool secure;

    internal ReplyDialog(Window owner, Func<string, string> text, string message, bool secure)
        : base(owner, text, text("Zag Loader"))
    {
        this.secure = secure;
        Control field = secure ? password : plain;
        Row(message, field);
        Actions("Continue");
        Loaded += (_, _) => field.Focus();
    }

    internal string Answer => secure ? password.Password : plain.Text;
    internal void ClearPassword() => password.Clear();
}

internal sealed class SettingsDialog : FormDialog
{
    private readonly ComboBox language;
    private readonly ComboBox appearance;
    private readonly ComboBox channel;
    private readonly CheckBox consent;
    private sealed record Choice(string Value, string Title);

    internal SettingsDialog(Window owner, Func<string, string> text, string[] languages,
                            string selectedLanguage, string selectedAppearance, string selectedChannel,
                            bool shareStatistics)
        : base(owner, text, text("Settings"))
    {
        language = Menu(languages.Select(tag => new Choice(tag, Localisation.Name(tag))), selectedLanguage);
        appearance = Menu(new[] { "System", "Light", "Dark" }.Select(value => new Choice(value, Text(value))), selectedAppearance);
        channel = Menu(new[] { "stable", "beta", "nightly" }.Select(value =>
            new Choice(value, Text(char.ToUpperInvariant(value[0]) + value[1..]))), selectedChannel);
        Row(Text("Language"), language);
        Row(Text("Appearance"), appearance);
        Row(Text("Release Channel"), channel);
        consent = new CheckBox { Content = Text("Share anonymous usage statistics?"), IsChecked = shareStatistics,
                                 Margin = new Thickness(0, 14, 0, 4) };
        Form.Children.Add(consent);
        Form.Children.Add(new TextBlock
        {
            Text = Text("Usage statistics include the app version and installation events. Apple IDs, credentials and device identifiers are excluded."),
            TextWrapping = TextWrapping.Wrap
        });
        Actions("Save");
    }

    private static ComboBox Menu(IEnumerable<Choice> options, string selected)
    {
        var values = options.ToArray();
        return new ComboBox { ItemsSource = values, DisplayMemberPath = nameof(Choice.Title),
                             SelectedItem = values.FirstOrDefault(item => item.Value == selected) ?? values.FirstOrDefault() };
    }

    internal string LanguageTag => (language.SelectedItem as Choice)?.Value ?? "en";
    internal string Appearance => (appearance.SelectedItem as Choice)?.Value ?? "System";
    internal string Channel => (channel.SelectedItem as Choice)?.Value ?? "beta";
    internal bool ShareStatistics => consent.IsChecked == true;
}

internal sealed class VerificationDialog : FormDialog
{
    private readonly PasswordBox code = new() { MaxLength = 16 };
    internal string Answer { get; private set; } = "";

    internal VerificationDialog(Window owner, Func<string, string> text, string message)
        : base(owner, text, text("Apple verification"))
    {
        var methods = new WrapPanel { Margin = new Thickness(0, 12, 0, 0) };
        var headings = new List<string>();
        var codeAllowed = false;
        foreach (var row in message.Split('\n'))
        {
            var parts = row.Split(" — ", 2, StringSplitOptions.None);
            if (parts.Length != 2)
            {
                if (row != "Enter your choice: ")
                    headings.Add(Text(row));
                continue;
            }
            if (parts[0] == "q")
                continue;
            if (parts[0] == "c")
            {
                codeAllowed = true;
                continue;
            }
            var option = parts[0];
            var button = new Button { Content = Text(parts[1]), Margin = new Thickness(0, 0, 6, 6) };
            button.Click += (_, _) => { Answer = option; DialogResult = true; };
            methods.Children.Add(button);
        }
        Form.Children.Add(new TextBlock { Text = string.Join("\n", headings), TextWrapping = TextWrapping.Wrap });
        if (codeAllowed)
            Row(Text("Verification code"), code);
        Form.Children.Add(methods);
        if (codeAllowed)
        {
            Actions("Continue", () =>
            {
                Answer = code.Password;
                return Answer.Count(char.IsAsciiDigit) == 6 &&
                       Answer.All(character => char.IsAsciiDigit(character) || character is '-' or ' ');
            });
            Loaded += (_, _) => code.Focus();
        }
        else
            Form.Children.Add(new Button { Content = Text("Cancel"), IsCancel = true,
                                           HorizontalAlignment = HorizontalAlignment.Right });
    }

    internal void ClearPassword()
    {
        code.Clear();
        Answer = "";
    }
}

internal sealed record CertificateRow(string Name, string Serial, string Fingerprint,
                                      DateTimeOffset Expires, bool HasKey);

internal sealed class CertificatesDialog : FormDialog
{
    internal CertificateRow? Revoke { get; private set; }
    internal CertificateRow? Export { get; private set; }

    internal CertificatesDialog(Window owner, Func<string, string> text, List<CertificateRow> rows,
                                bool permitRevocation)
        : base(owner, text, text("Certificates"))
    {
        var inventory = new ListBox { MinHeight = 120, MaxHeight = 330 };
        AutomationProperties.SetName(inventory, Text("Certificates"));
        foreach (var row in rows)
        {
            var card = new StackPanel { Margin = new Thickness(4, 5, 4, 5) };
            card.Children.Add(new TextBlock { Text = row.Name, FontWeight = FontWeights.SemiBold });
            card.Children.Add(new TextBlock { Text = row.Serial, TextWrapping = TextWrapping.Wrap });
            card.Children.Add(new TextBlock
            {
                Text = $"{Text("Expires")} {row.Expires:d}  ·  {Text(row.HasKey ? "Signing key available" : "Signing key unavailable")}",
                TextWrapping = TextWrapping.Wrap
            });
            inventory.Items.Add(new ListBoxItem { Tag = row, Content = card });
        }
        if (rows.Count == 0)
            Form.Children.Add(new TextBlock { Text = Text("No certificates found.") });
        else
            Form.Children.Add(inventory);
        if (rows.Count > 0 && permitRevocation)
        {
            var revoke = new Button { Content = Text("Revoke Certificate"), IsEnabled = false,
                                      Margin = new Thickness(0, 9, 0, 0) };
            inventory.SelectionChanged += (_, _) => revoke.IsEnabled = inventory.SelectedItem is ListBoxItem;
            revoke.Click += (_, _) =>
            {
                Revoke = (inventory.SelectedItem as ListBoxItem)?.Tag as CertificateRow;
                if (Revoke is not null)
                    DialogResult = true;
            };
            var export = new Button { Content = Text("Export Certificate"), IsEnabled = false,
                                      Margin = new Thickness(0, 9, 8, 0) };
            inventory.SelectionChanged += (_, _) => export.IsEnabled =
                inventory.SelectedItem is ListBoxItem { Tag: CertificateRow { HasKey: true } };
            export.Click += (_, _) =>
            {
                Export = (inventory.SelectedItem as ListBoxItem)?.Tag as CertificateRow;
                if (Export is { HasKey: true })
                    DialogResult = true;
            };
            var actions = new WrapPanel();
            actions.Children.Add(export);
            actions.Children.Add(revoke);
            Form.Children.Add(actions);
        }
        Actions("Close");
    }
}
