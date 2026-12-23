using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;

namespace ZagLoader;

// Keep the shared chrome explicit even if the desktop has an implicit control theme.
internal sealed class RefractionButton : Button
{
    internal RefractionButton() => Style = (Style)Application.Current.FindResource("RefractionButton");
}

internal sealed class RefractionList : ListBox
{
    internal RefractionList() => Style = (Style)Application.Current.FindResource("RefractionListBox");
}

internal sealed class RefractionTile : ListBoxItem
{
    internal Action? RefreshIndicator { get; set; }
    internal bool Account { get; init; }
    internal Action? DetachIndicator { get; set; }
    internal RefractionTile()
    {
        Style = (Style)Application.Current.FindResource("RefractionListBoxItem");
        Selected += (_,_) => AnimateSelection(true);
        Unselected += (_,_) => AnimateSelection(false);
    }
    public override void OnApplyTemplate()
    {
        base.OnApplyTemplate();
        if (Template?.FindName("Ring",this) is FrameworkElement ring)
        {
            ring.BeginAnimation(UIElement.OpacityProperty,null);
            ring.Opacity = IsSelected ? 1 : 0;
        }
    }
    private void AnimateSelection(bool selected)
    {
        if (Template?.FindName("Ring",this) is not FrameworkElement ring) return;
        // Capture the in-flight value before clearing the previous animation.
        // No IsSelected template trigger may overwrite the starting value.
        double from = ring.Opacity, target = selected ? 1 : 0;
        ring.BeginAnimation(UIElement.OpacityProperty,null);
        ring.Opacity = target;
        if (!IsLoaded || !SystemParameters.ClientAreaAnimation || Math.Abs(from-target) < .001) return;
        ring.BeginAnimation(UIElement.OpacityProperty,
            new System.Windows.Media.Animation.DoubleAnimation(from,target,TimeSpan.FromMilliseconds(240)) {
                EasingFunction = new System.Windows.Media.Animation.CubicEase {
                    EasingMode = System.Windows.Media.Animation.EasingMode.EaseInOut },
                FillBehavior = System.Windows.Media.Animation.FillBehavior.Stop });
    }
}

internal class FormDialog : Window
{
    protected readonly StackPanel Form = new() { Margin = new Thickness(22) };
    protected readonly Func<string, string> Text;

    protected FormDialog(Window owner, Func<string, string> text, string title)
    {
        Text = text;
        Title = title;
        Owner = owner;
        FontFamily = owner.FontFamily;
        FontSize = 14;
        Background = Refraction.Paint("Dialog");
        Foreground = owner.Foreground;
        ShowInTaskbar = false;
        WindowStartupLocation = WindowStartupLocation.CenterOwner;
        ResizeMode = ResizeMode.NoResize;
        SizeToContent = SizeToContent.Height;
        Width = 480;
        MaxHeight = SystemParameters.WorkArea.Height * 0.9;

        var heading = Refraction.Symbol(this switch
        {
            SettingsDialog => "settings", CredentialDialog => "person", VerificationDialog => "lock",
            IpaDialog => "box", UpdateDialog => "refresh", ConsentSheet => "hand", ReplyDialog when title == text("Pair Apple TV") => "appletv",
            ChoiceSheet when title == text("Replace development certificate") => "shieldalert",
            _ => "certificate"
        },28,"Accent");
        heading.HorizontalAlignment = HorizontalAlignment.Center;
        heading.Margin = new Thickness(0,6,0,14);
        Form.Children.Add(heading);
        Form.Children.Add(new TextBlock { Text = title, TextAlignment = TextAlignment.Center, TextWrapping = TextWrapping.Wrap,
            FontWeight = FontWeights.Bold, FontSize = 27, Margin = new Thickness(0,0,0,10) });
        Sheets.Attach(this,new ScrollViewer { Content = Form, VerticalScrollBarVisibility = ScrollBarVisibility.Auto });
    }

    protected void Row(string label, Control field)
    {
        var caption = new TextBlock { Text = label, FontSize = 15, FontWeight = FontWeights.SemiBold, Margin = new Thickness(0, 8, 0, 5),
                                      TextWrapping = TextWrapping.Wrap };
        Form.Children.Add(caption);
        AutomationProperties.SetLabeledBy(field, caption);
        AutomationProperties.SetName(field, label);
        field.MinHeight = 50;
        Form.Children.Add(field);
    }

    protected Button Actions(string okay, Func<bool>? valid = null, bool cancel = true)
    {
        var accept = new RefractionButton { Content = Text(okay), IsDefault = true,
            Style = (Style)FindResource("Seal"), Margin = new Thickness(0,16,0,0) };
        accept.Click += (_,_) => { if (valid is null || valid()) DialogResult = true; };
        Form.Children.Add(accept);
        if (cancel) Form.Children.Add(Cancel());
        return accept;
    }

    protected Button Cancel()
    {
        var cancel = new Button { Content = Text("Cancel"), Style = (Style)FindResource("CancelLink"),
            IsCancel = true, Margin = new Thickness(0,14,0,0) };
        AutomationProperties.SetName(cancel, Text("Cancel"));
        return cancel;
    }

    // The password control owns IME, paste and accessibility. Only the length
    // drives the visual cells. No digits are copied to labels or automation.

