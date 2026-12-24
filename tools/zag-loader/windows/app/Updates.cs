using System.Diagnostics;
using System.IO;
using System.IO.Compression;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;

namespace ZagLoader;

/// Automatic updates with the macOS Sparkle experience as the reference:
/// cold-launch check, update sheet with release notes, verified download,
/// "Install and Relaunch". The feed, signatures, rollback history and package
/// digests are verified by windows_update.py; this side re-hashes the package
/// on a locked handle immediately before it is used.
public sealed partial class MainWindow
{
    private enum UpdateState { Unavailable, Unchecked, Checking, Current, Available, NoCompatible, Failed }

    private UpdateState updateState = UpdateState.Unavailable;
    private TextBlock? updateButtonLabel;
    private ContentControl? updateStatusMark;
    private FrameworkElement UpdateStatusGlyph() => updateState switch
    {
        UpdateState.Current => Refraction.Symbol("checkcircle",15,"Live"),
        UpdateState.Failed => Refraction.Symbol("alert",15,"Attention"),
        UpdateState.Available => Refraction.Symbol("alert",15,"Blue"),
        UpdateState.Unavailable or UpdateState.NoCompatible => Refraction.Symbol("info",15,"Muted"),
        _ => Refraction.Symbol("refresh",15,"Muted")
    };
    private bool updateRehearsal;

    private static string UpdateText(UpdateState state) => state switch
    {
        UpdateState.Unavailable => "Update checks coming soon.",
        UpdateState.Unchecked => "Check for Zag Loader updates.",
        UpdateState.Checking => "Checking for updates…",
        UpdateState.Current => "Up-to-date.",
        UpdateState.Available => "Update available.",
        UpdateState.NoCompatible => "No compatible update found.",
        _ => "Unable to check for updates."
    };

    private static Version CurrentVersion => typeof(MainWindow).Assembly.GetName().Version
        ?? throw new InvalidOperationException("Could not read the installed version.");

    private static string VersionLabel(string version, int build) => $"{version} ({build})";

    private void ShowUpdateState(UpdateState state)
    {
        updateState = state;
        if (updateStatus is not null)
            updateStatus.Text = T(UpdateText(state));
        if (updateButtonLabel is not null)
            updateButtonLabel.Text = "  " + T(state == UpdateState.Available ? "View Update" : "Check for Updates");
        if (updateStatusMark is not null) updateStatusMark.Content = UpdateStatusGlyph();
        UpdateLog("state " + state);
    }

    private async Task CheckUpdateCapabilityAsync()
    {
        if (StartupTestGate is { } gate) await gate;
        try
        {
            var capabilities = await Engine.UpdateCapabilitiesAsync();
            signedUpdatesEnabled = capabilities.Flag("automatic_updates");
            updateRehearsal = capabilities.Flag("rehearsal");
        }
        catch (Exception error) when (error is IOException or InvalidOperationException or JsonException or
                                       OperationCanceledException or System.ComponentModel.Win32Exception)
        {
            signedUpdatesEnabled = false;
        }
        ShowUpdateState(signedUpdatesEnabled ? UpdateState.Unchecked : UpdateState.Unavailable);
        if (updateRehearsal)
            UpdateLog("rehearsal build: isolated test feed and test key only");
        AnnounceCompletedUpdate();
        CleanUpdateLeftovers();
        if (signedUpdatesEnabled)
            _ = CheckForUpdatesAsync(automatic: true);
    }

    private Task UpdateAsync() => CheckForUpdatesAsync(automatic: false);

