using ZagLoader;

var now = DateTimeOffset.FromUnixTimeSeconds(1_800_000_000);
long valid = now.ToUnixTimeSeconds() + 3600, expired = now.ToUnixTimeSeconds() - 1, soon = now.ToUnixTimeSeconds() + 30;
var sessions = new (string, long?)[] { ("first@example.invalid", valid), ("second@example.invalid", expired),
                                       ("third@example.invalid", null), ("fourth@example.invalid", soon) };
int passed = 0;
void Check(bool ok, string label) { if (!ok) { Console.Error.WriteLine("FAIL: " + label); Environment.Exit(1); } passed++; Console.WriteLine("PASS: " + label); }

Check(SessionReuse.Account("first@example.invalid", sessions, now) == "first@example.invalid",
      "a selected Apple ID with a valid saved session is reused without a password prompt");
Check(SessionReuse.Account("FIRST@example.invalid", sessions, now) == "first@example.invalid",
      "account matching is case-insensitive and keeps the stored spelling");
Check(SessionReuse.Account("second@example.invalid", sessions, now) is null, "an expired session still prompts");
Check(SessionReuse.Account("third@example.invalid", sessions, now) is null, "an account without a saved session still prompts");
Check(SessionReuse.Account("fourth@example.invalid", sessions, now) is null, "a session expiring within a minute still prompts");
Check(SessionReuse.Account(null, sessions, now) is null, "no selected account never reuses another account's session");
Check(SessionReuse.Account("other@example.invalid", sessions, now) is null, "switching to an unknown account prompts");
Check(SessionReuse.Account("second@example.invalid", sessions, now) is null &&
      SessionReuse.Account("first@example.invalid", sessions, now) == "first@example.invalid",
      "switching between accounts follows each account's own session");
var reply = System.Text.Json.JsonDocument.Parse(SessionReuse.Reply("first@example.invalid")).RootElement;
Check(reply.GetProperty("email").GetString() == "first@example.invalid" && reply.GetProperty("password").GetString() == ""
      && reply.GetProperty("keep").GetBoolean() && reply.EnumerateObject().Count() == 3,
      "the reply carries only the account, an empty password and keep=true, as on macOS");

// Usage statistics: nothing is queued or sent without a recorded "allowed" decision.
const string Id = "0123456789abcdef0123456789abcdef";
Check(Analytics.ConsentedClient(null, Id) is null, "a pre-1.2.1 (6) identifier without a recorded decision is not consent");
Check(Analytics.ConsentedClient("declined", Id) is null, "a declined decision never yields an identifier");
Check(Analytics.ConsentedClient("yes", Id) is null && Analytics.NormaliseConsent("yes") is null, "unknown decision values are no decision");
Check(Analytics.ConsentedClient("allowed", "not-a-client") is null, "an invalid identifier is never used");
Check(Analytics.ConsentedClient("allowed", Id) == Id, "an allowed decision uses its identifier");

var root = Path.Combine(Path.GetTempPath(), "zag-analytics-test-" + Guid.NewGuid().ToString("N"));
var queue = Path.Combine(root, "Analytics-v1");
var requests = new Recorder();
using (var analytics = new Analytics(root, requests))
{
    Directory.CreateDirectory(queue);
    // A milestone left by a test installation, and one written by the engine.
    File.WriteAllText(Path.Combine(queue, "loader_first_launch.json"),
        "{\"event\":\"loader_first_launch\",\"client_id\":\"" + Id + "\",\"operation_id\":\"" + Id + "\",\"store_version\":\"\"}");
    File.WriteAllText(Path.Combine(queue, "engine.json"),
        "{\"event\":\"ipa_installed\",\"client_id\":\"" + Id + "\",\"operation_id\":\"" + Id + "\",\"store_version\":\"1.0\"}");
    await analytics.FlushAsync();
    Check(requests.Count == 0, "before consent, queued events are not sent");
    analytics.Configure(Analytics.ConsentedClient(null, Id));
    Check(!Directory.EnumerateFiles(queue, "*.json").Any(), "without a decision, events queued by older test builds are deleted");
    var environment = new Dictionary<string, string?>();
    analytics.AddEnvironment(environment);
    Check(environment.Count == 0 && !analytics.QueueMilestone("loader_first_launch"),
          "before consent, the engine gets no analytics settings and no milestone is queued");
    await analytics.FlushAsync();
    Check(requests.Count == 0, "before consent, no request is made");

    analytics.Configure(Analytics.ConsentedClient("allowed", Id));
    Check(analytics.QueueMilestone("loader_first_launch"), "after consent, the first-launch milestone is queued");
    await analytics.FlushAsync();
    Check(requests.Count == 1 && requests.Last!.Contains("\"platform\":\"windows\"") && requests.Last.Contains(Id),
          "after consent, the milestone is sent once to the analytics endpoint");
    Check(!Directory.EnumerateFiles(queue, "*.json").Any(), "a sent event leaves the queue");

    analytics.QueueMilestone("loader_installed");
    File.WriteAllText(Path.Combine(queue, "late-engine.json"),
        "{\"event\":\"ipa_download\",\"client_id\":\"" + Id + "\",\"operation_id\":\"" + Id + "\",\"store_version\":\"1.0\"}");
    analytics.Configure(Analytics.ConsentedClient("declined", null));
    Check(!Directory.EnumerateFiles(queue, "*.json").Any(), "withdrawing consent deletes queued events");
    File.WriteAllText(Path.Combine(queue, "after-withdrawal.json"),
        "{\"event\":\"ipa_download\",\"client_id\":\"" + Id + "\",\"operation_id\":\"" + Id + "\",\"store_version\":\"1.0\"}");
    await analytics.FlushAsync();
    var after = new Dictionary<string, string?>();
    analytics.AddEnvironment(after);
    Check(requests.Count == 1 && after.Count == 0, "after withdrawal, nothing is sent, including events written later");
}

