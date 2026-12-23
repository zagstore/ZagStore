using System.Threading;
using System.Text.Json;

namespace ZagLoader;

/// Remembered Apple IDs come from desktop.json alone and are shown as soon as
/// the window opens. Session status from the engine only adds team names and
/// expiry; it never removes, hides or reorders a remembered account. Startup
/// work runs independently, so a slow, failing or unavailable step (update
/// check, Apple TV list, device discovery) cannot delay or block the others.
internal static class AccountStartup
{
    internal sealed record Row(string Email, string Team, long? Expires);

    /// Maximum height of the Apple ID list before it scrolls: four rows and
    /// half of the next, so more accounts are visibly available. One row is
    /// 72 (44 avatar + 2 x 9 padding + 2 border + 2 x 4 margin).
    internal const double ListMaxHeight = 4 * 72 + 36;

    internal static List<Row> Remembered(IEnumerable<string> accounts) =>
        accounts.Select(email => new Row(email, "", null)).ToList();

    /// Keeps details already known for an account while a new refresh runs,
    /// so a signed-in account does not flicker to signed out.
    internal static List<Row> Keeping(IEnumerable<string> remembered, IEnumerable<Row> shown) =>
        remembered.Select(email => shown.FirstOrDefault(row => string.Equals(row.Email, email, StringComparison.OrdinalIgnoreCase))
                                   is { } known ? known with { Email = email } : new Row(email, "", null)).ToList();

    /// Adds session details from the engine's reply. Anything unexpected in
    /// the reply leaves that account shown as remembered (signed out).
    internal static List<Row> WithSessions(IReadOnlyList<string> remembered, JsonElement response)
    {
        var replies = response.ValueKind == JsonValueKind.Array
            ? response.EnumerateArray().Where(item => item.ValueKind == JsonValueKind.Object).ToList()
            : [];
        return remembered.Select(email =>
        {
            foreach (var item in replies)
            {
                if (!item.TryGetProperty("account", out var account) || account.ValueKind != JsonValueKind.String
                    || !string.Equals(account.GetString(), email, StringComparison.OrdinalIgnoreCase))
                    continue;
                var team = item.TryGetProperty("name", out var name) && name.ValueKind == JsonValueKind.String
                    ? name.GetString() ?? "" : "";
                long? expires = item.TryGetProperty("expires", out var expiry) && expiry.ValueKind == JsonValueKind.Number
                    && expiry.TryGetInt64(out long unix) ? unix : null;
                return new Row(email, team.Length <= 200 ? team : "", expires);
            }
            return new Row(email, "", null);
        }).ToList();
    }

    /// Each session refresh takes a number; only the newest may change the
    /// list, so a slow earlier reply cannot override newer account state.
    internal sealed class Generation
    {
        private int current;
        internal int Next() => Interlocked.Increment(ref current);
        internal bool IsCurrent(int generation) => generation == Volatile.Read(ref current);
    }

    /// Starts every step at once. A failure is reported and never stops or
    /// delays another step.
    internal static Task RunIndependently(IEnumerable<Func<Task>> steps, Action<Exception> report) =>
        Task.WhenAll(steps.Select(async step =>
        {
            try { await step(); }
            catch (Exception error) when (error is not (OutOfMemoryException or StackOverflowException)) { report(error); }
        }).ToList());
}
