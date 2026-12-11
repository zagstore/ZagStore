using System.Globalization;
using System.IO;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace ZagLoader;

internal sealed class Localisation
{
    private static string Root => Path.Combine(Engine.Root, "tools", "zag-loader", "Localizations");
    private readonly Dictionary<string, string> words = new(StringComparer.Ordinal);

    internal string[] Languages { get; } = Directory.Exists(Root)
        ? Directory.GetDirectories(Root, "*.lproj").Select(path => Path.GetFileNameWithoutExtension(path))
            .OrderBy(name => name, StringComparer.OrdinalIgnoreCase).ToArray()
        : ["en"];

    internal void Select(string tag)
    {
        words.Clear();
        if (!Languages.Contains(tag, StringComparer.Ordinal))
            return;
        var path = Path.Combine(Root, tag + ".lproj", "Localizable.strings");
        if (!File.Exists(path))
            return;
        foreach (var line in File.ReadLines(path))
        {
            var match = Regex.Match(line, """^\s*("(?:[^"\\]|\\.)*")\s*=\s*("(?:[^"\\]|\\.)*")\s*;\s*$""");
            if (!match.Success)
                continue;
            try
            {
                var key = JsonSerializer.Deserialize<string>(match.Groups[1].Value);
                var value = JsonSerializer.Deserialize<string>(match.Groups[2].Value);
                if (!string.IsNullOrEmpty(key) && !string.IsNullOrEmpty(value))
                    words[key] = value;
            }
            catch (JsonException) { /* Fallback to the source phrase. */ }
        }
    }

    internal string Get(string phrase) => words.GetValueOrDefault(phrase, phrase);

    internal static string Name(string tag)
    {
        try { return CultureInfo.GetCultureInfo(tag).NativeName; }
        catch (CultureNotFoundException) { return tag; }
    }
}