    // Six visible ASCII digits; invalid text is never sent to the helper.
    // Filled green cells indicate input completion, not server verification.
    protected void VisibleCodeEntry(TextBox input, Action submit)
    {
        input.MaxLength = 6;
        input.Opacity = 0;
        System.Windows.Input.InputMethod.SetIsInputMethodEnabled(input,false);
        var cells = new System.Windows.Controls.Primitives.UniformGrid { Columns = 6, IsHitTestVisible = false };
        for (int i=0; i<6; i++)
            cells.Children.Add(new Border { CornerRadius = new CornerRadius(17), Background = Refraction.Paint("Ghost"),
                Margin = new Thickness(4,0,4,0), Child = new TextBlock { FontSize = 24, FontWeight = FontWeights.SemiBold,
                    HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center } });
        var host = new Grid { Height = 50 };
        host.Children.Add(input); host.Children.Add(cells);
        bool submitted = false;
        bool Valid(string value) => value.Length == 6 && value.All(char.IsAsciiDigit);
        void Draw()
        {
            var digits = input.Text;
            for (int i=0;i<6;i++)
            {
                var cell = (Border)cells.Children[i];
                bool filled = i < digits.Length && char.IsAsciiDigit(digits[i]);
                bool focused = input.IsKeyboardFocused && i == Math.Min(5,digits.Length);
                cell.BorderBrush = Refraction.Paint(filled ? "Live" : focused ? "Accent" : "Edge");
                cell.BorderThickness = new Thickness(filled || focused ? 2 : 1);
                var label = (TextBlock)cell.Child;
                label.Text = filled ? digits[i].ToString() : "";
                label.Foreground = Refraction.Paint(filled ? "Live" : "Ink");
            }
        }
        input.PreviewTextInput += (_,e) => e.Handled = e.Text.Length == 0 || !e.Text.All(char.IsAsciiDigit);
        DataObject.AddPastingHandler(input,(_,e) =>
        {
            if (!e.DataObject.GetDataPresent(DataFormats.UnicodeText) || e.DataObject.GetData(DataFormats.UnicodeText) is not string pasted)
            { e.CancelCommand(); return; }
            string digits = new string(pasted.Where(char.IsAsciiDigit).ToArray());
            if (pasted.Any(c=>!char.IsAsciiDigit(c) && c != ' ' && c != '-') || digits.Length is 0 or > 6)
            { e.CancelCommand(); return; }
            e.CancelCommand(); input.SelectedText = digits[..Math.Min(digits.Length,6-input.Text.Length+input.SelectionLength)];
        });
        input.TextChanged += (_,_) =>
        {
            if (input.Text.Any(c=>!char.IsAsciiDigit(c)))
            { input.Text = new string(input.Text.Where(char.IsAsciiDigit).Take(6).ToArray()); input.CaretIndex = input.Text.Length; return; }
            Draw();
            if (!submitted && Valid(input.Text))
            {
                submitted = true;
                // Let the sixth visible cell paint before closing the dialog.
                Dispatcher.BeginInvoke(System.Windows.Threading.DispatcherPriority.Background, new Action(() =>
                { if (IsVisible && Valid(input.Text)) submit(); else submitted = false; }));
            }
        };
        input.IsKeyboardFocusedChanged += (_,_) => Draw();
        AutomationProperties.SetName(input,Text("Verification code"));
        Form.Children.Add(host); Draw();
    }

    protected void CodeEntry(PasswordBox input,int count)
    {
        var cells = new System.Windows.Controls.Primitives.UniformGrid { Columns = count, IsHitTestVisible = false };
        for (int i=0; i<count; i++)
            cells.Children.Add(new Border { CornerRadius = new CornerRadius(17), Background = Refraction.Paint("Ghost"),
                Margin = new Thickness(4,0,4,0), Child = new TextBlock { FontSize = 24,
                HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center } });
        var host = new Grid { Height = 50 };
        input.Opacity = 0;
        host.Children.Add(input);
        host.Children.Add(cells);
        void Draw()
        {
            using var secure = input.SecurePassword;
            for (int i=0;i<count;i++)
            {
                var cell = (Border)cells.Children[i];
                bool focus = input.IsKeyboardFocused && i == Math.Min(count-1,secure.Length);
                cell.BorderBrush = Refraction.Paint(focus ? "Accent" : "Edge");
                cell.BorderThickness = new Thickness(focus ? 2 : 1);
                ((TextBlock)cell.Child).Text = i < secure.Length ? "•" : "";
            }
        }
        input.PasswordChanged += (_,_) => Draw();
        input.IsKeyboardFocusedChanged += (_,_) => Draw();
        AutomationProperties.SetName(input,Text("Verification code"));
        Form.Children.Add(host);
        Draw();
    }
}

internal static class Question
{
    internal static MessageBoxResult Show(Window owner,string message,string title,MessageBoxButton buttons,
        MessageBoxImage image,MessageBoxResult fallback)
    {
        var app = (MainWindow)Application.Current.MainWindow;
        var sheet = new ChoiceSheet(owner,app.Translate,title,message,
            [(buttons == MessageBoxButton.YesNo ? "Yes" : "Continue","confirm")]);
        return sheet.ShowDialog() == true ? (buttons == MessageBoxButton.YesNo ? MessageBoxResult.Yes : MessageBoxResult.OK) : fallback;
    }
}

internal sealed class CredentialDialog : FormDialog
{
    private readonly TextBox email;
    private readonly PasswordBox password = new() { MaxLength = 1024 };
    private readonly TextBox revealed = new() { MaxLength = 1024, Visibility = Visibility.Collapsed };
    private readonly CheckBox keep;
    private readonly TextBlock emailValidation = new() {
        Visibility = Visibility.Collapsed, TextWrapping = TextWrapping.Wrap,
        Margin = new Thickness(0, 5, 0, 0), FontSize = 12
    };

