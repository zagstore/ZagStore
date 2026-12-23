namespace ZagLoader;

/// Apple ID account actions. The same rules as DesktopAccountMenu.swift on
/// macOS: labels, order and availability must stay identical on both.
internal enum AccountAction { SignIn, CheckAppIds, ManageCertificates, SignOut, SignOutAndForget }

internal static class AccountMenu
{
    /// Authenticated only while the locally saved developer session is valid
    /// for at least another minute (the engine's own reuse margin). A saved
    /// email address, account record or team name alone is never enough.
    internal static bool Authenticated(long? expires, DateTimeOffset now) =>
        expires is { } unix && unix > now.ToUnixTimeSeconds() + 60;

    internal static IReadOnlyList<AccountAction> Actions(bool authenticated) => authenticated
        ? [AccountAction.CheckAppIds, AccountAction.ManageCertificates, AccountAction.SignOut, AccountAction.SignOutAndForget]
        : [AccountAction.SignIn, AccountAction.SignOutAndForget];

    /// Translation-catalogue keys (Localizations/*.lproj), shared with macOS.
    internal static string Title(AccountAction action) => action switch
    {
        AccountAction.SignIn => "Sign In",
        AccountAction.CheckAppIds => "Check App IDs",
        AccountAction.ManageCertificates => "Manage Certificates",
        AccountAction.SignOut => "Sign Out",
        AccountAction.SignOutAndForget => "Sign Out & Forget",
        _ => throw new ArgumentOutOfRangeException(nameof(action))
    };

    internal static bool Destructive(AccountAction action) => action == AccountAction.SignOutAndForget;

    internal const string ForgetConfirmation =
        "Forget this Apple ID on this computer? Its saved session and list entry are removed. " +
        "Signing certificates, installed apps and other Apple IDs are not affected.";

    /// Sign Out keeps the remembered account; only Sign Out & Forget removes
    /// it, and only that one account (case-insensitively, keeping the others'
    /// spelling and order).
    internal static List<string> Remembered(IEnumerable<string> accounts, string email, bool forget) =>
        forget ? accounts.Where(a => !string.Equals(a, email, StringComparison.OrdinalIgnoreCase)).ToList()
               : accounts.ToList();

    /// The selected account after the action: unchanged after Sign Out;
    /// after forgetting the selected account, the first remaining one.
    internal static string? Active(string? active, IReadOnlyList<string> remaining) =>
        active is not null && remaining.Contains(active, StringComparer.OrdinalIgnoreCase) ? active : remaining.FirstOrDefault();
}
