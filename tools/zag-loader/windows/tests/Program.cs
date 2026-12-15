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