// Authentication timeline: only allowlisted, typed facts reach Copy Diagnostics.
static System.Text.Json.JsonElement Event(string json) => System.Text.Json.JsonDocument.Parse(json).RootElement.Clone();
Check(AuthTimeline.Line(Event("{\"type\":\"auth_timeline\",\"phase\":\"adi_provision_succeeded\",\"t\":1520,\"trace\":\"lookup 200 (text/xml, 30 B, new, http/1.1, tx 1, 12 ms)\"}"))
      == "+1520 ms adi_provision_succeeded trace=lookup 200 (text/xml, 30 B, new, http/1.1, tx 1, 12 ms)",
      "a provisioning step is shown with its time and sanitised trace");
Check(AuthTimeline.Line(Event("{\"type\":\"auth_timeline\",\"phase\":\"apple_rejected\",\"t\":4100,\"code\":-29004}"))
      == "+4100 ms apple_rejected code=-29004", "Apple's rejection code is shown in order");
Check(AuthTimeline.Line(Event("{\"type\":\"auth_timeline\",\"phase\":\"adi_state\",\"t\":3,\"state\":\"missing\"}"))
      == "+3 ms adi_state state=missing", "whether a saved ADI profile was found is shown");
foreach (var unsafeEvent in new[] {
    "{\"type\":\"auth_timeline\",\"phase\":\"apple_rejected\",\"t\":1,\"password\":\"x\"}",
    "{\"type\":\"auth_timeline\",\"phase\":\"adi_state\",\"t\":1,\"state\":\"SECRET\"}",
    "{\"type\":\"auth_timeline\",\"phase\":\"apple_rejected\",\"t\":1,\"code\":\"-29004\"}",
    "{\"type\":\"auth_timeline\",\"phase\":\"Bad Phase\",\"t\":1}",
    "{\"type\":\"auth_timeline\",\"phase\":\"apple_rejected\",\"t\":-1}",
    "{\"type\":\"auth_timeline\",\"phase\":\"apple_rejected\",\"t\":\"1\"}",
    "{\"type\":\"auth_timeline\",\"phase\":\"apple_rejected\",\"t\":1,\"trace\":\"srp-init 200\\r\\nX-Apple-I-MD: OTP\"}",
    "{\"type\":\"session_diagnostic\",\"phase\":\"session_saved\",\"t\":1}" })
    Check(AuthTimeline.Line(Event(unsafeEvent)) is null, "rejected timeline event: " + unsafeEvent);
Check(AuthTimeline.Line(Event("{\"type\":\"auth_timeline\",\"phase\":\"apple_status\",\"t\":9,\"code\":-20970,\"srp_fields\":0,\"operation\":\"srp-init\",\"status_fields\":\"ec:integer em:string\",\"response_fields\":\"Status:dict\",\"message\":\"Your account information was entered incorrectly.\"}"))
      == "+9 ms apple_status code=-20970 srp_fields=0 operation=srp-init status_fields=ec:integer em:string response_fields=Status:dict message=“Your account information was entered incorrectly.”",
      "Apple's own message and the response shape are shown");
// The developer-access retry and the bounded history (same rules as DesktopAuthHistory.swift).
Check(AuthTimeline.Line(Event("{\"type\":\"auth_timeline\",\"phase\":\"keychain_access\",\"t\":7,\"operation\":\"delete-session\",\"keychain\":\"removed\"}"))
      == "+7 ms keychain_access operation=delete-session keychain=removed", "keychain outcome matches macOS");
Check(AuthTimeline.Line(Event("{\"type\":\"auth_timeline\",\"phase\":\"keychain_access\",\"t\":7,\"keychain\":\"TOKEN\"}")) is null,
      "unknown keychain outcome dropped");
Check(AuthTimeline.Line(Event("{\"type\":\"auth_timeline\",\"phase\":\"developer_retry_scheduled\",\"t\":812,\"operation\":\"list-teams\",\"status\":503,\"retry_after\":\"absent\",\"delay\":10}"))
      == "+812 ms developer_retry_scheduled status=503 operation=list-teams delay=10 retry_after=absent",
      "a developer-access retry decision is shown");
Check(AuthTimeline.Line(Event("{\"type\":\"auth_timeline\",\"phase\":\"developer_retry_outcome\",\"t\":9000,\"operation\":\"apptokens\",\"outcome\":\"succeeded\"}"))
      == "+9000 ms developer_retry_outcome operation=apptokens outcome=succeeded", "a retry outcome is shown");
Check(AuthTimeline.Line(Event("{\"type\":\"auth_timeline\",\"phase\":\"apple_rejected\",\"t\":5,\"stage\":\"Apple developer session\",\"trace\":\"apptokens 200 (text/xml, 9 B) > developer-services 503 (text/html, 0 B)\"}"))
      == "+5 ms apple_rejected trace=apptokens 200 (text/xml, 9 B) > developer-services 503 (text/html, 0 B) stage=“Apple developer session”",
      "the failing stage and request are shown");
foreach (var unsafeRetry in new[] {
    "{\"type\":\"auth_timeline\",\"phase\":\"apple_rejected\",\"t\":5,\"stage\":\"Anything else\"}",
    "{\"type\":\"auth_timeline\",\"phase\":\"apple_rejected\",\"t\":5,\"token\":\"TOKEN\"}",
    "{\"type\":\"auth_timeline\",\"phase\":\"developer_retry_scheduled\",\"t\":5,\"delay\":121}",
    "{\"type\":\"auth_timeline\",\"phase\":\"developer_retry_outcome\",\"t\":5,\"outcome\":\"retried\"}",
    "{\"type\":\"auth_timeline\",\"phase\":\"apple_signed_in\",\"t\":40,\"at\":\"2026-12-25T00:14:33Z\",\"run\":\"a086b692\"}" })
    Check(AuthTimeline.Line(Event(unsafeRetry)) is null, "rejected timeline event: " + unsafeRetry);
