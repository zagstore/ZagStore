using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace ZagLoader;

/// The engine's sanitised Windows authentication timeline (desktop.py
/// auth_timeline), rendered for Copy Diagnostics. Every field is checked
/// again here: only allowlisted names, integers, booleans and traces that
/// match the shared trace pattern are shown. Nothing else is accepted.
internal sealed class AuthTimeline
{
    private const int Limit = 3500;
    private static readonly Regex Phase = new(@"\A[a-z_]{1,40}\z");
    private static readonly Regex Trace = new(@"\A[A-Za-z0-9 ()>,./+:-]{1,4000}\z");
    private readonly StringBuilder text = new();

    internal void Clear() => text.Clear();

    internal bool IsEmpty => text.Length == 0;

    internal string Text => text.ToString();

    internal void Observe(JsonElement message)
    {
        if (Line(message) is { } line && text.Length + line.Length + 1 <= Limit)
            text.Append(line).Append('\n');
    }

    internal static string? Line(JsonElement message)
    {
        if (message.ValueKind != JsonValueKind.Object ||
            !message.TryGetProperty("type", out var type) || type.ValueKind != JsonValueKind.String ||
            type.GetString() != "auth_timeline" ||
            !message.TryGetProperty("phase", out var phase) || phase.ValueKind != JsonValueKind.String ||
            !Phase.IsMatch(phase.GetString()!) ||
            !message.TryGetProperty("t", out var t) || t.ValueKind != JsonValueKind.Number ||
            !t.TryGetInt64(out long ms) || ms is < 0 or > 86_400_000)
            return null;
        var facts = new[] { "state", "status", "requests", "code", "complete", "saved", "trace" };
        // The engine sends nothing else: an unknown field rejects the whole event.
        if (message.EnumerateObject().Any(p => p.Name is not ("type" or "phase" or "t") && !facts.Contains(p.Name)))
            return null;
        var line = new StringBuilder($"+{ms} ms {phase.GetString()}");
        foreach (var name in facts)
        {
            if (!message.TryGetProperty(name, out var value)) continue;
            string? shown = name switch
            {
                "state" when value.ValueKind == JsonValueKind.String && value.GetString() is "found" or "missing" => value.GetString(),
                "status" or "requests" or "code" when value.ValueKind == JsonValueKind.Number && value.TryGetInt64(out long number) && Math.Abs(number) < 1_000_000_000 => number.ToString(System.Globalization.CultureInfo.InvariantCulture),
                "complete" or "saved" when value.ValueKind is JsonValueKind.True or JsonValueKind.False => value.GetBoolean() ? "true" : "false",
                "trace" when value.ValueKind == JsonValueKind.String && Trace.IsMatch(value.GetString()!) => value.GetString(),
                _ => null
            };
            if (shown is null) return null;
            line.Append(' ').Append(name).Append('=').Append(shown);
        }
        return line.ToString();
    }
}
