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
Console.WriteLine($"SUCCESS: {passed} Windows logic checks passed");