Check(AuthTimeline.Line(Event("{\"type\":\"auth_timeline\",\"phase\":\"apple_signed_in\",\"t\":40,\"at\":\"2026-12-25T00:14:33Z\",\"run\":\"a086b692\"}"), history: true)
      == "2026-12-25T00:14:33Z [a086b692] +40 ms apple_signed_in", "a history line shows its time and run");
{
    var directory = Path.Combine(Path.GetTempPath(), Guid.NewGuid().ToString("N"));
    Directory.CreateDirectory(directory);
    try
    {
        var file = Path.Combine(directory, "auth-history.jsonl");
        var lines = new List<string> { "not json", "{\"type\":\"auth_timeline\",\"phase\":\"apple_rejected\",\"t\":1,\"at\":\"2026-12-25T00:00:00Z\",\"run\":\"00000000\",\"token\":\"x\"}" };
        for (int index = 0; index < AuthTimeline.HistoryLines + 5; index++)
            lines.Add("{\"type\":\"auth_timeline\",\"phase\":\"apple_signed_in\",\"t\":" + index + ",\"at\":\"2026-12-25T00:00:00Z\",\"run\":\"0000abcd\"}");
        File.WriteAllLines(file, lines);
        var shown = AuthTimeline.HistoryText(file).Split('\n');
        Check(shown.Length == AuthTimeline.HistoryLines && shown[0] == "2026-12-25T00:00:00Z [0000abcd] +5 ms apple_signed_in"
              && !shown.Any(line => line.Contains("token")), "the history shows the newest validated lines, oldest first");
        Check(AuthTimeline.HistoryText(Path.Combine(directory, "missing.jsonl")) == "" && AuthTimeline.HistoryText(null) == "",
              "a missing history is empty");
    }
    finally { Directory.Delete(directory, true); }
}
foreach (var unsafeStatus in new[] {
    "{\"type\":\"auth_timeline\",\"phase\":\"apple_status\",\"t\":1,\"message\":\"mail me at a@b.example\"}",
    "{\"type\":\"auth_timeline\",\"phase\":\"apple_status\",\"t\":1,\"message\":\"call 5550109999\"}",
    "{\"type\":\"auth_timeline\",\"phase\":\"apple_status\",\"t\":1,\"message\":\"see https://x.example\"}",
    "{\"type\":\"auth_timeline\",\"phase\":\"apple_status\",\"t\":1,\"status_fields\":\"ec=-1\"}",
    "{\"type\":\"auth_timeline\",\"phase\":\"apple_status\",\"t\":1,\"operation\":\"SRP init\"}" })
    Check(AuthTimeline.Line(Event(unsafeStatus)) is null, "rejected Apple status: " + unsafeStatus);
var appLine = new AuthTimeline();
appLine.App("apple_id_typed", ("outer_whitespace", true), ("uppercase", false));
Check(appLine.Text == "app apple_id_typed outer_whitespace=true uppercase=false\n", "app-side diagnostics are booleans only");
var timelineLog = new AuthTimeline();
for (int i = 0; i < 400; i++)
    timelineLog.Observe(Event("{\"type\":\"auth_timeline\",\"phase\":\"anisette_requested\",\"t\":" + i + "}"));
Check(timelineLog.Text.Length <= 5000 && timelineLog.Text.StartsWith("+0 ms anisette_requested\n"), "the timeline is bounded and keeps the earliest events");
timelineLog.Clear();
Check(timelineLog.IsEmpty, "each operation starts a new timeline");

// Account menu: identical actions and order on Windows and macOS.
var menuNow = DateTimeOffset.FromUnixTimeSeconds(1_800_000_000);
Check(AccountMenu.Authenticated(1_800_000_000 + 3600, menuNow), "a session valid for an hour is authenticated");
Check(!AccountMenu.Authenticated(1_800_000_000 + 30, menuNow), "a session expiring within a minute is not authenticated");
Check(!AccountMenu.Authenticated(null, menuNow), "a remembered account without a session is not authenticated");
Check(AccountMenu.Actions(true).Select(AccountMenu.Title).SequenceEqual(new[] { "Check App IDs", "Manage Certificates", "Sign Out", "Sign Out & Forget" }),
      "authenticated menu: Check App IDs, Manage Certificates, Sign Out, Sign Out & Forget");
Check(AccountMenu.Actions(false).Select(AccountMenu.Title).SequenceEqual(new[] { "Sign In", "Sign Out & Forget" }),
      "signed-out menu: Sign In, Sign Out & Forget");
Check(!AccountMenu.Actions(true).Contains(AccountAction.SignIn), "Sign In is not offered for a valid session");
Check(AccountMenu.Actions(true).Count(AccountMenu.Destructive) == 1 && AccountMenu.Destructive(AccountAction.SignOutAndForget),
      "only Sign Out & Forget is destructive");
var remembered = new List<string> { "a@example.com", "B@example.com", "c@example.com" };
Check(AccountMenu.Remembered(remembered, "b@example.com", forget: false).SequenceEqual(remembered), "Sign Out keeps the account in the list");
Check(AccountMenu.Remembered(remembered, "b@example.com", forget: true).SequenceEqual(new[] { "a@example.com", "c@example.com" }),
      "Sign Out & Forget removes only that account, case-insensitively");
Check(AccountMenu.Active("B@example.com", remembered) == "B@example.com", "after Sign Out the selected account stays selected");
Check(AccountMenu.Active("b@example.com", new[] { "a@example.com", "c@example.com" }) == "a@example.com", "forgetting the selected account selects the first remaining one");
Check(AccountMenu.Active("a@example.com", new[] { "a@example.com", "c@example.com" }) == "a@example.com", "forgetting another account keeps the selection");
Check(AccountMenu.Active("a@example.com", Array.Empty<string>()) is null, "forgetting the last account leaves none selected");

