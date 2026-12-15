namespace ZagLoader;

/// Same rule as the macOS installer: an explicitly selected Apple ID whose
/// locally saved developer session is still valid is consent to reuse it.
/// Only the account identifier and an empty password are sent; the engine
/// still validates the saved session with Apple, and a rejected or expired
/// session produces the normal password and two-factor prompts.
internal static class SessionReuse
{
    internal const string Prompt = "Apple ID session credentials: ";

    internal static string? Account(string? active, IEnumerable<(string Email, long? Expires)> sessions, DateTimeOffset now)
    {
        if (string.IsNullOrWhiteSpace(active)) return null;
        foreach (var (email, expires) in sessions)
            if (string.Equals(email, active, StringComparison.OrdinalIgnoreCase))
                return expires is { } unix && unix > now.ToUnixTimeSeconds() + 60 ? email : null;
        return null;
    }

    internal static string Reply(string account) =>
        System.Text.Json.JsonSerializer.Serialize(new { email = account, password = "", keep = true });
}
