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

    private static Process Start(string file, IEnumerable<string> arguments, Analytics? analytics = null)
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
        Analytics.ClearEnvironment(info.Environment);
        analytics?.AddEnvironment(info.Environment);
        foreach (var argument in arguments)
            info.ArgumentList.Add(argument);
        return Process.Start(info) ?? throw new InvalidOperationException("Could not launch the Zag Loader helper.");
    }

    private static string TvExecutable => Path.Combine(Helpers, "zag-tvos.exe");
    internal static bool TvAvailable => File.Exists(TvExecutable);

    internal static Task<JsonElement> TvAsync(params string[] arguments) =>
        ReadAsync(TvExecutable, arguments, TimeSpan.FromSeconds(35));

    internal static async Task<JsonElement> PairTvAsync(string target, Func<string?> readPin)
    {
        using var child = Start(TvExecutable, ["pair", "--target", target, "--ui-pipe"]);
        using var deadline = new CancellationTokenSource(TimeSpan.FromMinutes(3));
        try
        {
            var discard = child.StandardError.BaseStream.CopyToAsync(Stream.Null, deadline.Token);
            var first = await child.StandardOutput.ReadLineAsync(deadline.Token);
            if (first is not null && first.Trim() == "{\"event\":\"pairing_pin_requested\"}")
            {
                var pin = readPin();
                if (pin is not null)
                    await child.StandardInput.WriteLineAsync(pin);
                first = null;
            }
            child.StandardInput.Close();
            var report = first + await child.StandardOutput.ReadToEndAsync(deadline.Token);
            await child.WaitForExitAsync(deadline.Token);
            await discard;
            if (child.ExitCode != 0 || report.Length is 0 or > 2_000_000)
                throw new InvalidOperationException("Apple TV pairing could not be verified.");
            using var parsed = JsonDocument.Parse(report);
            if (!parsed.RootElement.Flag("ok"))
                throw new InvalidOperationException("Apple TV pairing could not be verified.");
            return parsed.RootElement.Clone();
        }
        finally
        {
            if (!child.HasExited)
                child.Kill(entireProcessTree: true);
        }
    }

    internal static Task<JsonElement> DeviceAsync(params string[] arguments) =>
        ReadAsync(Path.Combine(Helpers, "zag-usb.exe"), arguments, TimeSpan.FromSeconds(105));

    internal static Task<JsonElement> InspectIpaAsync(string path) =>
        ReadAsync(Python, ["-I", "-B", Path.Combine(Tools, "ipa_preview.py"), path], TimeSpan.FromSeconds(25));

    internal static Task<JsonElement> VerifyUpdateAsync(string manifest, string installer, string version, int build) =>
        ReadAsync(Python, ["-I", "-B", Path.Combine(Tools, "windows_update.py"), manifest, installer,
            Path.Combine(Helpers, "openssl.exe"), version, build.ToString(System.Globalization.CultureInfo.InvariantCulture)],
            TimeSpan.FromSeconds(45));

    internal static async Task<bool> UpdateAvailableAsync()
    {
        var script = Path.Combine(Tools, "windows_update.py");
        if (!File.Exists(script) || !File.Exists(Path.Combine(Root, "unins000.exe")))
            return false;
        var capabilities = await ReadAsync(Python, ["-I", "-B", script, "--capabilities"], TimeSpan.FromSeconds(10));
        return capabilities.Flag("signed_installer_updates");
    }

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

    internal static Task<JsonElement> RunAsync(IEnumerable<string> arguments,
        Func<JsonElement, Task<string?>> prompt, Action<JsonElement> observe, Analytics? analytics = null) =>
        RunPipeAsync(PythonArgs(true).Concat(arguments), prompt, observe, analytics);

    internal static Task<JsonElement> InstallTvAsync(IEnumerable<string> arguments,
        Func<JsonElement, Task<string?>> prompt, Action<JsonElement> observe) =>
        RunPipeAsync(new[] { "-I", "-B", Path.Combine(Tools, "tvos_gui.py"), "--helpers", Helpers }
            .Concat(arguments), prompt, observe, null);

    private static async Task<JsonElement> RunPipeAsync(IEnumerable<string> arguments,
        Func<JsonElement, Task<string?>> prompt, Action<JsonElement> observe, Analytics? analytics)
    {
        using var child = Start(Python, arguments, analytics);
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
            if (result.ValueKind != JsonValueKind.Object ||
                (child.ExitCode != 0 && (failure is not null || result.Text("signing_setup") != "incomplete"
                    || result.Text("installed_bundle").Length == 0)))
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