// Apple ID work never drives the installation pill or waits for device discovery.
Check(OperationUi.ShowsInstallationProgress(OperationScope.Installation), "installations show installation progress and Cancel installation");
Check(!OperationUi.ShowsInstallationProgress(OperationScope.Account), "sign-in, Sign Out, App IDs and certificates do not show installation progress");
Check(!OperationUi.ShowsInstallationProgress(OperationScope.Device), "device tools do not show installation progress");
Check(!OperationUi.WaitsForDeviceDiscovery(OperationScope.Account), "the Apple ID dialog does not wait for device discovery");
Check(OperationUi.WaitsForDeviceDiscovery(OperationScope.Installation), "installations still wait for device discovery");
// Confirmation titles and actions (macOS DesktopConfirmation): each operation names its own
// step; installation wording only while an installation runs.
{
    var scopes = new[] { OperationScope.Installation, OperationScope.Account, OperationScope.Device };
    var steps = new (string Word, string Title)[] { ("KEYCHAIN", "Keychain access required"), ("ANISETTE", "Sign in with your Apple ID"),
        ("CREATE", "Signing Identity"), ("RETRY-CERTIFICATE", "Signing Identity"), ("REVOKE-CERTIFICATE", "Revoke Certificate"),
        ("ACCOUNT", "Signing Setup"), ("SETUP", "Signing Setup"), ("HANDOFF", "Signing Setup"), ("IMPORT-APP-IDS", "App IDs") };
    Check(steps.All(s => scopes.All(scope => Confirmations.Title(s.Word, scope) == s.Title)),
          "account, certificate, Keychain and Signing Setup confirmations name their own step in every operation");
    var installation = new[] { "INSTALL", "UPGRADE app.zagstore.store", "REPLACE app.zagstore.store", "IMPORT-PROVISION", "IMPORT-REUSE",
        "IMPORT-INSTALL", "IMPORT-UPDATE", "IMPORT-REINSTALL", "LOCAL-BUILD", "REMOVE EXTENSIONS", "AUTO-RECOVER", "AUTO-UPGRADE",
        "PROVISION", "RUNTIME-GROUP", "ADDRESSING", "MEMORY", "INSTALL tv.app ON 0123456789abcdef",
        "REINSTALL tv.app ON 0123456789abcdef", "UPDATE tv.app ON 0123456789abcdef" };
    Check(installation.All(w => Confirmations.Title(w, OperationScope.Installation) == "Confirm installation"),
          "installation confirmations are titled Confirm installation while installing");
    Check(installation.Concat(steps.Select(s => s.Word)).Append("SOMETHING-NEW")
              .All(w => Confirmations.Title(w, OperationScope.Account) != "Confirm installation"
                     && Confirmations.Title(w, OperationScope.Device) != "Confirm installation"),
          "no confirmation outside an installation is titled Confirm installation");
    Check(scopes.All(scope => Confirmations.Title("SOMETHING-NEW", scope) == Confirmations.Neutral),
          "an unknown confirmation gets the neutral title");
    var actions = new[] { "Install", "Upgrade", "Replace", "Continue", "Resume Setup", "Create Certificate", "Update",
                          "Reinstall", "Request", "Remove extensions", "Revoke Certificate" };
    Check(actions.All(a => Confirmations.Action(a) == a) && Confirmations.Action(null) == "Continue"
              && Confirmations.Action("Delete Everything") == "Continue",
          "the confirming button is the engine's validated action, never an unvetted label");
}

// Every theme colour the code looks up must exist: a missing key throws in
// WPF (the 1.2.3 (8) candidate crashed at launch on Paint("Danger")).
var appSource = Path.GetFullPath(Path.Combine(Directory.GetCurrentDirectory(), "..", "app"));
Check(File.Exists(Path.Combine(appSource, "MainWindow.cs")), "application source found for the resource check");
var code = string.Join("\n", Directory.GetFiles(appSource, "*.cs").Select(File.ReadAllText));
var xaml = File.ReadAllText(Path.Combine(appSource, "App.xaml"));
var defined = new HashSet<string>(
    System.Text.RegularExpressions.Regex.Matches(code, @"BrushFor\(""(\w+)""").Select(m => m.Groups[1].Value)
    .Concat(System.Text.RegularExpressions.Regex.Matches(xaml, @"x:Key=""(\w+)""").Select(m => m.Groups[1].Value)));
var used = new SortedSet<string>();
foreach (System.Text.RegularExpressions.Match call in System.Text.RegularExpressions.Regex.Matches(code, @"\bPaint\(([^()]*)\)"))
    foreach (System.Text.RegularExpressions.Match key in System.Text.RegularExpressions.Regex.Matches(call.Groups[1].Value, @"""(\w+)"""))
        used.Add(key.Groups[1].Value);
foreach (var pattern in new[] { @"\bSymbol\(""[^""]+"",\s*[\d.]+,\s*""(\w+)""", @"\bLabel\([^;\n]*?,\s*[\d.]+,\s*""(\w+)""",
                                @"SetResourceReference\([^,]+,\s*""(\w+)""\)", @"Resources\[""(\w+)""\]" })
    foreach (System.Text.RegularExpressions.Match key in System.Text.RegularExpressions.Regex.Matches(code, pattern))
        used.Add(key.Groups[1].Value);
foreach (System.Text.RegularExpressions.Match key in System.Text.RegularExpressions.Regex.Matches(xaml, @"\{(?:Dynamic|Static)Resource (\w+)\}"))
    used.Add(key.Groups[1].Value);
var missing = used.Where(key => !defined.Contains(key)).ToArray();
Check(used.Count > 20 && missing.Length == 0, "every theme key used is defined" + (missing.Length > 0 ? ": missing " + string.Join(", ", missing) : $" ({used.Count} keys)"));

// New authentication device: offered once, only after the engine's signal, never automatically repeated.
var offeredRecovery = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
Check(AdiRecovery.ShouldOffer(true, "a@example.com", offeredRecovery), "recovery is offered after a signalled -29004 failure");
Check(!AdiRecovery.ShouldOffer(false, "a@example.com", offeredRecovery), "no offer when the operation did not fail");
Check(!AdiRecovery.ShouldOffer(true, null, offeredRecovery), "no offer without the engine's signal");
offeredRecovery.Add("a@example.com");
Check(!AdiRecovery.ShouldOffer(true, "A@example.com", offeredRecovery), "offered at most once per Apple ID per session");
Check(AdiRecovery.ShouldOffer(true, "b@example.com", offeredRecovery), "another Apple ID is unaffected");
Check(AdiRecovery.Outcome(true, "") == (AdiRecovery.Ready, true), "after recovery the sign-in with the consent dialog starts");
Check(AdiRecovery.Outcome(false, "no_profile") == (AdiRecovery.Ready, true), "without a saved device the next sign-in provisions one");
Check(AdiRecovery.Outcome(false, "recent") == (AdiRecovery.Recent, false), "a second recovery within a day is refused without signing in");
Check(AdiRecovery.Outcome(false, "limit") == (AdiRecovery.Limit, false), "the archive limit is reported without signing in");

