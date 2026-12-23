using System.Diagnostics;
using System.Reflection;
using System.Text;
using System.Text.RegularExpressions;

namespace ZagLoader;

/// Setting up a new local authentication (ADI) device for one Apple ID after
/// Apple declined a sign-in that used its saved device (-29004). The engine
/// decides eligibility; the window only presents it. The automatic offer
/// appears at most once per Apple ID per app session, but an eligible Apple
/// ID stays reachable from the error notice and the account menu until it is
/// recovered or signs in, also when the modal was dismissed and when the
/// Apple ID is not in the list. Nothing starts without explicit
/// confirmation, and the engine archives and verifies the old device before
/// setting it aside, and refuses a second recovery for the same Apple ID
/// within a day or beyond the archive limit. A device is never replaced
/// automatically.
internal static class AdiRecovery
{
    // Translation-catalogue keys (Localizations/*.lproj).
    internal const string Title = "Set Up New Authentication Device";
    internal const string Action = "Set Up New Authentication Device…";
    internal const string Explanation =
        "Apple declined this sign-in at its first step. Setting up a new local authentication device for this Apple ID may help, " +
        "but is not guaranteed. The current device is archived on this PC, not deleted. " +
        "Other Apple IDs, sessions, certificates, apps and pairings are not affected.";
    internal const string Ready = "New authentication device ready. Sign in to continue.";
    internal const string Recent = "A new authentication device was already set up for this Apple ID today. Try again tomorrow.";
    internal const string Limit = "This Apple ID already has the maximum number of archived authentication devices.";

    /// Where a recovery was opened from (diagnostics only).
    internal enum Source { Automatic, Notice, Menu }

    internal enum Presentation { None, Automatic, Suppressed }

    /// After a failed operation for which the engine signalled recovery for
    /// the submitted Apple ID: the modal once per Apple ID per app session,
    /// afterwards suppressed (the notice and menu still offer it).
    internal static Presentation Decide(bool operationFailed, string? signalledAccount, ISet<string> presented) =>
        !operationFailed || string.IsNullOrWhiteSpace(signalledAccount) ? Presentation.None
        : presented.Contains(signalledAccount) ? Presentation.Suppressed : Presentation.Automatic;

    internal static bool ShouldOffer(bool operationFailed, string? signalledAccount, ISet<string> offered) =>
        Decide(operationFailed, signalledAccount, offered) == Presentation.Automatic;

    /// The Apple ID the failure notice offers recovery for, independent of
    /// the remembered list and of a dismissed modal.
    internal static string? NoticeAccount(bool operationFailed, string? signalledAccount, ISet<string> eligible) =>
        operationFailed && !string.IsNullOrWhiteSpace(signalledAccount) && eligible.Contains(signalledAccount)
            ? signalledAccount : null;

    /// What to tell the user after the engine's answer, and whether to start
    /// the sign-in that provisions the new device. Without a saved device the
    /// next sign-in provisions one anyway.
    internal static (string Message, bool SignIn) Outcome(bool recovered, string reason) => recovered || reason == "no_profile"
        ? (Ready, true)
        : (reason == "recent" ? Recent : Limit, false);

    /// The outcome's diagnostic name (fixed vocabulary, never engine text).
    internal static string OutcomeName(bool recovered, string reason) =>
        recovered ? "recovered" : reason is "no_profile" or "recent" or "limit" ? reason : "unknown";

    /// Whether the Apple ID no longer needs recovery after this outcome.
    internal static bool Resolved(bool recovered, string reason) => recovered || reason == "no_profile";

    internal static string Name(Source source) => source switch
    {
        Source.Automatic => "automatic", Source.Notice => "notice", _ => "menu"
    };
}

/// The exact source revision of this build (the SDK records the commit in
/// the informational version, "1.2.3+<sha>"), or "unknown".
internal static class BuildRevision
{
    internal static string From(string? informational)
    {
        var plus = informational?.IndexOf('+') ?? -1;
        var sha = plus < 0 ? "" : informational![(plus + 1)..];
        return Regex.IsMatch(sha, @"\A[0-9a-f]{7,40}\z") ? sha[..Math.Min(12, sha.Length)] : "unknown";
    }

    internal static string Current { get; } = From(typeof(BuildRevision).Assembly
        .GetCustomAttribute<AssemblyInformationalVersionAttribute>()?.InformationalVersion);
}

/// Recovery lifecycle for Copy Diagnostics, kept for the whole app session so
/// a report copied after the modal, a later notice action or the follow-up
/// sign-in still shows every step. Fixed phase and value words only: never an
/// Apple ID, identifier or engine text.
internal sealed class RecoveryLog
{
    private const int Limit = 2000;
    private static readonly Regex Word = new(@"\A[a-z_]{1,32}\z");
    private readonly StringBuilder text = new();
    private readonly Stopwatch clock = Stopwatch.StartNew();

    internal bool IsEmpty => text.Length == 0;

    internal string Text => text.ToString();

    internal void Add(string phase, params (string Name, string Value)[] facts)
    {
        if (!Word.IsMatch(phase) || facts.Any(f => !Word.IsMatch(f.Name) || !Word.IsMatch(f.Value)))
            throw new ArgumentException("Invalid recovery diagnostic.");
        var line = $"+{clock.ElapsedMilliseconds} ms {phase}" + string.Concat(facts.Select(f => $" {f.Name}={f.Value}"));
        if (text.Length + line.Length + 1 <= Limit) text.Append(line).Append('\n');
    }
}
