namespace ZagLoader;

/// What an operation may show and wait for. Apple ID work (sign-in, Sign Out,
/// Check App IDs, certificates) is not an installation: it never shows the
/// installation progress pill or Cancel installation, and it does not wait
/// for device discovery, which it does not use.
internal enum OperationScope { Installation, Device, Account }

internal static class OperationUi
{
    internal static bool ShowsInstallationProgress(OperationScope scope) => scope == OperationScope.Installation;

    internal static bool WaitsForDeviceDiscovery(OperationScope scope) => scope != OperationScope.Account;
}

/// Title of an engine prompt, as on macOS (`DesktopConfirmation.title`).
/// Each operation names its own step; installation wording appears only while
/// an installation runs, whatever word or text the engine sends.
internal static class Confirmations
{
    internal const string Neutral = "Your confirmation is required";

    private static readonly Dictionary<string, string> Steps = new(StringComparer.Ordinal)
    {
        ["KEYCHAIN"] = "Keychain access required",
        ["ANISETTE"] = "Sign in with your Apple ID",
        ["CREATE"] = "Signing Identity", ["RETRY-CERTIFICATE"] = "Signing Identity",
        ["REVOKE-CERTIFICATE"] = "Revoke Certificate",
        ["ACCOUNT"] = "Signing Setup", ["SETUP"] = "Signing Setup", ["HANDOFF"] = "Signing Setup",
        ["IMPORT-APP-IDS"] = "App IDs",
    };

    private static readonly HashSet<string> InstallationWords = new(StringComparer.Ordinal)
        { "INSTALL", "LOCAL-BUILD", "REMOVE EXTENSIONS", "AUTO-RECOVER", "AUTO-UPGRADE", "PROVISION", "RUNTIME-GROUP", "ADDRESSING", "MEMORY" };

    private static readonly string[] InstallationPrefixes = ["INSTALL ", "REINSTALL ", "UPDATE ", "UPGRADE ", "REPLACE ", "IMPORT-"];

    internal static bool IsInstallationWord(string word) =>
        InstallationWords.Contains(word) || InstallationPrefixes.Any(prefix => word.StartsWith(prefix, StringComparison.Ordinal));

    /// Catalogue key of the title of an engine confirmation.
    internal static string Title(string confirmation, OperationScope scope) =>
        Steps.TryGetValue(confirmation, out var step) ? step
        : scope == OperationScope.Installation && IsInstallationWord(confirmation) ? "Confirm installation" : Neutral;

    /// Catalogue key of the confirming button: the engine's validated action.
    internal static string Action(string? action) => action switch
    {
        "Install" or "Upgrade" or "Replace" or "Continue" or "Resume Setup" or "Create Certificate" or "Update"
            or "Reinstall" or "Request" or "Remove extensions" or "Revoke Certificate" => action,
        _ => "Continue",
    };
}