// Recovery stays reachable: modal once, then the notice and the account menu.
{
    var presented = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
    var eligible = new HashSet<string>(StringComparer.OrdinalIgnoreCase) { "saved@example.com" };
    Check(AdiRecovery.Decide(true, "saved@example.com", presented) == AdiRecovery.Presentation.Automatic,
          "an existing device rejected with -29004 opens the recovery modal");
    presented.Add("saved@example.com"); // the modal was shown and dismissed
    Check(AdiRecovery.Decide(true, "saved@example.com", presented) == AdiRecovery.Presentation.Suppressed,
          "after a dismissed modal, a repeated failure is recorded as suppressed, not hidden");
    Check(AdiRecovery.NoticeAccount(true, "saved@example.com", eligible) == "saved@example.com",
          "a dismissed modal leaves recovery on the error notice");
    Check(AdiRecovery.NoticeAccount(true, "Saved@Example.com", eligible) == "Saved@Example.com",
          "the notice offers recovery for an Apple ID that is not in the list (no list lookup)");
    Check(AdiRecovery.NoticeAccount(true, null, eligible) is null && AdiRecovery.NoticeAccount(false, "saved@example.com", eligible) is null,
          "no recovery action without an engine signal or after success");
    Check(AdiRecovery.NoticeAccount(true, "fresh@example.com", eligible) is null,
          "a newly provisioned device that Apple rejected is not offered another one");
    Check(AdiRecovery.Decide(false, "saved@example.com", new HashSet<string>()) == AdiRecovery.Presentation.None, "no modal without a failure");
    Check(AccountMenu.Actions(false, recoveryAvailable: true).SequenceEqual(
              [AccountAction.SignIn, AccountAction.SetUpNewDevice, AccountAction.SignOutAndForget]),
          "an eligible signed-out Apple ID offers recovery from its menu");
    Check(AccountMenu.Actions(false).SequenceEqual([AccountAction.SignIn, AccountAction.SignOutAndForget]) &&
          AccountMenu.Actions(true, recoveryAvailable: true).SequenceEqual(
              [AccountAction.CheckAppIds, AccountAction.ManageCertificates, AccountAction.SignOut, AccountAction.SignOutAndForget]),
          "other and authenticated Apple IDs keep exactly the macOS menus");
    Check(AccountMenu.Title(AccountAction.SetUpNewDevice) == "Set Up New Authentication Device…" &&
          !AccountMenu.Destructive(AccountAction.SetUpNewDevice), "the recovery menu item opens the confirmation, it is not destructive");
    Check(AdiRecovery.Resolved(true, "") && AdiRecovery.Resolved(false, "no_profile") &&
          !AdiRecovery.Resolved(false, "recent") && !AdiRecovery.Resolved(false, "limit"),
          "safety limits keep the Apple ID eligible; nothing is replaced");
    Check(AdiRecovery.OutcomeName(false, "limit") == "limit" && AdiRecovery.OutcomeName(false, "unexpected text") == "unknown",
          "outcomes are fixed words, never engine text");
}
// Authentication errors are translated around the code and request steps (as on macOS).
{
    const string declined = "Apple declined this sign-in at its first step, before checking the password. Apple did not give Zag Loader a reason. Avoid repeated sign-in attempts.";
    var pt = new Dictionary<string, string>
    {
        [declined] = "A Apple recusou este início de sessão no primeiro passo.",
        ["{0} (Apple code {1})"] = "{0} (código Apple {1})",
        ["Installer exited ({0})"] = "O instalador terminou ({0})",
    };
    string T(string key) => pt.GetValueOrDefault(key, key);
    Check(EngineMessage.Translate(declined + " (Apple code -29004)\nlookup 200 → srp-init 200", T) ==
          "A Apple recusou este início de sessão no primeiro passo. (código Apple -29004)\nlookup 200 → srp-init 200",
          "the -29004 guidance is translated; the code and request steps are kept exactly");
    Check(EngineMessage.Translate(declined, T) == pt[declined], "an exact catalogue message is translated");
    Check(EngineMessage.Translate("Installer exited (3)", T) == "O instalador terminou (3)", "parameterised engine messages are translated");
    Check(EngineMessage.Translate("Unknown engine text (Apple code 5)", T) == "Unknown engine text (código Apple 5)",
          "untranslated guidance stays in English and keeps its code");
    Check(EngineMessage.Translate("Failed. Diagnostics: srp-init 200", T) == "Failed. Diagnostics: srp-init 200", "diagnostic suffixes are never altered");
}
// Copy Diagnostics: exact candidate revision and the whole recovery lifecycle.
{
    Check(BuildRevision.From("1.2.3+83552807bd7e6d3f662fec7ece590b52441ebdf8") == "83552807bd7e", "the exact candidate revision is reported");
    Check(BuildRevision.From("1.2.3") == "unknown" && BuildRevision.From(null) == "unknown" && BuildRevision.From("1.2.3+user@example.com") == "unknown",
          "a build without a source revision reports unknown");
    var log = new RecoveryLog();
    log.Add("recovery_available");
    log.Add("recovery_presented", ("source", "automatic"));
    log.Add("recovery_dismissed", ("source", "automatic"));
    log.Add("recovery_suppressed", ("reason", "already_presented"));
    log.Add("recovery_presented", ("source", "notice"));
    log.Add("recovery_accepted", ("source", "notice"));
    log.Add("recovery_outcome", ("result", "recovered"));
    var phases = log.Text.Split('\n', StringSplitOptions.RemoveEmptyEntries).Select(l => l.Split(' ')[2]).ToArray();
    Check(phases.SequenceEqual(["recovery_available", "recovery_presented", "recovery_dismissed", "recovery_suppressed",
                                "recovery_presented", "recovery_accepted", "recovery_outcome"]),
          "diagnostics keep the complete recovery lifecycle in order");
    Check(log.Text.Contains("source=notice") && log.Text.Contains("result=recovered"), "presentation source and outcome are shown");
    bool refused = false;
    try { log.Add("recovery_outcome", ("account", "user@example.com")); } catch (ArgumentException) { refused = true; }
    Check(refused && !log.Text.Contains('@'), "an Apple ID can never enter the recovery diagnostics");
    var bounded = new RecoveryLog();
    for (int i = 0; i < 500; i++) bounded.Add("recovery_presented", ("source", "menu"));
    Check(bounded.Text.Length <= 2000, "the recovery diagnostics are bounded");
    using var eligibility = System.Text.Json.JsonDocument.Parse(
        "{\"type\":\"auth_timeline\",\"phase\":\"recovery_eligibility\",\"t\":5,\"eligible\":false,\"reason\":\"new_device\"}");
    Check(AuthTimeline.Line(eligibility.RootElement) == "+5 ms recovery_eligibility eligible=false reason=new_device",
          "the eligibility decision and its reason are shown");
    using var provenance = System.Text.Json.JsonDocument.Parse(
        "{\"type\":\"auth_timeline\",\"phase\":\"adi_state\",\"t\":9,\"state\":\"found\",\"provenance\":\"known\",\"age_days\":3,\"provisioned_by\":\"83552807bd7e\",\"schema\":\"windows-transport-2\"}");
    Check(AuthTimeline.Line(provenance.RootElement) ==
          "+9 ms adi_state state=found provenance=known age_days=3 provisioned_by=83552807bd7e schema=windows-transport-2",
          "the saved device's age, provisioning revision and schema are shown");
    using var legacy = System.Text.Json.JsonDocument.Parse(
        "{\"type\":\"auth_timeline\",\"phase\":\"adi_state\",\"t\":9,\"state\":\"found\",\"provenance\":\"unknown\",\"provisioned_by\":\"unknown\",\"schema\":\"unknown\"}");
    Check(AuthTimeline.Line(legacy.RootElement)!.EndsWith("provenance=unknown provisioned_by=unknown schema=unknown"),
          "a legacy device reports unknown, without an invented age");
    // R6 field report: Apple's anisette resynchronisation demand (hsc 434).
    using var resync = System.Text.Json.JsonDocument.Parse(
        "{\"type\":\"auth_timeline\",\"phase\":\"apple_protocol\",\"t\":7,\"condition\":\"resync_required\",\"hsc\":434,\"operation\":\"srp-init\"}");
    Check(AuthTimeline.Line(resync.RootElement) == "+7 ms apple_protocol operation=srp-init condition=resync_required hsc=434",
          "the resynchronisation condition is shown in Copy Diagnostics");
    using var resyncEligible = System.Text.Json.JsonDocument.Parse(
        "{\"type\":\"auth_timeline\",\"phase\":\"recovery_eligibility\",\"t\":8,\"eligible\":true,\"reason\":\"saved_device\",\"trigger\":\"resync_required\"}");
    Check(AuthTimeline.Line(resyncEligible.RootElement) == "+8 ms recovery_eligibility eligible=true reason=saved_device trigger=resync_required",
          "the recovery trigger is shown with the eligibility decision");
    foreach (var bad in new[] {
        "{\"type\":\"auth_timeline\",\"phase\":\"apple_protocol\",\"t\":9,\"condition\":\"other\"}",
        "{\"type\":\"auth_timeline\",\"phase\":\"apple_protocol\",\"t\":9,\"hsc\":435}",
        "{\"type\":\"auth_timeline\",\"phase\":\"recovery_eligibility\",\"t\":9,\"trigger\":\"anything\"}",
        "{\"type\":\"auth_timeline\",\"phase\":\"adi_state\",\"t\":9,\"provisioned_by\":\"user@example.com\"}",
        "{\"type\":\"auth_timeline\",\"phase\":\"adi_state\",\"t\":9,\"schema\":\"guess\"}",
        "{\"type\":\"auth_timeline\",\"phase\":\"recovery_eligibility\",\"t\":9,\"reason\":\"other\"}" })
    {
        using var rejected = System.Text.Json.JsonDocument.Parse(bad);
        Check(AuthTimeline.Line(rejected.RootElement) is null, "rejected diagnostic value: " + bad);
    }
}