    /// macOS-style placeholder over a text control, hidden once it has content.
    private static FrameworkElement Placeholder(UIElement content, string hint, Func<bool> empty, out Action refresh)
    {
        var host = new Grid();
        host.Children.Add(content);
        var label = new TextBlock { Text = hint, Foreground = Refraction.Paint("Muted"), IsHitTestVisible = false,
            VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(16, 0, 0, 0), FontSize = 15 };
        host.Children.Add(label);
        refresh = () => label.Visibility = empty() ? Visibility.Visible : Visibility.Collapsed;
        return host;
    }

    internal CredentialDialog(Window owner, Func<string, string> text, string? account, bool askPassword, IEnumerable<string> remembered)
        : base(owner, text, text("Sign in with your Apple ID"))
    {
        email = new TextBox { Text = account ?? "", MaxLength = 320, MinHeight = 50, FlowDirection = FlowDirection.LeftToRight };
        keep = new CheckBox { Content = Text("Keep me signed in on this PC"), IsChecked = true,
                              Margin = new Thickness(0, 14, 0, 0) };
        Form.Children.Add(new TextBlock { Text = "Zag Loader", Foreground = Refraction.Paint("Secondary"),
            TextAlignment = TextAlignment.Center, Margin = new Thickness(0,0,0,8) });
        var emailHost = Placeholder(email, Text("name@example.com"), () => email.Text.Length == 0, out var emailHint);
        email.TextChanged += (_,_) => { emailHint(); Validate(); };
        AddField(Text("Apple ID"), email, emailHost);
        emailValidation.Text = Text("Enter a valid Apple ID email address.");
        emailValidation.Foreground = Refraction.Paint("Muted");
        AutomationProperties.SetLiveSetting(emailValidation, AutomationLiveSetting.Polite);
        Form.Children.Add(emailValidation);
        emailHint();
        var picker = new ContextMenu { Placement = System.Windows.Controls.Primitives.PlacementMode.Bottom };
        foreach (var address in remembered)
        {
            var option = new MenuItem { Header = address };
            option.Click += (_,_) =>
            {
                ClearPassword();
                email.Text = address;
                keep.IsChecked = true;
                if (askPassword) password.Focus();
            };
            picker.Items.Add(option);
        }
        if (picker.HasItems)
        {
            picker.Items.Add(new Separator());
            var other = new MenuItem { Header = Text("Use another Apple ID") };
            other.Click += (_,_) => { ClearPassword(); email.Clear(); email.Focus(); };
            picker.Items.Add(other);
            // Grey rounded pull-down with a chevron, as the macOS Menu control.
            var choose = new Button { Cursor = System.Windows.Input.Cursors.Hand, HorizontalAlignment = HorizontalAlignment.Left,
                Margin = new Thickness(0,12,0,0), Padding = new Thickness(12,6,10,6), BorderThickness = new Thickness(0),
                Background = Refraction.Paint("Edge"),
                Content = Refraction.Line(new TextBlock { Text = Text("Choose remembered Apple ID"), FontSize = 14 },
                    Refraction.Symbol("next", 11, "Ink")) };
            ((FrameworkElement)((StackPanel)choose.Content).Children[1]).Margin = new Thickness(14,0,0,0);
            ((FrameworkElement)((StackPanel)choose.Content).Children[1]).LayoutTransform = new System.Windows.Media.RotateTransform(90);
            var shape = new FrameworkElementFactory(typeof(Border));
            shape.SetValue(Border.CornerRadiusProperty, new CornerRadius(6));
            shape.SetValue(Border.BackgroundProperty, new TemplateBindingExtension(Control.BackgroundProperty));
            shape.SetValue(Border.PaddingProperty, new TemplateBindingExtension(Control.PaddingProperty));
            shape.AppendChild(new FrameworkElementFactory(typeof(ContentPresenter)));
            choose.Template = new ControlTemplate(typeof(Button)) { VisualTree = shape };
            AutomationProperties.SetName(choose, Text("Choose remembered Apple ID"));
            picker.PlacementTarget = choose;
            choose.Click += (_,_) => picker.IsOpen = true;
            Form.Children.Add(choose);
        }
        if (askPassword)
        {
            // Password with the same reveal control as macOS. A blank password
            // still reuses a saved session, exactly as before.
            var fields = new Grid();
            password.MinHeight = 50;
            revealed.MinHeight = 50;
            fields.Children.Add(password);
            fields.Children.Add(revealed);
            var eye = new Button { Cursor = System.Windows.Input.Cursors.Hand, Width = 36, Height = 36,
                HorizontalAlignment = HorizontalAlignment.Right, Margin = new Thickness(0,0,8,0),
                Background = System.Windows.Media.Brushes.Transparent, BorderThickness = new Thickness(0), Content = Refraction.Symbol("eye", 18, "Ink") };
            eye.Template = new ControlTemplate(typeof(Button)) { VisualTree = new FrameworkElementFactory(typeof(ContentPresenter)) };
            AutomationProperties.SetName(eye, Text("Show password"));
            eye.Click += (_,_) =>
            {
                var show = revealed.Visibility != Visibility.Visible;
                if (show) revealed.Text = password.Password; else { password.Password = revealed.Text; revealed.Clear(); }
                revealed.Visibility = show ? Visibility.Visible : Visibility.Collapsed;
                password.Visibility = show ? Visibility.Collapsed : Visibility.Visible;
                AutomationProperties.SetName(eye, Text(show ? "Hide password" : "Show password"));
                (show ? (Control)revealed : password).Focus();
            };
            fields.Children.Add(eye);
            var passwordHost = Placeholder(fields, Text("Password"),
                () => password.Password.Length == 0 && revealed.Text.Length == 0, out var passwordHint);
            password.PasswordChanged += (_,_) => passwordHint();
            revealed.TextChanged += (_,_) => passwordHint();
            AddField(Text("Password"), password, passwordHost);
            passwordHint();
        }
        Form.Children.Add(keep);
        Form.Children.Add(new TextBlock { Text = Text("Save the expiring developer session in Windows Credential Manager. Turning this off removes any saved session for this account. Your password is never saved."),
            FontSize = 11, Foreground = Refraction.Paint("Muted"), Margin = new Thickness(0,10,0,0), TextWrapping = TextWrapping.Wrap });
        continueButton = Actions("Continue", () => MainWindow.ValidEmail(Email.Trim()));
        Validate();
        Loaded += (_, _) => { if (account is not null && askPassword) password.Focus(); else email.Focus(); };
    }

