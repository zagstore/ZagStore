using System.Threading;
using System.IO;
using System.Text;
using System.Text.Json;

namespace ZagLoader;

/// desktop.json holds the remembered Apple IDs. It is never silently replaced:
/// a file that exists but cannot be used is kept under a new name before
/// anything is saved, and a file that cannot be opened at all blocks saving
/// for the session. Saves are atomic (write a new file, then replace).
internal static class PreferencesFile
{
    internal const int Limit = 64 * 1024;

    // Translation-catalogue keys (Localizations/*.lproj).
    internal const string UnreadableMessage =
        "Zag Loader could not read its saved settings, so it started with defaults. " +
        "The unreadable settings file is kept in the Zag Loader folder and is not overwritten.";
    internal const string UnavailableMessage =
        "Zag Loader could not open its saved settings, so it started with defaults. " +
        "Settings are not saved until Zag Loader is restarted, so the existing file is not overwritten.";

    /// Missing: first launch. Loaded: usable. Unreadable: exists but is
    /// oversized or not valid settings (kept aside on the next save).
    /// Unavailable: exists but could not be opened (saving is blocked).
    internal enum State { Missing, Loaded, Unreadable, Unavailable }

    internal static (State State, T? Value) Read<T>(string path, Func<T, bool> usable) where T : class
    {
        for (int attempt = 0; ; attempt++)
        {
            try
            {
                var info = new FileInfo(path);
                if (!info.Exists) return (State.Missing, null);
                if (info.Length > Limit) return (State.Unreadable, null);
                var value = JsonSerializer.Deserialize<T>(File.ReadAllText(path));
                return value is not null && usable(value) ? (State.Loaded, value) : (State.Unreadable, null);
            }
            catch (Exception error) when (error is JsonException or NotSupportedException or DecoderFallbackException)
            {
                return (State.Unreadable, null);
            }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException)
            {
                // For example a file briefly locked by antivirus software.
                if (attempt >= 2) return (State.Unavailable, null);
                Thread.Sleep(150);
            }
        }
    }

    /// Moves an unreadable file to desktop.unreadable-<time>.json without
    /// replacing any earlier one. Returns the kept path, or null if the file
    /// is gone.
    internal static string? SetAside(string path, DateTimeOffset now)
    {
        if (!File.Exists(path)) return null;
        var directory = Path.GetDirectoryName(path)!;
        var stem = Path.GetFileNameWithoutExtension(path);
        for (int i = 0; i < 100; i++)
        {
            var kept = Path.Combine(directory, $"{stem}.unreadable-{now:yyyyMMdd-HHmmss}{(i == 0 ? "" : "-" + i)}.json");
            if (File.Exists(kept)) continue;
            File.Move(path, kept, overwrite: false);
            return kept;
        }
        throw new IOException("The unreadable settings file could not be kept.");
    }

    internal static void WriteAtomic(string path, string contents)
    {
        var directory = Path.GetDirectoryName(path)!;
        Directory.CreateDirectory(directory);
        var temp = Path.Combine(directory, Guid.NewGuid().ToString("N") + ".tmp");
        try
        {
            using (var stream = new FileStream(temp, FileMode.CreateNew, FileAccess.Write, FileShare.None))
            {
                stream.Write(new UTF8Encoding(false).GetBytes(contents));
                stream.Flush(true);
            }
            File.Move(temp, path, overwrite: true);
        }
        finally { File.Delete(temp); }
    }
}