// R4: rememberedIds Apple IDs are shown at once and never depend on other startup work.
var rememberedIds = new List<string> { "a@example.com", "B@example.com", "c@example.com" };
Check(AccountStartup.Remembered(rememberedIds).Select(r => r.Email).SequenceEqual(rememberedIds), "all rememberedIds accounts shown in order at launch");
using (var sessionReply = System.Text.Json.JsonDocument.Parse("""[{"account":"b@example.com","name":"Team B","expires":4102444800},{"account":"x@example.com","name":"X","expires":1},"junk",{"account":7},{"account":"c@example.com","expires":"soon"}]"""))
{
    var merged = AccountStartup.WithSessions(rememberedIds, sessionReply.RootElement);
    Check(merged.Select(r => r.Email).SequenceEqual(rememberedIds), "session status never removes, adds or reorders accounts");
    Check(merged[1] == new AccountStartup.Row("B@example.com", "Team B", 4102444800), "session details matched case-insensitively, stored spelling kept");
    Check(merged[0].Expires is null && merged[2].Expires is null, "accounts without a valid session stay rememberedIds (signed out)");
}
foreach (var malformed in new[] { "{}", "\"error\"", "null", "[]", "[[1]]" })
    using (var sessionReply = System.Text.Json.JsonDocument.Parse(malformed))
        Check(AccountStartup.WithSessions(rememberedIds, sessionReply.RootElement).Count == 3, "malformed session status keeps every account: " + malformed);
