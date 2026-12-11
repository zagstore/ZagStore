using System.Diagnostics;
using System.IO;
using System.Text;
using System.Text.Json;

namespace ZagLoader;

internal static class Engine
{
    internal static string Root { get; } = Path.GetFullPath(AppContext.BaseDirectory);
    private static string Python => Path.Combine(Root, "python", "python.exe");
    private static string Tools => Path.Combine(Root, "tools", "zag-loader");
    private static string Helpers => Path.Combine(Root, "helpers");

    internal static string Text(this JsonElement value, string name, string fallback = "") =>
        value.ValueKind == JsonValueKind.Object && value.TryGetProperty(name, out var field)
            && field.ValueKind == JsonValueKind.String ? field.GetString() ?? fallback : fallback;

    internal static JsonElement Field(this JsonElement value, string name) =>
        value.ValueKind == JsonValueKind.Object && value.TryGetProperty(name, out var field) ? field : default;

    internal static bool Flag(this JsonElement value, string name) => value.Field(name).ValueKind == JsonValueKind.True;

    private static Process Start(string file, IEnumerable<string> arguments)
    {
        if (!File.Exists(file))
            throw new InvalidOperationException("A required Zag Loader runtime file is missing. Reinstall Zag Loader.");
        var info = new ProcessStartInfo(file)
        {
            WorkingDirectory = Root, UseShellExecute = false, CreateNoWindow = true,
            RedirectStandardInput = true, RedirectStandardOutput = true, RedirectStandardError = true,
            StandardInputEncoding = new UTF8Encoding(false),
            StandardOutputEncoding = new UTF8Encoding(false)
        };
        foreach (var argument in arguments)
            info.ArgumentList.Add(argument);
        return Process.Start(info) ?? throw new InvalidOperationException("Could not launch the Zag Loader helper.");
    }

    internal static Task<JsonElement> DeviceAsync(params string[] arguments) =>
        ReadAsync(Path.Combine(Helpers, "zag-usb.exe"), arguments, TimeSpan.FromSeconds(105));

    internal static Task<JsonElement> InspectIpaAsync(string path) =>
        ReadAsync(Python, ["-I", "-B", Path.Combine(Tools, "ipa_preview.py"), path], TimeSpan.FromSeconds(25));

    internal static Task<JsonElement> SessionsAsync(IEnumerable<string> accounts) =>
        ReadAsync(Python, PythonArgs(false).Concat(["session-status"])
            .Concat(accounts.SelectMany(account => new[] { "--account", account })), TimeSpan.FromSeconds(15));

    private static async Task<JsonElement> ReadAsync(string file, IEnumerable<string> arguments, TimeSpan timeout)
    {
        using var child = Start(file, arguments);
        child.StandardInput.Close();
        try
        {
            using var deadline = new CancellationTokenSource(timeout);
            var ignored = child.StandardError.BaseStream.CopyToAsync(Stream.Null, deadline.Token);
            var output = await child.StandardOutput.ReadToEndAsync(deadline.Token);
            await child.WaitForExitAsync(deadline.Token);
            await ignored;
            if (child.ExitCode != 0)
                throw new InvalidOperationException("The helper could not complete this request.");
            if (output.Length is 0 or > 2_000_000)
                throw new InvalidOperationException("The helper returned an invalid response.");
            using var doc = JsonDocument.Parse(output);
            return doc.RootElement.Clone();
        }
        finally
        {
            if (!child.HasExited)
                child.Kill(entireProcessTree: true);
        }
    }

    private static IEnumerable<string> PythonArgs(bool pipe) =>
        new[] { "-I", "-B", Path.Combine(Tools, "zag_loader.py"), "--precompiled-helpers", Helpers }
            .Concat(pipe ? ["--ui-pipe"] : Array.Empty<string>());

    internal static async Task<JsonElement> RunAsync(IEnumerable<string> arguments,
        Func<JsonElement, Task<string?>> prompt, Action<JsonElement> observe)
    {
        using var child = Start(Python, PythonArgs(true).Concat(arguments));
        try
        {
            var discard = child.StandardError.BaseStream.CopyToAsync(Stream.Null);
            JsonElement result = default;
            string? failure = null;
            while (await child.StandardOutput.ReadLineAsync() is { } line)
            {
                if (line.Length > 2_000_000)
                    throw new InvalidOperationException("The helper returned an oversized response.");
                using var doc = JsonDocument.Parse(line);
                var item = doc.RootElement;
                switch (item.Text("type"))
                {
                    case "prompt":
                        var answer = await prompt(item);
                        var wire = answer is null
                            ? "{\"cancel\":true}"
                            : JsonSerializer.Serialize(new { value = answer });
                        await child.StandardInput.WriteLineAsync(wire);
                        await child.StandardInput.FlushAsync();
                        break;
                    case "finished":
                        result = item.Field("result").Clone();
                        break;
                    case "error":
                        failure = item.Text("message", "The operation failed.");
                        break;
                    default:
                        observe(item);
                        break;
                }
            }
            await child.WaitForExitAsync();
            await discard;
            if (child.ExitCode != 0 || result.ValueKind != JsonValueKind.Object)
                throw new InvalidOperationException(failure ?? "The Zag Loader operation did not complete.");
            return result;
        }
        finally
        {
            if (!child.HasExited)
                child.Kill(entireProcessTree: true);
        }
    }
}