    private async Task CheckForUpdatesAsync(bool automatic)
    {
        if (updateState == UpdateState.Checking)
            return;
        if (!signedUpdatesEnabled)
        {
            if (!automatic)
                Question.Show(this, T("The Zag Loader update service is not configured in this build. No update check was performed."),
                    T("Desktop updates coming soon"), MessageBoxButton.OK, MessageBoxImage.Information, MessageBoxResult.OK);
            return;
        }
        ShowUpdateState(UpdateState.Checking);
        JsonElement result;
        try
        {
            result = await Engine.UpdateCheckAsync(CurrentVersion.ToString(3), CurrentVersion.Revision, Engine.InstallationMode);
        }
        catch (Exception error) when (error is IOException or InvalidOperationException or JsonException or
                                       OperationCanceledException or System.ComponentModel.Win32Exception)
        {
            result = default;
        }
        switch (result.Text("status"))
        {
            case "current":
                // Only a verified feed naming nothing newer reaches this state.
                ShowUpdateState(UpdateState.Current);
                if (!automatic)
                    Question.Show(this, string.Format(T("Zag Loader {0} is currently the newest version available."),
                        VersionLabel(CurrentVersion.ToString(3), CurrentVersion.Revision)), T("You’re up to date!"),
                        MessageBoxButton.OK, MessageBoxImage.Information, MessageBoxResult.OK);
                return;
            case "available":
                ShowUpdateState(UpdateState.Available);
                UpdateLog($"offered {result.Text("version")} ({result.Field("build").GetInt32()}) as {result.Text("kind")}");
                var offered = VersionLabel(result.Text("version"), result.Field("build").GetInt32());
                if (automatic && preferences.SkippedUpdate == offered)
                    return;
                await OfferUpdateAsync(result, offered);
                return;
            case "unsupported":
                ShowUpdateState(UpdateState.NoCompatible);
                if (!automatic)
                    Question.Show(this, T("A newer Zag Loader is available, but it needs a newer version of Windows."),
                        T("No compatible update found"), MessageBoxButton.OK, MessageBoxImage.Information, MessageBoxResult.OK);
                return;
            case "disabled":
                signedUpdatesEnabled = false;
                ShowUpdateState(UpdateState.Unavailable);
                return;
            default:
                ShowUpdateState(UpdateState.Failed);
                UpdateLog("check failed: " + result.Text("error"));
                if (!automatic)
                    Question.Show(this, T(result.Text("error") is { Length: > 0 } error ? error : "Could not reach the Zag Loader update service"),
                        T("Unable to check for updates"), MessageBoxButton.OK, MessageBoxImage.Warning, MessageBoxResult.OK);
                return;
        }
    }

    private async Task OfferUpdateAsync(JsonElement update, string offered)
    {
        var current = VersionLabel(CurrentVersion.ToString(3), CurrentVersion.Revision);
        var sheet = new UpdateDialog(this, T, current, offered, update.Text("notes"));
        sheet.ShowDialog();
        UpdateLog("choice " + sheet.Choice);
        if (sheet.Choice == "skip")
        {
            preferences.SkippedUpdate = offered;
            SavePreferences();
            return;
        }
        if (sheet.Choice != "install")
            return;
        if (busy)
        {
            status.Text = T("Finish the current operation, then install the update.");
            return;
        }
        await RunOperationAsync(async () =>
        {
            try { await DownloadAndInstallAsync(offered, current, update.Text("sha256")); }
            catch (Exception error)
            {
                // The installed copy is untouched; Check for Updates retries cleanly.
                UpdateLog("failed " + error.Message);
                throw;
            }
        });
    }

    private async Task DownloadAndInstallAsync(string offered, string current, string offeredHash)
    {
        {
            progressLabel.Text = T("Downloading update…");
            var ready = await Engine.UpdateDownloadAsync(CurrentVersion.ToString(3), CurrentVersion.Revision, Engine.InstallationMode,
                (received, total) => Dispatcher.Invoke(() =>
                {
                    progress.IsIndeterminate = false;
                    progress.Maximum = Math.Max(1, total);
                    progress.Value = Math.Min(received, total);
                    progressLabel.Text = string.Format(T("Downloading update… {0}"), $"{received * 100 / Math.Max(1, total)}%");
                }));
            if (ready.Text("status") != "ready")
                throw new InvalidOperationException(ready.Text("error") is { Length: > 0 } error ? error : "The update could not be downloaded.");
            var path = ready.Text("path");
            var hash = ready.Text("sha256");
            var kind = ready.Text("kind");
            if (!Regex.IsMatch(hash, @"\A[a-f0-9]{64}\z") || kind != (Engine.InstallationMode == "installed" ? "installer" : "portable"))
                throw new InvalidOperationException("The signed update did not verify.");
            // The download operation rechecks the signed feed. A newer or
            // repackaged release must be offered again, not installed under
            // consent for the previous version and package.
            var downloadedBuild = ready.Field("build");
            if (downloadedBuild.ValueKind != JsonValueKind.Number ||
                !downloadedBuild.TryGetInt32(out var build) ||
                VersionLabel(ready.Text("version"), build) != offered ||
                !string.Equals(hash, offeredHash, StringComparison.Ordinal))
            {
                UpdateLog("downloaded release changed since offer; fresh confirmation required");
                throw new InvalidOperationException(T("The available update changed. Check for updates again before installing."));
            }
            UpdateLog("downloaded " + offered + " " + kind);
            var confirm = new ChoiceSheet(this, T, T("Ready to Install"),
                string.Format(T("Zag Loader {0} has been downloaded and verified. Zag Loader will quit, install the update and open again."), offered),
                [(T("Install and Relaunch"), "install")]);
            var confirmed = confirm.ShowDialog() == true;
            if (!confirmed)
            {
                status.Text = T("The update was downloaded. Install it from Check for Updates when you’re ready.");
                return;
            }
            preferences.SkippedUpdate = null;
            preferences.UpdatedFrom = current;
            SavePreferences();
            if (kind == "installer")
                LaunchInstaller(path, hash);
            else
                LaunchPortableReplacement(path, hash);
            UpdateLog("relaunching for " + offered);
            busy = false;
            Application.Current.Shutdown();
        }
    }

