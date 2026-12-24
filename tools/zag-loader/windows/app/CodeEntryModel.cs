namespace ZagLoader;

/// <summary>
/// Six-digit code editing, mirroring macOS RefractionCodeEdit (ZagLoaderApp.swift):
/// typed or pasted digits replace cells from the focused cell (a complete
/// six-digit paste always fills from the first cell), Backspace on an empty
/// cell clears and focuses the previous one, and only six ASCII digits are valid.
/// Pure logic with no UI or storage, so it never retains or reports a code.
/// </summary>
internal static class CodeEntryModel
{
    internal const int Length = 6;

    internal static string[] Empty() => Enumerable.Repeat("", Length).ToArray();

    /// <summary>Returns the new digits and focus, or null when the input is not digits only.</summary>
    internal static (string[] Digits, int Focus)? Insert(string raw, string[] digits, int index)
    {
        if (digits.Length != Length || index < 0 || index >= Length) return null;
        var clean = new string(raw.Where(c => !char.IsWhiteSpace(c) && c != '-').ToArray());
        if (clean.Length is 0 or > Length || !clean.All(char.IsAsciiDigit)) return null;
        int start = clean.Length == Length ? 0 : index;
        if (start + clean.Length > Length) return null;
        var values = (string[])digits.Clone();
        for (int offset = 0; offset < clean.Length; offset++) values[start + offset] = clean[offset].ToString();
        return (values, Math.Min(Length - 1, start + clean.Length));
    }

    internal static (string[] Digits, int Focus)? Erase(string[] digits, int index, bool backward)
    {
        if (digits.Length != Length || index < 0 || index >= Length) return null;
        var values = (string[])digits.Clone();
        int target = backward && values[index].Length == 0 ? Math.Max(0, index - 1) : index;
        values[target] = "";
        return (values, target);
    }

    internal static bool Valid(string[] digits) =>
        digits.Length == Length && digits.All(d => d.Length == 1 && char.IsAsciiDigit(d[0]));
}

/// <summary>
/// Lets one completed entry reach the helper exactly once, whether it comes from
/// automatic submission, Enter or the Verify button. A dialog shows one entry;
/// a new prompt (for example after an incorrect code) uses a new gate.
/// </summary>
internal sealed class SubmissionGate
{
    private int used;
    internal bool TryEnter() => Interlocked.Exchange(ref used, 1) == 0;
    internal bool Used => Volatile.Read(ref used) == 1;
}