Check(AccountStartup.WithSessions(rememberedIds, default).Count == 3, "missing session status keeps every account");
var known = new[] { new AccountStartup.Row("b@example.com", "Team B", 99) };
var kept = AccountStartup.Keeping(rememberedIds, known);
Check(kept.Count == 3 && kept[1] == new AccountStartup.Row("B@example.com", "Team B", 99) && kept[0].Expires is null,
      "a refresh keeps known details while it runs, without hiding anyone");
var refreshes = new AccountStartup.Generation();
int firstRefresh = refreshes.Next(), secondRefresh = refreshes.Next();
Check(!refreshes.IsCurrent(firstRefresh) && refreshes.IsCurrent(secondRefresh), "a stale session reply cannot override a newer refresh");
var reported = new List<string>();
bool sessionsRan = false;
var hung = new TaskCompletionSource();
var startupRun = AccountStartup.RunIndependently(new Func<Task>[]
{
    () => hung.Task,                                             // slow device discovery
    () => throw new InvalidOperationException("update"),        // fails before awaiting
    () => Task.FromException(new IOException("apple tv")),      // unavailable helper
    () => { sessionsRan = true; return Task.CompletedTask; },   // sessions
}, error => reported.Add(error.Message));
Check(sessionsRan, "sessions are restored while device discovery is still pending");
Check(reported.SequenceEqual(new[] { "update", "apple tv" }), "failed startup steps are reported, not propagated");
Check(!startupRun.IsCompleted, "a slow step does not hold the others");
hung.SetResult();
Check(startupRun.Wait(1000), "startup completes when the slow step does");

// R4: desktop.json is never silently replaced.
var prefsRoot = Path.Combine(Path.GetTempPath(), "zag-prefs-" + Guid.NewGuid().ToString("N"));
Directory.CreateDirectory(prefsRoot);
var prefsPath = Path.Combine(prefsRoot, "desktop.json");
bool Usable(TestPreferences value) => value.Accounts is not null;
Check(PreferencesFile.Read<TestPreferences>(prefsPath, Usable).State == PreferencesFile.State.Missing, "first launch has no settings");
PreferencesFile.WriteAtomic(prefsPath, """{"Accounts":["a@example.com"],"Active":"a@example.com"}""");
var loaded = PreferencesFile.Read<TestPreferences>(prefsPath, Usable);
Check(loaded.State == PreferencesFile.State.Loaded && loaded.Value!.Accounts!.SequenceEqual(new[] { "a@example.com" }), "saved accounts load");
Check(Directory.GetFiles(prefsRoot, "*.tmp").Length == 0, "an atomic save leaves no temporary file");
PreferencesFile.WriteAtomic(prefsPath, """{"Accounts":["a@example.com","b@example.com"]}""");
Check(PreferencesFile.Read<TestPreferences>(prefsPath, Usable).Value!.Accounts!.Count == 2, "an atomic save replaces the previous settings");
foreach (var bad in new[] { "{\"Accounts\":[\"trunc", "null", "{\"Accounts\":null}", "[1,2]", new string(' ', PreferencesFile.Limit + 1) })
{
    File.WriteAllText(prefsPath, bad);
    Check(PreferencesFile.Read<TestPreferences>(prefsPath, Usable).State == PreferencesFile.State.Unreadable, "unreadable settings detected: " + bad[..Math.Min(bad.Length, 20)]);
}
File.WriteAllText(prefsPath, "{\"Accounts\":[\"trunc");
var keptPath = PreferencesFile.SetAside(prefsPath, new DateTimeOffset(2026, 12, 24, 9, 0, 0, TimeSpan.Zero));
Check(keptPath is not null && File.ReadAllText(keptPath) == "{\"Accounts\":[\"trunc" && !File.Exists(prefsPath), "unreadable settings are kept under a new name");
File.WriteAllText(prefsPath, "second");
var keptAgain = PreferencesFile.SetAside(prefsPath, new DateTimeOffset(2026, 12, 24, 9, 0, 0, TimeSpan.Zero));
Check(keptAgain != keptPath && File.ReadAllText(keptPath!) == "{\"Accounts\":[\"trunc" && File.ReadAllText(keptAgain!) == "second",
      "an earlier kept file is never replaced");
Check(PreferencesFile.SetAside(prefsPath, DateTimeOffset.Now) is null, "nothing to keep when the file is gone");
using (File.Open(Path.Combine(prefsRoot, "locked.json"), FileMode.Create, FileAccess.ReadWrite, FileShare.None))
{
    if (OperatingSystem.IsWindows())
        Check(PreferencesFile.Read<TestPreferences>(Path.Combine(prefsRoot, "locked.json"), Usable).State == PreferencesFile.State.Unavailable,
              "settings that cannot be opened are reported as unavailable (saving blocked)");
}
Directory.Delete(prefsRoot, true);
Directory.Delete(root, true);
// Post-verification continuation: phases, status, wait and outcome only.
Check(AuthTimeline.Line(Event("{\"type\":\"auth_timeline\",\"phase\":\"reauth_continuation_scheduled\",\"t\":9100,\"status\":503,\"retry_after\":\"absent\",\"delay\":10}"))
      == "+9100 ms reauth_continuation_scheduled status=503 delay=10 retry_after=absent", "continuation wait is recorded");
Check(AuthTimeline.Line(Event("{\"type\":\"auth_timeline\",\"phase\":\"reauth_continuation_outcome\",\"t\":19400,\"outcome\":\"signed_in\"}"))
      == "+19400 ms reauth_continuation_outcome outcome=signed_in", "continuation outcome is recorded");
Check(AuthTimeline.Line(Event("{\"type\":\"auth_timeline\",\"phase\":\"reauth_continuation_scheduled\",\"t\":1,\"delay\":600}")) is null,
      "a wait beyond 120 seconds is refused");
