using System.IO;
using System.Net.Http;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace ZagLoader;

internal sealed class Analytics : IDisposable
{
    private const string Prefix = "ZAG_LOADER_ANALYTICS_";
    private static readonly Uri Endpoint = new("https://zagstore.app/wp-json/zag-analytics/v1/loader");
    private readonly HttpClient http;
    private readonly string queue;
    private CancellationTokenSource? consent;
    private string? client;
    private bool flushing;

    // The handler parameter lets the platform-neutral tests observe every request.
    internal Analytics(string userDirectory, HttpMessageHandler? handler = null)
    {
        queue = Path.Combine(userDirectory, "Analytics-v1");
        http = new(handler ?? new HttpClientHandler
        {
            AllowAutoRedirect = false, UseCookies = false, UseDefaultCredentials = false
        }) { Timeout = TimeSpan.FromSeconds(10) };
    }

    // Consent is a recorded "allowed" or "declined" decision, as on macOS.
    // Anything else, including installations from before 1.2.1 (6) that only
    // stored a client identifier, means no decision: nothing is queued or sent.
    internal static string? NormaliseConsent(string? decision) =>
        decision is "allowed" or "declined" ? decision : null;

    internal static string? ConsentedClient(string? decision, string? clientId) =>
        NormaliseConsent(decision) == "allowed" && clientId is not null &&
        Regex.IsMatch(clientId, @"\A[a-f0-9]{32}\z") ? clientId : null;

    internal void Configure(string? clientId)
    {
        consent?.Cancel();
        consent?.Dispose();
        consent = null;
        client = clientId;
        try
        {
            if (clientId is not null)
            {
                Directory.CreateDirectory(queue);
                consent = new();
            }
            else if (Directory.Exists(queue))
                foreach (var item in Directory.EnumerateFiles(queue, "*.json"))
                    File.Delete(item);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
    }

    internal static void ClearEnvironment(IDictionary<string, string?> environment)
    {
        foreach (string key in environment.Keys.Where(key => key.StartsWith(Prefix, StringComparison.OrdinalIgnoreCase)).ToArray())
            environment.Remove(key);
    }

    internal void AddEnvironment(IDictionary<string, string?> environment)
    {
        if (client is null || consent is null)
            return;
        environment[Prefix + "QUEUE"] = queue;
        environment[Prefix + "CLIENT"] = client;
        environment[Prefix + "VERSION"] = "1.2.1";
        environment[Prefix + "BUILD"] = "6";
        environment[Prefix + "ARCH"] = "x86_64";
        // The shared queue uses the macOS field as part of its original schema.
        // The Windows sender fills platform and OS version from this application.
        environment[Prefix + "MACOS"] = "";
    }

    internal bool QueueMilestone(string eventName)
    {
        if (client is null || consent is null || eventName is not ("loader_first_launch" or "loader_installed"))
            return false;
        try
        {
            var file = Path.Combine(queue, eventName + ".json");
            if (!File.Exists(file))
                File.WriteAllText(file, JsonSerializer.Serialize(new
                {
                    @event = eventName, client_id = client, operation_id = client, store_version = ""
                }));
            return true;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { return false; }
    }

    internal async Task FlushAsync()
    {
        if (client is not { } id || consent is not { } approved || flushing)
            return;
        var token = approved.Token;
        flushing = true;
        try
        {
            foreach (var file in Directory.EnumerateFiles(queue, "*.json").Order().Take(10))
            {
                token.ThrowIfCancellationRequested();
                if (File.GetAttributes(file).HasFlag(FileAttributes.ReparsePoint) || new FileInfo(file).Length > 2048)
                    continue;
                string? body = null;
                try
                {
                    using var doc = JsonDocument.Parse(await File.ReadAllTextAsync(file, token));
                    body = Sanitise(doc.RootElement, id);
                }
                catch (JsonException) { }
                if (body is null)
                {
                    File.Delete(file);
                    continue;
                }
                using var content = new StringContent(body, Encoding.UTF8, "application/json");
                using var response = await http.PostAsync(Endpoint, content, token);
                if (!response.IsSuccessStatusCode)
                    return;
                File.Delete(file);
            }
        }
        catch (Exception error) when (error is OperationCanceledException or HttpRequestException or
                                       IOException or UnauthorizedAccessException) { }
        finally { flushing = false; }
    }

    internal static string? Sanitise(JsonElement row, string clientId)
    {
        var eventName = row.Text("event");
        var operation = row.Text("operation_id");
        var store = row.Text("store_version");
        if (eventName is not ("loader_first_launch" or "loader_installed" or "ipa_download" or "ipa_installed")
            || row.Text("client_id") != clientId || !Regex.IsMatch(clientId, @"\A[a-f0-9]{32}\z")
            || !Regex.IsMatch(operation, @"\A[a-f0-9]{32}\z")
            || !Regex.IsMatch(store, @"\A(?:[0-9]{1,9}(?:\.[0-9]{1,9}){0,3})?\z"))
            return null;
        return JsonSerializer.Serialize(new
        {
            @event = eventName, client_id = clientId, operation_id = operation,
            signing_method = eventName.StartsWith("ipa_", StringComparison.Ordinal) ? "free_apple_id" : "unknown",
            loader_version = "1.2.1", loader_build = "6", store_version = store,
            macos_version = "", architecture = "x86_64", platform = "windows",
            windows_version = Environment.OSVersion.Version.ToString()
        });
    }

    public void Dispose()
    {
        consent?.Cancel();
        consent?.Dispose();
        http.Dispose();
    }
}