    private Button? continueButton;
    private void Validate()
    {
        bool valid = MainWindow.ValidEmail(Email.Trim());
        if (continueButton is not null)
            continueButton.IsEnabled = valid;
        emailValidation.Visibility = !valid && Email.Trim().Length > 0
            ? Visibility.Visible : Visibility.Collapsed;
    }

    private void AddField(string label, Control field, FrameworkElement host)
    {
        var caption = new TextBlock { Text = label, FontSize = 15, FontWeight = FontWeights.SemiBold, Margin = new Thickness(0, 8, 0, 5) };
        Form.Children.Add(caption);
        AutomationProperties.SetLabeledBy(field, caption);
        AutomationProperties.SetName(field, label);
        Form.Children.Add(host);
    }

    internal string Email => email.Text;
    internal string Password => revealed.Visibility == Visibility.Visible ? revealed.Text : password.Password;
    internal bool Keep => keep.IsChecked == true;
    internal void ClearPassword() { password.Clear(); revealed.Clear(); }
}

internal sealed class ReplyDialog : FormDialog
{
    private readonly TextBox plain = new() { MaxLength = 2048 };
    private readonly PasswordBox password = new() { MaxLength = 2048 };
    private readonly bool secure;

    internal ReplyDialog(Window owner, Func<string, string> text, string message, bool secure, bool tv = false)
        : base(owner, text, text(tv ? "Pair Apple TV" : "Zag Loader"))
    {
        this.secure = secure && !tv;
        Control field = this.secure ? password : plain;
        if (tv)
        {
            Form.Children.Add(new TextBlock { Text = message, TextAlignment = TextAlignment.Center,
                TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0,0,0,16) });
            VisibleCodeEntry(plain,() => DialogResult = true);
            var submit = Actions("Pair",() => plain.Text.Length == 6 && plain.Text.All(char.IsAsciiDigit));
            submit.IsEnabled = false;
            plain.TextChanged += (_,_) => submit.IsEnabled = plain.Text.Length == 6 && plain.Text.All(char.IsAsciiDigit);
        }
        else
        {
            Row(message,field);
            Actions("Continue");
        }
        Loaded += (_, _) => field.Focus();
    }

    internal string Answer => secure ? password.Password : plain.Text;
    internal void ClearPassword() { password.Clear(); plain.Clear(); }
}

internal sealed class SettingsDialog : FormDialog
{
    internal string LanguageTag { get; private set; }
    internal string Appearance { get; private set; }
    internal string Channel { get; private set; }
    private readonly CheckBox consent;
    private readonly CheckBox completionNotifications;