Check(AuthTimeline.Line(Event("{\"type\":\"auth_timeline\",\"phase\":\"reauth_continuation_outcome\",\"t\":1,\"outcome\":\"user@example.invalid\"}")) is null,
      "an unknown outcome is refused");
// Apple ID verification and Apple TV PIN entry: macOS RefractionCodeEdit semantics.
{
    var e0 = CodeEntryModel.Empty();
    var typed = CodeEntryModel.Insert("4", e0, 0)!.Value;
    Check(typed.Digits[0] == "4" && typed.Focus == 1, "a typed digit fills the focused cell and advances focus");
    var over = CodeEntryModel.Insert("7", typed.Digits, 0)!.Value;
    Check(over.Digits[0] == "7" && over.Digits.Count(d => d.Length == 1) == 1, "typing into a filled cell replaces it, never concatenates");
    foreach (var paste in new[] { "123456", "123 456", "12-34-56", " 123456\n" })
    {
        var full = CodeEntryModel.Insert(paste, typed.Digits, 3)!.Value;
        Check(string.Concat(full.Digits) == "123456" && full.Focus == 5 && CodeEntryModel.Valid(full.Digits),
              $"a complete pasted code fills from the first cell wherever the focus is ({paste.Trim().Length} chars)");
    }
    Check(CodeEntryModel.Insert("12a456", e0, 0) is null && CodeEntryModel.Insert("1234567", e0, 0) is null &&
          CodeEntryModel.Insert("١٢٣٤٥٦", e0, 0) is null && CodeEntryModel.Insert(" ", e0, 0) is null,
          "letters, seven digits, non-ASCII digits and blanks are refused without changing the cells");
    Check(CodeEntryModel.Insert("123", e0, 4) is null, "a partial paste that would overflow the last cell is refused");
    var five = CodeEntryModel.Insert("12345", e0, 0)!.Value;
    Check(!CodeEntryModel.Valid(five.Digits) && five.Focus == 5, "five digits are not complete and focus the sixth cell");
    var back = CodeEntryModel.Erase(five.Digits, 5, true)!.Value;
    Check(back.Digits[4] == "" && back.Focus == 4 && back.Digits[3] == "4",
          "Backspace on an empty cell clears the previous digit and moves focus back");
    var here = CodeEntryModel.Erase(five.Digits, 2, true)!.Value;
    Check(here.Digits[2] == "" && here.Focus == 2 && here.Digits[3] == "4", "Backspace on a filled cell clears only that cell");
    var del = CodeEntryModel.Erase(five.Digits, 0, false)!.Value;
    Check(del.Digits[0] == "" && del.Focus == 0, "Delete clears the focused cell without moving focus");
    Check(CodeEntryModel.Erase(e0, 0, true)!.Value.Focus == 0, "Backspace in the first empty cell stays in the first cell");
    var gap = CodeEntryModel.Insert("123456", e0, 0)!.Value.Digits; gap[2] = "";
    Check(!CodeEntryModel.Valid(gap) && !CodeEntryModel.Valid(["1","2","3","4","5","66"]), "a code with an empty or oversized cell is never valid");
    var gate = new SubmissionGate();
    int sent = 0;
    foreach (var _ in new[] { "sixth digit", "Enter", "Verify", "Enter again" }) if (gate.TryEnter()) sent++;
    Check(sent == 1 && gate.Used, "one completed entry is submitted exactly once across auto-submit, Enter and Verify");
    Check(new SubmissionGate().TryEnter(), "a new prompt after an incorrect code accepts a new submission");
    var dialogs = File.ReadAllText(Path.Combine(appSource, "Dialogs.cs"));
    var verification = dialogs[dialogs.IndexOf("internal sealed class VerificationDialog", StringComparison.Ordinal)..];
    verification = verification[..verification.IndexOf("internal sealed record CertificateRow", StringComparison.Ordinal)];
    Check(!verification.Contains("PasswordBox") && verification.Contains("VisibleCodeEntry(code,") &&
          !dialogs.Contains("protected void CodeEntry(PasswordBox"),
          "Apple ID verification uses the visible digit entry, not the masked one");
    var entry = dialogs[dialogs.IndexOf("VisibleCodeEntry(TextBox input", StringComparison.Ordinal)..];
    entry = entry[..entry.IndexOf("internal static class Question", StringComparison.Ordinal)];
    Check(entry.Contains("gate.TryEnter()") && entry.Contains("Key.Enter: Submit()") && entry.Contains("e.CancelCommand()") &&
          !entry.Contains("input.Text =") && !entry.Contains("SelectedText") && entry.Contains("\"Live\"") &&
          entry.Contains("FlowDirection.LeftToRight") && entry.Contains("IsUndoEnabled = false"),
          "the entry keeps digits out of the sink TextBox, submits through the gate, and paints complete cells green");
    Check(verification.Contains("if (!gate.TryEnter()) return; Answer = option;"),
          "a delivery-method button cannot follow an automatic code submission");
    Check(!System.Text.RegularExpressions.Regex.IsMatch(code, @"(Log|Trace|Timeline|WriteLine)\w*\([^;]*(Answer|entered\(\)|pin\(\)|Code\(\))"),
          "no verification code or PIN value is passed to logs, traces or diagnostics");
}
var continuationMessage = "Your verification code was accepted, but Apple's sign-in service is temporarily unavailable. Please wait a few minutes and try signing in again.";
Check(EngineMessage.Translate(continuationMessage, s => s == continuationMessage ? "TRANSLATED" : s) == "TRANSLATED",
      "the continuation failure is translated as one catalogue phrase");

Console.WriteLine($"SUCCESS: {passed} Windows logic checks passed");

sealed class Recorder : HttpMessageHandler
{
    internal int Count;
    internal string? Last;
    protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken token)
    {
        Count++;
        Last = request.RequestUri + " " + await request.Content!.ReadAsStringAsync(token);
        return new HttpResponseMessage(System.Net.HttpStatusCode.OK);
    }
}

sealed class TestPreferences { public List<string>? Accounts { get; set; } = []; public string? Active { get; set; } }
