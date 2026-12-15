using System.Text.Json;

namespace ZagLoader;

// Same helper as Engine.cs, which depends on WPF and is not compiled here.
internal static class JsonText
{
    internal static string Text(this JsonElement value, string name, string fallback = "") =>
        value.ValueKind == JsonValueKind.Object && value.TryGetProperty(name, out var field)
            && field.ValueKind == JsonValueKind.String ? field.GetString() ?? fallback : fallback;
}
