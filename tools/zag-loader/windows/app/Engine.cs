using System.Diagnostics;
using System.IO;
using System.Text;
using System.Text.Json;

namespace ZagLoader;

internal sealed class CredentialPromptCancelledException : OperationCanceledException { }

internal static class Engine
{
    /// The person cancelled the running operation (the engine was stopped).
    internal sealed class CancelledException(string message) : InvalidOperationException(message) { }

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

    /// %LOCALAPPDATA%\Zag Loader\Diagnostics\auth-history.jsonl, set by the main window.
    internal static string? AuthHistoryPath { get; set; }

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
        // Not secret: lets the engine record which build provisioned an ADI device.
        info.Environment["ZAG_LOADER_REVISION"] = BuildRevision.Current;
        // Bounded, sanitised authentication history (auth_history.py), kept across launches.
        if (AuthHistoryPath is { } history) info.Environment["ZAG_AUTH_HISTORY"] = history;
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
        using var child = Start(TvExecutable, ["pair", "--target", target, "--host-name", "Zag Loader - Windows", "--seconds", "6", "--ui-pipe"]);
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
            if (report.Length is 0 or > 2_000_000)
                throw new InvalidOperationException("Apple TV pairing returned no valid response.");
            using var parsed = JsonDocument.Parse(report);
            if (child.ExitCode != 0 || !parsed.RootElement.Flag("ok"))
            {
                var code=parsed.RootElement.Field("error").Text("code");
                var safe=System.Text.RegularExpressions.Regex.IsMatch(code,@"\A[a-z0-9_]{1,64}\z") ? code : "unknown_error";
                throw new InvalidOperationException("Apple TV pairing could not be verified ("+safe+")."); // l10n-exempt shown via the "Apple TV pairing could not be verified ({0})." template (EngineMessage)
            }
            return parsed.RootElement.Clone();
        }
        finally
        {
            if (!child.HasExited)
                child.Kill(entireProcessTree: true);
        }
    }

    internal static Task<JsonElement> NativeDirectDiscoveryAsync(string[] ids) =>
        ReadAsync(Path.Combine(Helpers, "zag-usb.exe"), new[] { "discover-direct" }.Concat(ids), TimeSpan.FromSeconds(32));

    internal static Task<JsonElement> DirectAddressesAsync(string[] interfaces) =>
        ReadAsync(Python, new[] { "-I", "-B", Path.Combine(Tools, "direct_wifi_discovery.py") }.Concat(interfaces), TimeSpan.FromSeconds(8));

    internal static Task<JsonElement> DirectStatusAsync(string id, string transport) =>
        ReadAsync(Path.Combine(Helpers, "zag-usb.exe"), new[] { "--target", id, transport, "status" }, TimeSpan.FromSeconds(18));

    internal static Task<JsonElement> DeviceAsync(params string[] arguments) =>
        ReadAsync(Path.Combine(Helpers, "zag-usb.exe"), arguments, TimeSpan.FromSeconds(105));

    internal static Task<JsonElement> InspectIpaAsync(string path) =>
        ReadAsync(Python, ["-I", "-B", Path.Combine(Tools, "ipa_preview.py"), path], TimeSpan.FromSeconds(25));

    internal static Task<JsonElement> ReleaseCaptionAsync(string channel) =>
        ReadAsync(Python,["-I","-B",Path.Combine(Tools,"windows_release.py"),"--caption",Path.Combine(Helpers,"openssl.exe"),channel],TimeSpan.FromSeconds(50));

    internal static Task<JsonElement> UpdateCapabilitiesAsync() =>
        ReadAsync(Python, ["-I", "-B", Path.Combine(Tools, "windows_update.py"), "--capabilities"], TimeSpan.FromSeconds(15));

    /// "installed" only when this copy was set up by the installer; a portable
    /// copy keeps receiving the portable package.
    internal static string InstallationMode => File.Exists(Path.Combine(Root, "unins000.exe")) ? "installed" : "portable";

    private static IEnumerable<string> UpdateArguments(string command, string version, int build, string mode) =>
        ["-I", "-B", Path.Combine(Tools, "windows_update.py"), command, "--openssl", Path.Combine(Helpers, "openssl.exe"),
         "--version", version, "--build", build.ToString(System.Globalization.CultureInfo.InvariantCulture), "--mode", mode];

    internal static Task<JsonElement> UpdateCheckAsync(string version, int build, string mode) =>
        ReadAsync(Python, UpdateArguments("check", version, build, mode), TimeSpan.FromSeconds(60));

    /// Streams progress lines; the last line is the result. Cancel installation stops it.
    internal static async Task<JsonElement> UpdateDownloadAsync(string version, int build, string mode, Action<long, long> progress)
    {
        using var child = Start(Python, UpdateArguments("download", version, build, mode));
        child.StandardInput.Close();
        cancelRequested = false;
        active = child;
        try
        {
            using var deadline = new CancellationTokenSource(TimeSpan.FromMinutes(20));
            var discard = child.StandardError.BaseStream.CopyToAsync(Stream.Null, deadline.Token);
            JsonElement result = default;
            var received = false;
            while (await child.StandardOutput.ReadLineAsync(deadline.Token) is { } line)
            {
                if (line.Length > 64 * 1024)
                    throw new InvalidOperationException("The update helper returned an invalid response.");
                using var document = JsonDocument.Parse(line);
                var root = document.RootElement;
                if (root.ValueKind == JsonValueKind.Object && root.TryGetProperty("progress", out var done)
                    && root.TryGetProperty("total", out var total) && done.TryGetInt64(out var bytes) && total.TryGetInt64(out var size))
                {
                    progress(bytes, size);
                    continue;
                }
                result = root.Clone();
                received = true;
            }
            await child.WaitForExitAsync(deadline.Token);
            if (cancelRequested)
                throw new InvalidOperationException("The update download was cancelled.");
            if (!received)
                throw new InvalidOperationException("The update helper returned no result.");
            return result;
        }
        finally
        {
            active = null;
            if (!child.HasExited)
                child.Kill(entireProcessTree: true);
        }
    }

    internal static Task<JsonElement> SessionsAsync(IEnumerable<string> accounts) =>
        ReadAsync(Python, PythonArgs(false).Concat(["session-status"])
            .Concat(accounts.SelectMany(account => new[] { "--account", account })), TimeSpan.FromSeconds(15));

    // ZAG_TRANSLATION_COLD_START_121_20261215
    internal static Task<JsonElement> TranslationCataloguesAsync(bool check) =>
        ReadAsync(Python, ["-I", "-B", Path.Combine(Tools, "windows_translation_client.py"), check ? "check" : "load"],
            TimeSpan.FromMinutes(4), 64 * 1024 * 1024);

    private static async Task<JsonElement> ReadAsync(string file, IEnumerable<string> arguments, TimeSpan timeout, int maximumOutput = 2_000_000)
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
            if (output.Length == 0 || output.Length > maximumOutput)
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

    private static Process? active;
    /// Diagnostics: whether the last engine failure text had Mac terms replaced.
    internal static bool LastFailureAdjusted { get; private set; }
    private static volatile bool cancelRequested;

    /// Same behaviour as the macOS Cancel installation link: the engine is
    /// stopped; a pending prompt is never answered on the user's behalf.
    internal static bool Cancel()
    {
        var child = active;
        if (child is null || cancelRequested) return false;
        cancelRequested = true;
        try { if (!child.HasExited) child.Kill(entireProcessTree: true); }
        catch (Exception error) when (error is InvalidOperationException or System.ComponentModel.Win32Exception) { }
        return true;
    }

    private static async Task<JsonElement> RunPipeAsync(IEnumerable<string> arguments,
        Func<JsonElement, Task<string?>> prompt, Action<JsonElement> observe, Analytics? analytics)
    {
        using var child = Start(Python, arguments, analytics);
        cancelRequested = false;
        LastFailureAdjusted = false;
        active = child;
        try
        {
            var discard = child.StandardError.BaseStream.CopyToAsync(Stream.Null);
            JsonElement result = default;
            string? failure = null;
            bool credentialPromptCancelled = false;
            while (await child.StandardOutput.ReadLineAsync() is { } line)
            {
                if (line.Length > 2_000_000)
                    throw new InvalidOperationException("The helper returned an oversized response.");
                using var doc = JsonDocument.Parse(line);
                var item = doc.RootElement;
                switch (item.Text("type"))
                {
                    case "prompt":
                        if (item.TryGetProperty("parts", out var promptParts))
                            EngineMessage.Register(item.Text("message"), promptParts);
                        var answer = await prompt(item);
                        if (answer is null && item.Text("message") is
                            ("Apple ID session credentials: " or "Apple ID credentials: " or "Apple ID session: "))
                            credentialPromptCancelled = true;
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
                        var original = item.Text("message", "The operation failed.");
                        failure = original
                            .Replace("this Mac", "this PC").Replace("Mac signing identity", "original signing identity")
                            .Replace("Mac's date, macOS trust settings", "PC's date, Windows trust settings")
                            .Replace("Keychain", "Windows credential store");
                        LastFailureAdjusted = failure != original;
                        if (item.TryGetProperty("parts", out var failureParts))
                            EngineMessage.Register(failure, failureParts);
                        break;
                    default:
                        observe(item);
                        break;
                }
            }
            await child.WaitForExitAsync();
            await discard;
            if (cancelRequested)
                throw new CancelledException("Cancelled. Certificate requests may require reconciliation; check the device and signing state before retrying.");
            if (credentialPromptCancelled && child.ExitCode != 0 &&
                result.ValueKind != JsonValueKind.Object &&
                (failure?.StartsWith("Installation cancelled.", StringComparison.Ordinal) == true
                 || failure?.StartsWith("Operation cancelled", StringComparison.Ordinal) == true))
                throw new CredentialPromptCancelledException();
            if (result.ValueKind != JsonValueKind.Object ||
                (child.ExitCode != 0 && (failure is not null || result.Text("signing_setup") != "incomplete"
                    || result.Text("installed_bundle").Length == 0)))
                throw new InvalidOperationException(failure ?? "The Zag Loader operation did not complete.");
            return result;
        }
        finally
        {
            active = null;
            if (!child.HasExited)
                child.Kill(entireProcessTree: true);
        }
    }
}