    private static string UpdatesDirectory()
    {
        var directory = Path.Combine(UserDirectory, "Updates");
        Directory.CreateDirectory(directory);
        foreach (var path in new[] { UserDirectory, directory })
            if (File.GetAttributes(path).HasFlag(FileAttributes.ReparsePoint))
                throw new InvalidOperationException("The update folder could not be verified.");
        return directory;
    }

    /// Opens the verified file without sharing write access and checks the
    /// signed digest on that handle, so it cannot change before it is used.
    private static FileStream OpenVerified(string path, string hash)
    {
        var expected = Path.GetFullPath(UpdatesDirectory()) + Path.DirectorySeparatorChar;
        if (!Path.GetFullPath(path).StartsWith(expected, StringComparison.OrdinalIgnoreCase))
            throw new InvalidOperationException("The update was not downloaded to the update folder.");
        var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read);
        try
        {
            if (!SHA256.HashData(stream).SequenceEqual(Convert.FromHexString(hash)))
                throw new InvalidOperationException("The downloaded update differs from the signed release.");
            stream.Position = 0;
            return stream;
        }
        catch
        {
            stream.Dispose();
            throw;
        }
    }

    private void LaunchInstaller(string path, string hash)
    {
        var updates = UpdatesDirectory();
        var staged = Path.Combine(updates, Guid.NewGuid().ToString("N") + ".exe");
        try
        {
            using (var source = OpenVerified(path, hash))
            using (var target = new FileStream(staged, FileMode.CreateNew, FileAccess.Write, FileShare.None))
                source.CopyTo(target);
            using var locked = new FileStream(staged, FileMode.Open, FileAccess.Read, FileShare.Read);
            if (!SHA256.HashData(locked).SequenceEqual(Convert.FromHexString(hash)))
                throw new InvalidOperationException("The signed update changed before installation.");
            // Silent, same folder, same per-user scope. The installer closes this
            // app through Restart Manager and opens the new version itself.
            var start = new ProcessStartInfo(staged) { UseShellExecute = false, WorkingDirectory = updates };
            foreach (var argument in new[] { "/VERYSILENT", "/SUPPRESSMSGBOXES", "/NORESTART", "/CLOSEAPPLICATIONS",
                         "/ZAGRELAUNCH=1", "/DIR=" + Path.TrimEndingDirectorySeparator(Engine.Root),
                         "/LOG=" + Path.Combine(updates, "install.log") })
                start.ArgumentList.Add(argument);
            using var process = Process.Start(start) ?? throw new InvalidOperationException("Could not start the installer.");
            UpdateLog("verified installer started; installer log: Updates\\install.log");
        }
        catch
        {
            File.Delete(staged);
            throw;
        }
    }

    private sealed record PortableUpdate(string Root, string Stage, string Previous);

    private static string PortablePendingPath => Path.Combine(UserDirectory, "Updates", "portable-update.json");

    /// A portable copy is replaced by the verified portable package in place.
    /// It never runs the installer, so it never becomes an installed copy.
    private void LaunchPortableReplacement(string path, string hash)
    {
        var root = Path.TrimEndingDirectorySeparator(Path.GetFullPath(Engine.Root));
        if (root.IndexOfAny(['%', '!', '^', '"', '\r', '\n']) >= 0 || Path.GetDirectoryName(root) is null)
            throw new InvalidOperationException(T("This folder’s name prevents an automatic update. Move Zag Loader to a folder without {0} or quotation marks, then check again.").Replace("{0}", "% ! ^"));
        var tag = Convert.ToHexString(RandomNumberGenerator.GetBytes(4)).ToLowerInvariant();
        var stage = root + ".update-" + tag;
        var previous = root + ".previous-" + tag;
        try
        {
            using (var stream = OpenVerified(path, hash))
            using (var archive = new ZipArchive(stream, ZipArchiveMode.Read))
            {
                var prefix = Path.GetFullPath(stage) + Path.DirectorySeparatorChar;
                Directory.CreateDirectory(stage);
                long total = 0;
                foreach (var entry in archive.Entries)
                {
                    var destination = Path.GetFullPath(Path.Combine(stage, entry.FullName.Replace('\\', '/')));
                    if (!destination.StartsWith(prefix, StringComparison.OrdinalIgnoreCase) || entry.FullName.Contains(':'))
                        throw new InvalidOperationException("The update package contains an unsafe path.");
                    total += entry.Length;
                    if (total > 2L * 1024 * 1024 * 1024 || archive.Entries.Count > 20000)
                        throw new InvalidOperationException("The update package is too large.");
                    if (string.IsNullOrEmpty(entry.Name))
                    {
                        Directory.CreateDirectory(destination);
                        continue;
                    }
                    Directory.CreateDirectory(Path.GetDirectoryName(destination)!);
                    entry.ExtractToFile(destination, overwrite: false);
                }
            }
            if (!File.Exists(Path.Combine(stage, "ZagLoader.exe"))
                || !File.Exists(Path.Combine(stage, "tools", "zag-loader", "windows_update.py"))
                || File.Exists(Path.Combine(stage, "unins000.exe")))
                throw new InvalidOperationException("The update is not a portable Zag Loader package.");
            File.WriteAllText(PortablePendingPath, JsonSerializer.Serialize(new PortableUpdate(root, stage, previous)));
            // cmd.exe is part of every Windows version. The script waits until this
            // process has released its folder, swaps the folders, restores the old
            // one on any failure and opens whichever copy is in place.
            var script = Path.Combine(UpdatesDirectory(), "apply-portable-" + tag + ".cmd");
            File.WriteAllText(script, string.Join("\r\n",
                "@echo off", "setlocal DisableDelayedExpansion",
                $"set \"APP={root}\"", $"set \"NEW={stage}\"", $"set \"OLD={previous}\"", "set /a TRIES=0",
                ":wait", "ping -n 2 127.0.0.1 >nul",
                "move \"%APP%\" \"%OLD%\" >nul 2>&1 && goto swap",
                "set /a TRIES+=1", "if %TRIES% lss 90 goto wait",
                "rd /s /q \"%NEW%\"", "start \"\" \"%APP%\\ZagLoader.exe\"", "goto end",
                ":swap", "move \"%NEW%\" \"%APP%\" >nul 2>&1 && goto done",
                "move \"%OLD%\" \"%APP%\" >nul 2>&1", "rd /s /q \"%NEW%\"",
                "start \"\" \"%APP%\\ZagLoader.exe\"", "goto end",
                ":done", "start \"\" \"%APP%\\ZagLoader.exe\"", "rd /s /q \"%OLD%\"",
                ":end", "(goto) 2>nul & del \"%~f0\"", ""), new UTF8Encoding(false));
            var start = new ProcessStartInfo(Path.Combine(Environment.SystemDirectory, "cmd.exe"))
            {
                UseShellExecute = false, CreateNoWindow = true, WorkingDirectory = UpdatesDirectory()
            };
            foreach (var argument in new[] { "/d", "/c", script })
                start.ArgumentList.Add(argument);
            using var process = Process.Start(start) ?? throw new InvalidOperationException("Could not start the update.");
            UpdateLog("verified portable package extracted; folder swap started");
        }
        catch
        {
            try { if (Directory.Exists(stage)) Directory.Delete(stage, recursive: true); } catch (IOException) { }
            File.Delete(PortablePendingPath);
            throw;
        }
    }

    /// Removes only what an earlier update of this copy left behind.
    private void CleanUpdateLeftovers()
    {
        try
        {
            if (File.Exists(PortablePendingPath))
            {
                var pending = JsonSerializer.Deserialize<PortableUpdate>(File.ReadAllText(PortablePendingPath));
                var root = Path.TrimEndingDirectorySeparator(Path.GetFullPath(Engine.Root));
                if (pending is not null && string.Equals(pending.Root, root, StringComparison.OrdinalIgnoreCase))
                    foreach (var leftover in new[] { pending.Stage, pending.Previous })
                        if (Regex.IsMatch(leftover, @"\.(update|previous)-[0-9a-f]{8}\z")
                            && leftover.StartsWith(root + ".", StringComparison.OrdinalIgnoreCase) && Directory.Exists(leftover))
                            Directory.Delete(leftover, recursive: true);
                File.Delete(PortablePendingPath);
            }
            var updates = Path.Combine(UserDirectory, "Updates");
            if (Directory.Exists(updates))
                foreach (var file in Directory.EnumerateFiles(updates))
                    if (Regex.IsMatch(Path.GetFileName(file), @"\A[0-9a-f]{32,64}\.(exe|zip)(\.part)?\z"))
                        File.Delete(file);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or JsonException) { }
    }

    private void AnnounceCompletedUpdate()
    {
        var running = VersionLabel(CurrentVersion.ToString(3), CurrentVersion.Revision);
        if (preferences.UpdatedFrom is { } from)
        {
            preferences.UpdatedFrom = null;
            SavePreferences();
            if (from != running)
            {
                status.Text = string.Format(T("Zag Loader was updated to {0}."), running);
                UpdateLog("updated from " + from + " to " + running);
            }
            else
            {
                status.Text = T("The update was not installed. Zag Loader is unchanged.");
                UpdateLog("update not applied; still " + running);
            }
        }
        UpdateLog("launched " + running + " " + Engine.InstallationMode);
    }

    /// Sanitised record of each update stage: versions, states and errors only.
    /// No account, device or path beyond Zag Loader's own update folder.
    private static void UpdateLog(string line)
    {
        try
        {
            var directory = Path.Combine(UserDirectory, "Updates");
            Directory.CreateDirectory(directory);
            var log = Path.Combine(directory, "update.log");
            if (File.Exists(log) && new FileInfo(log).Length > 256 * 1024)
                File.Move(log, log + ".1", overwrite: true);
            File.AppendAllText(log, DateTime.UtcNow.ToString("yyyy-MM-dd HH:mm:ss'Z' ") + Regex.Replace(line, @"[\r\n]+", " ")
                + Environment.NewLine);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
    }

}

