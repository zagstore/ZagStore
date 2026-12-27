import Foundation

/// The engine's sanitised authentication timeline (desktop.py auth_timeline)
/// and its bounded local history (auth_history.py), rendered for Copy
/// Diagnostics. The same rules as windows/app/AuthTimeline.cs: every field is
/// checked again here, and an event with any unknown or malformed field is
/// dropped whole. Passwords, codes, tokens, Anisette data and response bodies
/// never reach the timeline, and nothing else is shown.
enum DesktopAuthHistory {
    static let limit = 5000
    static let historyLines = 200
    static let historyBytes = 1024 * 1024

    /// ~/Library/Application Support/Zag Loader/Diagnostics/auth-history.jsonl
    static var fileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Zag Loader/Diagnostics", isDirectory: true)
            .appendingPathComponent("auth-history.jsonl")
    }

    static let facts = ["state", "status", "requests", "code", "srp_fields", "complete", "saved", "trimmed", "uppercase",
                        "inner_space", "ascii", "operation", "status_fields", "response_fields", "trace", "message",
                        "eligible", "reason", "provenance", "legacy", "age_days", "provisioned_by", "schema",
                        "delay", "retry_after", "outcome", "trigger", "condition", "hsc", "stage", "keychain"]
    static let stages: Set<String> = [
        "anisette preflight", "Apple sign-in or verification", "Apple developer session",
        "development certificate inventory", "Apple certificate submission or issuance lookup",
        "Apple certificate replacement inventory", "Apple certificate revocation",
        "Apple replacement certificate issuance", "Apple device registration", "Apple App ID inventory",
        "Apple app identifier registration", "Apple Personal Team profile",
    ]

    private static func matches(_ value: String, _ pattern: String) -> Bool {
        value.range(of: pattern, options: .regularExpression) != nil
    }

    /// Apple's message as the engine sanitised it, checked again.
    static func safeMessage(_ value: String) -> Bool {
        (1...300).contains(value.count) && !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
            && !value.contains("@") && !value.contains("://") && !matches(value, "[0-9]{6,}")
    }

    private static func integer(_ value: Any) -> Int64? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let double = number.doubleValue
        guard double == double.rounded(), abs(double) < 1e15 else { return nil }
        return number.int64Value
    }

    private static func boolean(_ value: Any) -> Bool? {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }

    private static func shown(_ name: String, _ value: Any) -> String? {
        let text = value as? String
        switch name {
        case "state": return ["found", "missing"].contains(text ?? "") ? text : nil
        case "status", "requests", "code", "srp_fields":
            guard let n = integer(value), abs(n) < 1_000_000_000 else { return nil }
            return String(n)
        case "reason": return ["saved_device", "new_device", "no_native"].contains(text ?? "") ? text : nil
        case "trigger": return ["apple_code", "resync_required"].contains(text ?? "") ? text : nil
        case "condition": return text == "resync_required" ? text : nil
        case "hsc": return integer(value) == 434 ? "434" : nil
        case "provenance": return ["known", "unknown"].contains(text ?? "") ? text : nil
        case "legacy": return text == "inaccessible" ? text : nil
        case "schema": return ["windows-transport-2", "unknown"].contains(text ?? "") ? text : nil
        case "provisioned_by": return text.flatMap { matches($0, "^(?:[0-9a-f]{7,12}|unknown)$") ? $0 : nil }
        case "delay":
            guard let n = integer(value), (1...120).contains(n) else { return nil }
            return String(n)
        case "retry_after": return ["absent", "invalid", "seconds", "date"].contains(text ?? "") ? text : nil
        case "outcome":
            return ["signed_in", "verification_requested", "service_unavailable", "failed", "succeeded"].contains(text ?? "") ? text : nil
        case "age_days":
            guard let n = integer(value), (0...100_000).contains(n) else { return nil }
            return String(n)
        case "complete", "saved", "trimmed", "uppercase", "inner_space", "ascii", "eligible":
            return boolean(value).map { $0 ? "true" : "false" }
        case "trace": return text.flatMap { (1...4000).contains($0.count) && matches($0, "^[A-Za-z0-9 ()>,./+:-]+$") ? $0 : nil }
        case "operation": return text.flatMap { matches($0, "^[a-z][a-z0-9-]{0,39}$") ? $0 : nil }
        case "status_fields", "response_fields":
            return text.flatMap { matches($0, "^(?:(?:[A-Za-z0-9_?-]{1,40}:[a-z]{3,8})(?: [A-Za-z0-9_?-]{1,40}:[a-z]{3,8}){0,31}|none)$") ? $0 : nil }
        case "message": return text.flatMap { safeMessage($0) ? "\u{201C}" + $0 + "\u{201D}" : nil }
        case "stage": return text.flatMap { stages.contains($0) ? "\u{201C}" + $0 + "\u{201D}" : nil }
        case "keychain": return ["permission_required", "locked", "granted", "denied", "cancelled", "missing", "removed", "still_present", "failed", "migrated", "legacy_protected", "legacy_untouched"].contains(text ?? "") ? text : nil
        default: return nil
        }
    }

    /// One validated timeline line, or nil. With `history`, the `at` time and
    /// the `run` tag that auth_history.py adds are also accepted and shown.
    static func line(_ object: [String: Any], history: Bool = false) -> String? {
        guard object["type"] as? String == "auth_timeline",
              let phase = object["phase"] as? String, matches(phase, "^[a-z_]{1,40}$"),
              let t = object["t"].flatMap(integer), (0...86_400_000).contains(t) else { return nil }
        let fixed: Set<String> = history ? ["type", "phase", "t", "at", "run"] : ["type", "phase", "t"]
        guard object.keys.allSatisfy({ fixed.contains($0) || facts.contains($0) }) else { return nil }
        var prefix = ""
        if history {
            guard let at = object["at"] as? String, matches(at, "^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$"),
                  let run = object["run"] as? String, matches(run, "^[0-9a-f]{8}$") else { return nil }
            prefix = "\(at) [\(run)] "
        }
        var line = "\(prefix)+\(t) ms \(phase)"
        for name in facts {
            guard let value = object[name] else { continue }
            guard let text = shown(name, value) else { return nil }
            line += " \(name)=\(text)"
        }
        return line
    }

    /// The newest validated history lines, oldest first.
    static func historyText(at url: URL = fileURL) -> String {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attributes[.size] as? Int, size <= historyBytes,
              let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .utf8) else { return "" }
        let lines = text.split(separator: "\n").compactMap { raw -> String? in
            guard raw.utf8.count <= 6000, let item = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any] else { return nil }
            return line(item, history: true)
        }
        return lines.suffix(historyLines).joined(separator: "\n")
    }
}
