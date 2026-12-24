using System.Text.Json;
using System.Text.RegularExpressions;

namespace ZagLoader;

/// Display-only translation of the engine's failure messages, matching
/// DesktopLanguage.engineMessage on macOS. The engine appends " (Apple code N)"
/// and, on Windows, a line of request steps to its guidance, so the whole
/// message is never a catalogue key: translate the guidance and keep codes,
/// request steps and diagnostic suffixes exactly as sent.
internal static class EngineMessage
{
    private static readonly Regex Code = new(@" \(Apple code (-?[0-9]{1,10})\)\z");
    private static readonly Regex TvPairing = new(@"\AApple TV pairing could not be verified \(([a-z0-9_]{1,64})\)\.\z");
    private static readonly Regex Exited = new(@"\AInstaller exited \((-?[0-9]{1,10})\)\z");

    // Structured parts (ui_protocol.UIText), as on macOS: each part is a
    // catalogue template with parameters, or verbatim technical text. Used
    // only when their English rendering reproduces the message exactly.
    internal abstract record Part(string Joiner);
    internal sealed record TemplatePart(string Template, object[] Arguments, string Joiner) : Part(Joiner);
    internal sealed record VerbatimPart(string Text, string Joiner) : Part(Joiner);
    internal sealed record NestedArgument(string Template, string[] Arguments);

    private static readonly Dictionary<string, Part[]> structured = new(StringComparer.Ordinal);
    private static readonly Regex Token = new(@"\{([0-9])\}");

    internal static void Register(string message, JsonElement parts)
    {
        if (Parse(parts, message) is not { } parsed) return;
        lock (structured)
        {
            if (structured.Count >= 64) structured.Clear();
            structured[message] = parsed;
        }
    }

    internal static Part[]? Parse(JsonElement parts, string message)
    {
        if (parts.ValueKind != JsonValueKind.Array || parts.GetArrayLength() is 0 or > 32) return null;
        var list = new List<Part>();
        foreach (var row in parts.EnumerateArray())
        {
            if (row.ValueKind != JsonValueKind.Object) return null;
            string joiner = "";
            JsonElement? template = null, verbatim = null, arguments = null;
            foreach (var field in row.EnumerateObject())
                switch (field.Name)
                {
                    case "j" when field.Value.ValueKind == JsonValueKind.String && field.Value.GetString()!.Length <= 2:
                        joiner = field.Value.GetString()!; break;
                    case "t" when field.Value.ValueKind == JsonValueKind.String: template = field.Value; break;
                    case "v" when field.Value.ValueKind == JsonValueKind.String: verbatim = field.Value; break;
                    case "a" when field.Value.ValueKind == JsonValueKind.Array && field.Value.GetArrayLength() <= 8: arguments = field.Value; break;
                    default: return null;
                }
            if (verbatim is { } v && template is null && arguments is null && v.GetString()!.Length <= 2048)
                list.Add(new VerbatimPart(v.GetString()!, joiner));
            else if (template is { } t && verbatim is null && t.GetString()!.Length <= 2048)
            {
                var values = new List<object>();
                foreach (var item in arguments?.EnumerateArray() ?? Enumerable.Empty<JsonElement>())
                {
                    if (item.ValueKind == JsonValueKind.String && item.GetString()!.Length <= 512)
                        values.Add(item.GetString()!);
                    else if (item.ValueKind == JsonValueKind.Object && item.TryGetProperty("t", out var inner) &&
                             inner.ValueKind == JsonValueKind.String && inner.GetString()!.Length <= 1024 &&
                             item.EnumerateObject().All(f => f.Name is "t" or "a"))
                    {
                        var nested = item.TryGetProperty("a", out var a) && a.ValueKind == JsonValueKind.Array && a.GetArrayLength() <= 8
                            ? a.EnumerateArray().Select(x => x.ValueKind == JsonValueKind.String ? x.GetString()! : null).ToArray()
                            : item.TryGetProperty("a", out _) ? null : Array.Empty<string>();
                        if (nested is null || nested.Any(x => x is null)) return null;
                        values.Add(new NestedArgument(inner.GetString()!, nested!));
                    }
                    else return null;
                }
                list.Add(new TemplatePart(t.GetString()!, values.ToArray(), joiner));
            }
            else return null;
        }
        var result = list.ToArray();
        return Render(result, phrase => phrase) == message ? result : null;
    }

    private static string Fill(string template, IReadOnlyList<string> values) =>
        Token.Replace(template, m => int.Parse(m.Groups[1].Value) is var i && i < values.Count ? values[i] : m.Value);

    internal static string Render(Part[] parts, Func<string, string> t) =>
        string.Concat(parts.Select(part => part.Joiner + part switch
        {
            VerbatimPart v => v.Text,
            TemplatePart p => Fill(t(p.Template), p.Arguments.Select(a => a is NestedArgument n ? Fill(t(n.Template), n.Arguments) : (string)a).ToArray()),
            _ => ""
        }));

    internal static string Translate(string message, Func<string, string> t, int depth = 0)
    {
        Part[]? parts;
        lock (structured) structured.TryGetValue(message, out parts);
        if (parts is not null && depth == 0) return Render(parts, t);
        var exact = t(message);
        if (exact != message || depth > 4) return exact;
        if (Exited.Match(message) is { Success: true } exited)
            return t("Installer exited ({0})").Replace("{0}", exited.Groups[1].Value);
        if (TvPairing.Match(message) is { Success: true } pairing)
            return t("Apple TV pairing could not be verified ({0}).").Replace("{0}", pairing.Groups[1].Value);
        int diagnostics = message.IndexOf(" Diagnostics: ", StringComparison.Ordinal);
        if (diagnostics > 0)
            return Translate(message[..diagnostics], t, depth + 1) + message[diagnostics..];
        if (Code.Match(message) is { Success: true } code)
            return t("{0} (Apple code {1})")
                .Replace("{1}", code.Groups[1].Value)
                .Replace("{0}", Translate(message[..code.Index], t, depth + 1));
        if (message.Contains('\n'))
            return string.Join("\n", message.Split('\n').Select(line => Translate(line, t, depth + 1)));
        return message;
    }
}
