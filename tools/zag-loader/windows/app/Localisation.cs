using System.Globalization;
using System.IO;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace ZagLoader;

internal sealed class Localisation
{
    private static string Root => Path.Combine(Engine.Root, "tools", "zag-loader", "Localizations");
    private readonly Dictionary<string, string> words = new(StringComparer.Ordinal);

    // ZAG_TRANSLATION_COLD_START_121_20261215: verified catalogue snapshot from bundled helper.
    private readonly string[] bundled = Directory.Exists(Root)
        ? Directory.GetDirectories(Root, "*.lproj").Select(path => Path.GetFileNameWithoutExtension(path))
            .OrderBy(name => name, StringComparer.OrdinalIgnoreCase).ToArray()
        : ["en"];
    private Dictionary<string, Dictionary<string,string>> official = new(StringComparer.Ordinal);
    private static Dictionary<string,string> officialNames = new(StringComparer.Ordinal);
    private string officialFingerprint = "";
    internal string[] Languages => bundled.Concat(official.Keys).Distinct(StringComparer.Ordinal)
        .OrderBy(tag => tag == "en" ? 0 : tag == "en-US" ? 1 : 2)
        .ThenBy(tag => Name(tag),StringComparer.CurrentCultureIgnoreCase).ToArray();

    internal bool ReplaceVerifiedCatalogues(JsonElement snapshot)
    {
        if (!snapshot.Flag("ok") || snapshot.Text("fingerprint") is not { Length: 64 } fingerprint ||
            fingerprint == officialFingerprint || snapshot.Field("catalogues").ValueKind != JsonValueKind.Object)
            return false;
        var next = new Dictionary<string,Dictionary<string,string>>(StringComparer.Ordinal);
        var names = new Dictionary<string,string>(StringComparer.Ordinal);
        foreach (var pack in snapshot.Field("catalogues").EnumerateObject())
        {
            if (!Regex.IsMatch(pack.Name,@"\A[a-zA-Z0-9-]{2,35}\z") || next.Count >= 256)
                throw new InvalidOperationException("Invalid verified translation snapshot.");
            var metadata = pack.Value.Field("language");
            if (metadata.Text("id") != pack.Name || string.IsNullOrWhiteSpace(metadata.Text("nativeName")))
                throw new InvalidOperationException("Invalid verified language metadata.");
            var table = pack.Value.Field("translations").Deserialize<Dictionary<string,string>>()
                ?? throw new InvalidOperationException("Invalid verified catalogue.");
            next.Add(pack.Name,table); names.Add(pack.Name,metadata.Text("nativeName"));
        }
        bool changed = official.Count != 0 || next.Count != 0;
        official=next; officialNames=names; officialFingerprint=fingerprint;
        return changed;
    }

    internal void Select(string tag)
    {
        words.Clear();
        if (!Languages.Contains(tag, StringComparer.Ordinal))
            tag = "en";
        // Never use a remotely delivered language tag as a filesystem path.
        var path = Path.Combine(Root, (bundled.Contains(tag,StringComparer.Ordinal) ? tag : "en") + ".lproj", "Localizable.strings");
        foreach (var line in File.Exists(path) ? File.ReadLines(path) : Array.Empty<string>())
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
        if (official.TryGetValue(tag,out var updates))
            foreach (var entry in updates) words[entry.Key]=entry.Value;
    }

    internal string Get(string phrase) => words.GetValueOrDefault(phrase, phrase);

    internal static string Name(string tag)
    {
        if (tag == "en") return "English (UK)";
        if (tag == "en-US") return "English (US)";
        if (officialNames.TryGetValue(tag,out var native)) return native;
        try { return CultureInfo.GetCultureInfo(tag).NativeName; }
        catch (CultureNotFoundException) { return tag; }
    }
}