    internal SettingsDialog(Window owner, Func<string, string> text, string[] languages,
                            string selectedLanguage, string selectedAppearance, string selectedChannel,
                            bool shareStatistics, bool notifyOnCompletion = false)
        : base(owner, text, text("Settings"))
    {
        LanguageTag = selectedLanguage;
        Appearance = selectedAppearance;
        Channel = selectedChannel;
        void Segments(string title,string[] names,string selected,Action<string> apply)
        {
            var rail = new System.Windows.Controls.Primitives.UniformGrid { Columns = names.Length };
            void Select(string name)
            {
                foreach (Button button in rail.Children)
                {
                    bool current = (string)button.Tag == name;
                    button.Background = current ? Refraction.Paint("Surface") : System.Windows.Media.Brushes.Transparent;
                    button.Foreground = Refraction.Paint(current ? "Ink" : "Muted");
                    AutomationProperties.SetItemStatus(button,current ? Text("Selected") : "");
                }
            }
            foreach (var name in names)
            {
                var button = new RefractionButton { Tag = name, Style = (Style)FindResource("Plain"),MinHeight = 34,
                    Content = Text(char.ToUpperInvariant(name[0])+name[1..]) };
                button.Click += (_,_) => { Select(name); apply(name); };
                rail.Children.Add(button);
            }
            Select(selected);
            Form.Children.Add(new TextBlock { Text = Text(title), Margin = new Thickness(0,14,0,6) });
            Form.Children.Add(new Border { Background = Refraction.Paint("Edge"), CornerRadius = new CornerRadius(18),
                Padding = new Thickness(3), Child = rail });
        }
        Segments("Appearance",["System","Light","Dark"],Appearance,value => Appearance = value);
        Form.Children.Add(new TextBlock { Text = Text("System follows your Windows appearance."), FontSize = 12,
            Foreground = Refraction.Paint("Secondary"), Margin = new Thickness(4,6,0,0), TextWrapping = TextWrapping.Wrap });
        consent = new CheckBox { Content = Text("Share anonymous usage statistics?"), IsChecked = shareStatistics,
                                 Margin = new Thickness(0, 14, 0, 4) };
        Form.Children.Add(consent);
        Form.Children.Add(new TextBlock
        {
            Text = Text("Help improve Zag Loader by sharing anonymous download, installation and activation statistics. Apple IDs, device identifiers, credentials and pairing files are never collected."),
            TextWrapping = TextWrapping.Wrap
        });
        Form.Children.Add(new TextBlock { Text = Text("Notifications"), FontWeight = FontWeights.SemiBold,
            Margin = new Thickness(0,18,0,6) });
        completionNotifications = new CheckBox { Content = Text("Notify when an operation finishes"), IsChecked = notifyOnCompletion };
        Form.Children.Add(completionNotifications);
        Form.Children.Add(new TextBlock { Text = Text("Windows notification settings control whether native notifications are displayed."),
            Foreground = Refraction.Paint("Muted"), FontSize = 12, TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0,4,0,8) });
        var notificationStatus = new TextBlock { TextWrapping = TextWrapping.Wrap, Foreground = Refraction.Paint("Muted"), FontSize = 12 };
        var notifyActions = new WrapPanel();
        var test = new RefractionButton { Content = Text("Send Test Notification"), Margin = new Thickness(0,0,8,6) };
        test.Click += (_,_) =>
        {
            test.IsEnabled = false;
            notificationStatus.Text = Text("Test scheduled for five seconds from now. Switch to another app.");
            var timer = new System.Windows.Threading.DispatcherTimer { Interval = TimeSpan.FromSeconds(5) };
            timer.Tick += (_,_) =>
            {
                timer.Stop(); test.IsEnabled = true;
                if (!owner.IsLoaded) return;
                bool sent = false;
                try { sent = NativeCompletionNotifications.Show(owner,Text("Zag Loader"),Text("Completion notifications are working.")); }
                catch (Exception e) when (e is InvalidOperationException or System.ComponentModel.Win32Exception or System.Runtime.InteropServices.ExternalException) { }
                notificationStatus.Text = Text(sent ? "Notification requested. Check Windows notifications." : "Windows could not accept the notification request.");
            };
            timer.Start();
        };
        var open = new RefractionButton { Content = Text("Open Notification Settings"), Margin = new Thickness(0,0,0,6) };
        open.Click += (_,_) =>
        {
            try { System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo("ms-settings:notifications") { UseShellExecute = true }); }
            catch (System.ComponentModel.Win32Exception) { notificationStatus.Text = Text("Open Settings → System → Notifications."); }
        };
        notifyActions.Children.Add(test); notifyActions.Children.Add(open);
        Form.Children.Add(notifyActions); Form.Children.Add(notificationStatus);
        // Same list as the macOS Settings section, with Windows modifiers.
        Form.Children.Add(new TextBlock { Text = Text("Keyboard Shortcuts"), Margin = new Thickness(0,18,0,6) });
        var shortcuts = new Grid();
        shortcuts.ColumnDefinitions.Add(new ColumnDefinition());
        shortcuts.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var rows = new (string, string)[] { ("Import IPA","Ctrl+O"), ("Refresh devices","Ctrl+R"),
            ("Manage App IDs","Ctrl+Shift+A"), ("Manage Pairing File…","Ctrl+P"), ("Manage Certificates…","Ctrl+Shift+C"),
            ("Settings","Ctrl+,") };
        foreach (var (title, keys) in rows)
        {
            var index = shortcuts.RowDefinitions.Count;
            shortcuts.RowDefinitions.Add(new RowDefinition { Height = new GridLength(24) });
            var name = new TextBlock { Text = Text(title), VerticalAlignment = VerticalAlignment.Center };
            var hint = new TextBlock { Text = keys, Foreground = Refraction.Paint("Muted"), VerticalAlignment = VerticalAlignment.Center };
            Grid.SetRow(name, index); Grid.SetRow(hint, index); Grid.SetColumn(hint, 1);
            shortcuts.Children.Add(name); shortcuts.Children.Add(hint);
        }
        Form.Children.Add(shortcuts);
        Actions("Save");
    }

    internal bool ShareStatistics => consent.IsChecked == true;
    internal bool NotifyOnCompletion => completionNotifications.IsChecked == true;
}

internal sealed class VerificationDialog : FormDialog
{
    private readonly PasswordBox code = new() { MaxLength = 16 };
    internal string Answer { get; private set; } = "";

