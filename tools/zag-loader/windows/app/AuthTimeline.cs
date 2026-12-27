using System.IO;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace ZagLoader;

/// The engine's sanitised authentication timeline (desktop.py auth_timeline)
/// and its bounded local history (auth_history.py), rendered for Copy
/// Diagnostics. The same rules as DesktopAuthHistory.swift. Every field is
/// checked again here: only allowlisted names, integers, booleans and traces
/// that match the shared trace pattern are shown. Nothing else is accepted.
internal sealed class AuthTimeline
{
    private const int Limit = 5000;
    private static readonly Regex Phase = new(@"\A[a-z_]{1,40}\z");
    private static readonly Regex Trace = new(@"\A[A-Za-z0-9 ()>,./+:-]{1,4000}\z");
    private static readonly Regex Operation = new(@"\A[a-z][a-z0-9-]{0,39}\z");
    private static readonly Regex Fields = new(@"\A(?:[A-Za-z0-9_?-]{1,40}:[a-z]{3,8})(?: [A-Za-z0-9_?-]{1,40}:[a-z]{3,8}){0,31}\z|\Anone\z");
    private static readonly Regex Revision = new(@"\A(?:[0-9a-f]{7,12}|unknown)\z");
    private static readonly Regex At = new(@"\A[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z\z");
    private static readonly Regex Run = new(@"\A[0-9a-f]{8}\z");
    internal const int HistoryLines = 200;
    private static readonly HashSet<string> Stages = new(StringComparer.Ordinal)
    {
        "anisette preflight", "Apple sign-in or verification", "Apple developer session",
        "development certificate inventory", "Apple certificate submission or issuance lookup",
        "Apple certificate replacement inventory", "Apple certificate revocation",
        "Apple replacement certificate issuance", "Apple device registration", "Apple App ID inventory",
        "Apple app identifier registration", "Apple Personal Team profile",
    };
    private readonly StringBuilder text = new();

    internal void Clear() => text.Clear();

    internal bool IsEmpty => text.Length == 0;

    internal string Text => text.ToString();

    /// A line the Windows app itself adds (never engine or server text).
    internal void App(string phase, params (string Name, bool Value)[] facts)
    {
        var line = "app " + phase + string.Concat(facts.Select(f => " " + f.Name + "=" + (f.Value ? "true" : "false")));
        if (text.Length + line.Length + 1 <= Limit) text.Append(line).Append('\n');
    }

    /// Apple's message as the engine sanitised it, checked again: printable,
    /// at most 300 characters, no address or link left.
    internal static bool SafeMessage(string value) =>
        value.Length is > 0 and <= 300 && !value.Any(char.IsControl) && !value.Contains('@') &&
        !value.Contains("://", StringComparison.Ordinal) && !Regex.IsMatch(value, @"\d{6,}");

    internal void Observe(JsonElement message)
    {
        if (Line(message) is { } line && text.Length + line.Length + 1 <= Limit)
            text.Append(line).Append('\n');
    }

