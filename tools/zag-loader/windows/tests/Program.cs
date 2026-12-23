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