    internal VerificationDialog(Window owner, Func<string, string> text, string message)
        : base(owner, text, text("Apple ID verification"))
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
            var button = new RefractionButton { Content = Text(parts[1]), Margin = new Thickness(0, 0, 6, 6) };
            button.Foreground = Refraction.Paint("Accent");
            button.Click += (_, _) => { Answer = option; DialogResult = true; };
            methods.Children.Add(button);
        }
        if (codeAllowed)
        {
            Form.Children.Add(new TextBlock { Text = Text("Enter the six-digit verification code."),
                Foreground = Refraction.Paint("Secondary"), TextAlignment = TextAlignment.Center, Margin = new Thickness(0,0,0,16) });
            CodeEntry(code,6);
            var verify = Actions("Verify",() =>
            {
                Answer = code.Password;
                return Answer.Count(char.IsAsciiDigit) == 6 &&
                       Answer.All(character => char.IsAsciiDigit(character) || character is '-' or ' ');
            },cancel:false);
            verify.IsEnabled = false;
            code.PasswordChanged += (_,_) =>
            {
                using var value = code.SecurePassword;
                verify.IsEnabled = value.Length >= 6;
            };
            Loaded += (_,_) => code.Focus();
        }
        var instruction = string.Join("\n",headings.Where(x => x != "Apple verification options:"));
        if (instruction.Length > 0)
            Form.Children.Add(new TextBlock { Text = instruction, TextWrapping = TextWrapping.Wrap });
        if (codeAllowed && methods.Children.Count > 0)
        {
            Form.Children.Add(new Border { Background = Refraction.Paint("Edge"), Height = 1, Margin = new Thickness(0,16,0,14) });
            Form.Children.Add(new TextBlock { Text = Text("Didn’t receive a code?"), FontWeight = FontWeights.SemiBold });
        }
        Form.Children.Add(methods);
        Form.Children.Add(Cancel());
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
    internal bool Import { get; private set; }
    internal CertificateRow? Revoke { get; private set; }
    internal CertificateRow? Export { get; private set; }

    internal CertificatesDialog(Window owner, Func<string, string> text, List<CertificateRow> rows,
                                string account, string team, bool permitRevocation)
        : base(owner, text, text("Manage Certificates"))
    {
        Width = 596;
        Form.Children.Add(new TextBlock { Text = Text("Apple Personal Team"), TextAlignment = TextAlignment.Center,
            Foreground = Refraction.Paint("Secondary"), Margin = new Thickness(0,0,0,16) });
        Form.Children.Add(new TextBlock { Text = account+" · "+team, TextWrapping = TextWrapping.Wrap,
            Foreground = Refraction.Paint("Secondary"), Margin = new Thickness(0,0,0,10) });
        // One card per certificate with its own actions, as on macOS.
        Button Small(string title, string? glyph, string ink = "Ink")
        {
            var button = new Button { Style = (Style)FindResource("Plain"), HorizontalAlignment = HorizontalAlignment.Left,
                Cursor = System.Windows.Input.Cursors.Hand, Margin = new Thickness(0,6,0,0), Padding = new Thickness(12,5,12,5),
                Background = Refraction.Paint("Edge"), BorderThickness = new Thickness(0),
                Content = glyph is null ? new TextBlock { Text = Text(title), Foreground = Refraction.Paint(ink) }
                    : Refraction.Line(Refraction.Symbol(glyph,15,"Ink"), new TextBlock { Text = "  " + Text(title) }) };
            AutomationProperties.SetName(button, Text(title));
            return button;
        }
        var cards = new StackPanel();
        foreach (var row in rows)
        {
            var card = new StackPanel();
            card.Children.Add(new TextBlock { Text = row.Name, FontWeight = FontWeights.SemiBold, FontSize = 15 });
            card.Children.Add(new TextBlock { Text = Text("SN ") + row.Serial, FontSize = 12, Margin = new Thickness(0,5,0,0),
                FontFamily = new System.Windows.Media.FontFamily("Cascadia Mono, Consolas"), TextWrapping = TextWrapping.Wrap });
            var expired = row.Expires <= DateTimeOffset.Now;
            card.Children.Add(new TextBlock { Text = Text("Expires {0}").Replace("{0}", row.Expires.ToString("d MMM yyyy")),
                FontSize = 12, Margin = new Thickness(0,5,0,0), Foreground = Refraction.Paint(expired ? "Attention" : "Secondary") });
            var keyMark = Refraction.Symbol(row.HasKey ? "checkcircle" : "info",14,row.HasKey ? "Live" : "Secondary");
            card.Children.Add(Refraction.Line(keyMark, new TextBlock { FontSize = 12, Margin = new Thickness(8,0,0,0),
                Foreground = Refraction.Paint(row.HasKey ? "Live" : "Secondary"),
                Text = Text(row.HasKey ? "Matching Zag Loader signing key found" : "No matching Zag Loader key found") }));
            ((FrameworkElement)card.Children[^1]).Margin = new Thickness(0,5,0,0);
            if (permitRevocation && row.HasKey && !expired)
            {
                var export = Small("Export PKCS#12…","share");
                export.Click += (_, _) => { Export = row; DialogResult = true; };
                card.Children.Add(export);
            }
            if (permitRevocation)
            {
                var revoke = Small("Revoke Certificate…",null,"Attention");
                revoke.Click += (_, _) => { Revoke = row; DialogResult = true; };
                card.Children.Add(revoke);
            }
            cards.Children.Add(new Border { Background = Refraction.Paint("Surface"), CornerRadius = new CornerRadius(18),
                Padding = new Thickness(14,12,14,12), Margin = new Thickness(0,0,0,8), Child = card });
        }
        if (rows.Count == 0)
            Form.Children.Add(new TextBlock { Text = Text("No eligible development certificates"), FontWeight = FontWeights.SemiBold,
                TextAlignment = TextAlignment.Center, Margin = new Thickness(0,16,0,4) });
        else
        {
            var scroller = new ScrollViewer { Content = cards, MaxHeight = 320, VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
            AutomationProperties.SetName(scroller, Text("Certificates"));
            Form.Children.Add(scroller);
        }
        Form.Children.Add(new TextBlock { Text = Text("Import or export a matching signing identity. Revocation requires separate confirmation and may invalidate apps on all devices."),
            Foreground = Refraction.Paint("Secondary"), FontSize = 12, TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0,8,0,4) });
        if (rows.Count > 0 && permitRevocation)
        {
            var import = Small("Import Certificate…",null);
            import.Margin = new Thickness(0,8,0,0);
            import.Click += (_, _) => { Import = true; DialogResult = true; };
            Form.Children.Add(import);
        }
        Actions("Done",cancel:false);
    }
}