    /// The newest validated history lines, oldest first; empty when there are none.
    internal static string HistoryText(string? path)
    {
        try
        {
            if (path is null || !File.Exists(path) || new FileInfo(path).Length > 1024 * 1024) return "";
            var lines = new List<string>();
            foreach (var raw in File.ReadAllLines(path, Encoding.UTF8))
            {
                if (raw.Length > 6000) continue;
                try
                {
                    using var item = JsonDocument.Parse(raw);
                    if (Line(item.RootElement, history: true) is { } line) lines.Add(line);
                }
                catch (JsonException) { }
            }
            return string.Join("\n", lines.Skip(Math.Max(0, lines.Count - HistoryLines)));
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { return ""; }
    }

    internal static string? Line(JsonElement message, bool history = false)
    {
        if (message.ValueKind != JsonValueKind.Object ||
            !message.TryGetProperty("type", out var type) || type.ValueKind != JsonValueKind.String ||
            type.GetString() != "auth_timeline" ||
            !message.TryGetProperty("phase", out var phase) || phase.ValueKind != JsonValueKind.String ||
            !Phase.IsMatch(phase.GetString()!) ||
            !message.TryGetProperty("t", out var t) || t.ValueKind != JsonValueKind.Number ||
            !t.TryGetInt64(out long ms) || ms is < 0 or > 86_400_000)
            return null;
        var facts = new[] { "state", "status", "requests", "code", "srp_fields", "complete", "saved", "trimmed", "uppercase",
                            "inner_space", "ascii", "operation", "status_fields", "response_fields", "trace", "message",
                            "eligible", "reason", "provenance", "legacy", "age_days", "provisioned_by", "schema",
                            "delay", "retry_after", "outcome", "trigger", "condition", "hsc", "stage", "keychain" };
        // The engine sends nothing else: an unknown field rejects the whole event.
        if (message.EnumerateObject().Any(p => p.Name is not ("type" or "phase" or "t") &&
                                               !(history && p.Name is "at" or "run") && !facts.Contains(p.Name)))
            return null;
        var prefix = "";
        if (history)
        {
            if (!message.TryGetProperty("at", out var at) || at.ValueKind != JsonValueKind.String || !At.IsMatch(at.GetString()!) ||
                !message.TryGetProperty("run", out var run) || run.ValueKind != JsonValueKind.String || !Run.IsMatch(run.GetString()!))
                return null;
            prefix = $"{at.GetString()} [{run.GetString()}] ";
        }
        var line = new StringBuilder($"{prefix}+{ms} ms {phase.GetString()}");
        foreach (var name in facts)
        {
            if (!message.TryGetProperty(name, out var value)) continue;
            string? shown = name switch
            {
                "state" when value.ValueKind == JsonValueKind.String && value.GetString() is "found" or "missing" => value.GetString(),
                "status" or "requests" or "code" or "srp_fields" when value.ValueKind == JsonValueKind.Number && value.TryGetInt64(out long number) && Math.Abs(number) < 1_000_000_000 => number.ToString(System.Globalization.CultureInfo.InvariantCulture),
                "reason" when value.ValueKind == JsonValueKind.String && value.GetString() is "saved_device" or "new_device" or "no_native" => value.GetString(),
                "trigger" when value.ValueKind == JsonValueKind.String && value.GetString() is "apple_code" or "resync_required" => value.GetString(),
                "condition" when value.ValueKind == JsonValueKind.String && value.GetString() is "resync_required" => value.GetString(),
                "hsc" when value.ValueKind == JsonValueKind.Number && value.TryGetInt64(out long hsc) && hsc == 434 => "434",
                "provenance" when value.ValueKind == JsonValueKind.String && value.GetString() is "known" or "unknown" => value.GetString(),
                "legacy" when value.ValueKind == JsonValueKind.String && value.GetString() is "inaccessible" => value.GetString(),
                "schema" when value.ValueKind == JsonValueKind.String && value.GetString() is "windows-transport-2" or "unknown" => value.GetString(),
                "provisioned_by" when value.ValueKind == JsonValueKind.String && Revision.IsMatch(value.GetString()!) => value.GetString(),
                "delay" when value.ValueKind == JsonValueKind.Number && value.TryGetInt64(out long delay) && delay is >= 1 and <= 120 => delay.ToString(System.Globalization.CultureInfo.InvariantCulture),
                "retry_after" when value.ValueKind == JsonValueKind.String && value.GetString() is "absent" or "invalid" or "seconds" or "date" => value.GetString(),
                "outcome" when value.ValueKind == JsonValueKind.String && value.GetString() is "signed_in" or "verification_requested" or "service_unavailable" or "failed" or "succeeded" => value.GetString(),
                "age_days" when value.ValueKind == JsonValueKind.Number && value.TryGetInt64(out long days) && days is >= 0 and <= 100_000 => days.ToString(System.Globalization.CultureInfo.InvariantCulture),
                "complete" or "saved" or "trimmed" or "uppercase" or "inner_space" or "ascii" or "eligible" when value.ValueKind is JsonValueKind.True or JsonValueKind.False => value.GetBoolean() ? "true" : "false",
                "trace" when value.ValueKind == JsonValueKind.String && Trace.IsMatch(value.GetString()!) => value.GetString(),
                "operation" when value.ValueKind == JsonValueKind.String && Operation.IsMatch(value.GetString()!) => value.GetString(),
                "status_fields" or "response_fields" when value.ValueKind == JsonValueKind.String && Fields.IsMatch(value.GetString()!) => value.GetString(),
                "message" when value.ValueKind == JsonValueKind.String && SafeMessage(value.GetString()!) => "\u201C" + value.GetString() + "\u201D",
                "stage" when value.ValueKind == JsonValueKind.String && Stages.Contains(value.GetString()!) => "\u201C" + value.GetString() + "\u201D",
                "keychain" when value.ValueKind == JsonValueKind.String && value.GetString() is "permission_required" or "locked" or "granted" or "denied" or "cancelled" or "missing" or "removed" or "still_present" or "failed" or "migrated" or "legacy_protected" or "legacy_untouched" => value.GetString(),
                _ => null
            };
            if (shown is null) return null;
            line.Append(' ').Append(name).Append('=').Append(shown);
        }
        return line.ToString();
    }
}