internal sealed class UpdateDialog : FormDialog
{
    internal string Choice { get; private set; } = "later";

    internal UpdateDialog(Window owner, Func<string, string> text, string current, string available, string notes)
        : base(owner, text, text("A new version of Zag Loader is available!"))
    {
        Width = 560;
        Form.Children.Add(new TextBlock
        {
            Text = string.Format(text("Zag Loader {0} is now available. You have {1}. Would you like to install it now?"), available, current),
            TextWrapping = TextWrapping.Wrap, TextAlignment = TextAlignment.Center, Margin = new Thickness(0, 0, 0, 16)
        });
        var heading = new TextBlock { Text = text("Release Notes:"), FontSize = 15, FontWeight = FontWeights.SemiBold,
            Margin = new Thickness(0, 0, 0, 6) };
        Form.Children.Add(heading);
        // Plain text only: notes are never interpreted as markup or links.
        var body = new TextBox
        {
            Text = notes, IsReadOnly = true, TextWrapping = TextWrapping.Wrap, AcceptsReturn = true,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Height = 210, Padding = new Thickness(12, 10, 12, 10),
            Background = Refraction.Paint("Ghost"), BorderBrush = Refraction.Paint("Edge"), Foreground = owner.Foreground
        };
        AutomationProperties.SetLabeledBy(body, heading);
        Form.Children.Add(body);
        Actions("Install Update", () => { Choice = "install"; return true; }, cancel: false);
        var later = Cancel();
        later.Content = text("Remind Me Later");
        AutomationProperties.SetName(later, text("Remind Me Later"));
        Form.Children.Add(later);
        var skip = new Button { Content = text("Skip This Version"), Style = (Style)FindResource("CancelLink"),
            Margin = new Thickness(0, 10, 0, 0) };
        AutomationProperties.SetName(skip, text("Skip This Version"));
        skip.Click += (_, _) => { Choice = "skip"; DialogResult = false; };
        Form.Children.Add(skip);
    }

}
