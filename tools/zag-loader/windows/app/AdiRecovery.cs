namespace ZagLoader;

/// Setting up a new local authentication (ADI) device for one Apple ID after
/// Apple declined a sign-in that used its saved device (-29004). Offered at
/// most once per Apple ID per app session, only after the engine signals it,
/// and only started after explicit confirmation. The engine archives and
/// verifies the old device before setting it aside, and refuses a second
/// recovery for the same Apple ID within a day.
internal static class AdiRecovery
{
    // Translation-catalogue keys (Localizations/*.lproj).
    internal const string Title = "Set Up New Authentication Device";
    internal const string Explanation =
        "Apple declined this sign-in at its first step. Setting up a new local authentication device for this Apple ID may help, " +
        "but is not guaranteed. The current device is archived on this PC, not deleted. " +
        "Other Apple IDs, sessions, certificates, apps and pairings are not affected.";
    internal const string Ready = "New authentication device ready. Sign in to continue.";
    internal const string Recent = "A new authentication device was already set up for this Apple ID today. Try again tomorrow.";
    internal const string Limit = "This Apple ID already has the maximum number of archived authentication devices.";

    /// Offer only when the engine signalled it during this failed operation,
    /// for the Apple ID that was submitted, and not already offered.
    internal static bool ShouldOffer(bool operationFailed, string? signalledAccount, ISet<string> offered) =>
        operationFailed && !string.IsNullOrWhiteSpace(signalledAccount) && !offered.Contains(signalledAccount);

    /// What to tell the user after the engine's answer, and whether to start
    /// the sign-in that provisions the new device. Without a saved device the
    /// next sign-in provisions one anyway.
    internal static (string Message, bool SignIn) Outcome(bool recovered, string reason) => recovered || reason == "no_profile"
        ? (Ready, true)
        : (reason == "recent" ? Recent : Limit, false);
}
