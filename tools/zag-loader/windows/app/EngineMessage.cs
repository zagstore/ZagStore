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
    private static readonly Regex Exited = new(@"\AInstaller exited \((-?[0-9]{1,10})\)\z");

    internal static string Translate(string message, Func<string, string> t, int depth = 0)
    {
        var exact = t(message);
        if (exact != message || depth > 4) return exact;
        if (Exited.Match(message) is { Success: true } exited)
            return t("Installer exited ({0})").Replace("{0}", exited.Groups[1].Value);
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