internal sealed class ChoiceSheet : FormDialog
{
    internal string? Answer { get; private set; }

    internal ChoiceSheet(Window owner, Func<string,string> text, string title, string explanation,
                         IEnumerable<(string Label, string Value)> options, bool destructive = false)
        : base(owner, text, text(title))
    {

        Form.Children.Add(new TextBlock { Text = Text(explanation), TextWrapping = TextWrapping.Wrap,
                                          Margin = new Thickness(0, 10, 0, 14) });
        if (destructive)
        {
            var list = new RefractionList { MaxHeight = 240 };
            var marks = new List<(RefractionTile Tile, ContentControl Mark)>();
            foreach (var (name,protocol) in options)
            {
                // Name, expiry and serial on separate lines, as on macOS.
                var parts = name.Split('\n');
                var details = new StackPanel { Margin = new Thickness(12,0,8,0) };
                details.Children.Add(new TextBlock { Text = parts[0], FontSize = 15, FontWeight = FontWeights.SemiBold,
                    TextWrapping = TextWrapping.Wrap });
                foreach (var (part, index) in parts.Skip(1).Select((value, index) => (value, index)))
                {
                    var line = new TextBlock { Text = part, FontSize = 12, Margin = new Thickness(0,4,0,0) };
                    if (index == 1) line.FontFamily = new System.Windows.Media.FontFamily("Cascadia Mono, Consolas");
                    details.Children.Add(line);
                }
                var mark = new ContentControl { Content = Refraction.Symbol("circle",18,"Muted"), VerticalAlignment = VerticalAlignment.Center };
                var row = new DockPanel();
                var icon = Refraction.Symbol("idcard",22,"Ink");
                icon.VerticalAlignment = VerticalAlignment.Center;
                DockPanel.SetDock(icon, Dock.Left);
                DockPanel.SetDock(mark, Dock.Right);
                row.Children.Add(icon); row.Children.Add(mark); row.Children.Add(details);
                var tile = new RefractionTile { Tag = (name,protocol), Content = row };
                AutomationProperties.SetName(tile, string.Join(", ", parts));
                marks.Add((tile, mark));
                list.Items.Add(tile);
            }
            list.SelectionChanged += (_,_) =>
            {
                foreach (var (tile, mark) in marks)
                    mark.Content = Refraction.Symbol(tile.IsSelected ? "checkcircle" : "circle",18,tile.IsSelected ? "Accent" : "Muted");
            };
            Form.Children.Add(list);
            var warningIcon = Refraction.Symbol("warning",16,"Attention");
            warningIcon.VerticalAlignment = VerticalAlignment.Top;
            warningIcon.Margin = new Thickness(0,2,10,0);
            var warning = new DockPanel { Margin = new Thickness(0,16,0,0) };
            DockPanel.SetDock(warningIcon, Dock.Left);
            warning.Children.Add(warningIcon);
            warning.Children.Add(new TextBlock { Text = Text("Apps signed with the selected certificate may stop working on all devices. Only that certificate will be revoked; a replacement will be requested automatically."),
                TextWrapping = TextWrapping.Wrap, Foreground = Refraction.Paint("Attention"), FontSize = 13 });
            Form.Children.Add(warning);
            var replace = Actions("Revoke & Continue",() =>
            {
                if (list.SelectedItem is not RefractionTile { Tag: ValueTuple<string,string> choice }) return false;
                if (Question.Show(this,choice.Item1+"\n\n"+
                    Text("Revoke this certificate and request a replacement? Every app signed with it may stop working on all devices."),
                    Text("Revoke Certificate"),MessageBoxButton.YesNo,MessageBoxImage.Warning,MessageBoxResult.No) != MessageBoxResult.Yes)
                    return false;
                Answer = choice.Item2;
                return true;
            });
            replace.IsEnabled = false;
            list.SelectionChanged += (_,_) => replace.IsEnabled = list.SelectedItem != null;
            return;
        }
        var choices = options.ToList();
        if (choices.Count == 1)
        {
            // A single confirmation is a primary action, as in the macOS
            // standard dialog: the Seal surface, not a list row.
            var (label, value) = choices[0];
            Actions(label, () => { Answer = value; return true; });
            return;
        }
        foreach (var (label, value) in choices)
        {
            var action = new RefractionButton { HorizontalContentAlignment = HorizontalAlignment.Left,
                Content = new TextBlock { Text = Text(label), TextWrapping = TextWrapping.Wrap },
                Margin = new Thickness(0, 4, 0, 4), MinHeight = 44 };
            AutomationProperties.SetName(action, Text(label));
            action.Click += (_, _) =>
            {
                Answer = value;
                DialogResult = true;
            };
            Form.Children.Add(action);
        }
        Form.Children.Add(Cancel());
    }
}

// The macOS first-launch question: same title, explanation and two equal
// choices. Neither is the default or the cancel action.
internal sealed class ConsentSheet : FormDialog
{
    internal bool? Allowed { get; private set; }

    internal ConsentSheet(Window owner, Func<string,string> text)
        : base(owner, text, text("Share anonymous usage statistics?"))
    {
        Form.Children.Add(new TextBlock { Text = Text("Help improve Zag Loader by sharing anonymous download, installation and activation statistics. Apple IDs, device identifiers, credentials and pairing files are never collected."),
            TextWrapping = TextWrapping.Wrap, TextAlignment = TextAlignment.Center, Margin = new Thickness(0, 0, 0, 18) });
        var choices = new System.Windows.Controls.Primitives.UniformGrid { Columns = 2 };
        foreach (var (label, allowed) in new[] { ("Don't Share", false), ("Share Statistics", true) })
        {
            var choice = new RefractionButton { Content = new TextBlock { Text = Text(label), TextWrapping = TextWrapping.Wrap,
                TextAlignment = TextAlignment.Center }, MinHeight = 44, Margin = new Thickness(allowed ? 6 : 0, 0, allowed ? 0 : 6, 0) };
            AutomationProperties.SetName(choice, Text(label));
            choice.Click += (_, _) => { Allowed = allowed; DialogResult = true; };
            choices.Children.Add(choice);
        }
        Form.Children.Add(choices);
    }
}

internal sealed class IpaDialog : FormDialog
{
    internal List<string> Arguments { get; } = [];

    internal IpaDialog(Window owner, Func<string,string> text, System.Text.Json.JsonElement ipa)
        : base(owner, text, text("Install IPA"))
    {
        Form.Children.Add(new TextBlock { Text = ipa.Text("name"), FontSize = 21,
            FontWeight = FontWeights.SemiBold, TextWrapping = TextWrapping.Wrap });
        Form.Children.Add(new TextBlock { Text = ipa.Text("bundle"), TextWrapping = TextWrapping.Wrap });
        TextBox Field(string label, string current, int limit)
        {
            var field = new TextBox { Text = current, MaxLength = limit };
            Row(Text(label), field);
            return field;
        }
        var name = Field("Display Name", ipa.Text("name"), 120);
        var version = Field("Version", ipa.Text("version"), 39);
        var build = Field("Build", ipa.Text("build"), 39);
        var instance = Field("Separate installation identifier (optional)", "", 48);
        var sharing = new CheckBox { Content = Text("File Sharing"), IsChecked = ipa.Flag("fileSharing"),
                                     Margin = new Thickness(0, 12, 0, 8) };
        Form.Children.Add(sharing);
        var remove = new CheckBox { Content = Text("Remove extensions"), IsChecked = false };
        if (ipa.Field("extensions") is { ValueKind: System.Text.Json.JsonValueKind.Array } extensions &&
            extensions.GetArrayLength() > 0)
        {
            Form.Children.Add(new TextBlock { Text = string.Join("\n", extensions.EnumerateArray().Select(e => e.GetString())),
                                              TextWrapping = TextWrapping.Wrap });
            Form.Children.Add(remove);
        }
        var warning = new TextBlock { TextWrapping = TextWrapping.Wrap };
        Form.Children.Add(warning);
        Actions("Continue", () =>
        {
            const string number = @"\A[0-9]{1,9}(?:\.[0-9]{1,9}){0,3}\z";
            if (string.IsNullOrWhiteSpace(name.Text) || !System.Text.RegularExpressions.Regex.IsMatch(version.Text, number)
                || !System.Text.RegularExpressions.Regex.IsMatch(build.Text, number)
                || !System.Text.RegularExpressions.Regex.IsMatch(instance.Text, @"\A[A-Za-z0-9-]{0,48}\z"))
            {
                warning.Text = Text("Enter an app name, numeric version and build. Use letters, digits and hyphens for the optional identifier.");
                return false;
            }
            if (remove.IsChecked == true && Question.Show(this,
                Text("Remove all extensions from the installation copy? Some app features may stop working."),
                Title, MessageBoxButton.YesNo, MessageBoxImage.Warning, MessageBoxResult.No) != MessageBoxResult.Yes)
                return false;
            if (name.Text != ipa.Text("name")) Arguments.Add("--display-name=" + name.Text.Trim());
            if (version.Text != ipa.Text("version")) Arguments.Add("--custom-version=" + version.Text);
            if (build.Text != ipa.Text("build")) Arguments.Add("--custom-build=" + build.Text);
            if (instance.Text.Length > 0) Arguments.Add("--instance=" + instance.Text);
            if (sharing.IsChecked != ipa.Flag("fileSharing"))
                Arguments.Add("--file-sharing=" + (sharing.IsChecked == true ? "enabled" : "disabled"));
            if (remove.IsChecked == true) Arguments.Add("--remove-extensions");
            return true;
        });
    }
}

internal sealed class InstalledAppsSheet : FormDialog
{
    internal InstalledAppsSheet(Window owner,Func<string,string> text,string device,string[] apps)
        : base(owner,text,text("Installed Apps"))
    {
        Form.Children.Add(new TextBlock { Text = device, FontWeight = FontWeights.SemiBold });
        var search = new TextBox { MaxLength = 128 };
        Row(Text("Search"),search);
        var list = new RefractionList { Height = 320 };
        AutomationProperties.SetName(list,Text("Installed Apps"));
        void Filter()
        {
            list.Items.Clear();
            foreach (var app in apps.Where(value => value.Contains(search.Text.Trim(),StringComparison.CurrentCultureIgnoreCase)))
                list.Items.Add(new RefractionTile { Content = new TextBlock { Text = app, TextWrapping = TextWrapping.Wrap } });
            if (list.Items.Count == 0)
                list.Items.Add(new RefractionTile { Content = Text("No matching applications"), IsEnabled = false });
        }
        search.TextChanged += (_,_) => Filter();
        Filter();
        Form.Children.Add(list);
        Actions("Close",cancel:false);
    }
}
