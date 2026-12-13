#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

cat > "$WORK/Tests.swift" <<'SWIFT'
import Foundation

@main
struct Tests {

    static func main() {
        typealias Language = ZagAppLanguage

        let suite = "ZagLanguageTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!

        defer {
            defaults.removePersistentDomain(forName: suite)
        }

        precondition(
            Language.preference(defaults: defaults) == .englishUK
        )
        print("PASS: English UK is the default")

        Language.select(.system, defaults: defaults)

        precondition(
            Language.preference(defaults: defaults) == .system
        )
        print("PASS: System language preference persists")

        defaults.set(
            "invalid-language",
            forKey: Language.preferenceKey
        )

        precondition(
            Language.preference(defaults: defaults) == .englishUK
        )
        print("PASS: Invalid stored preferences recover safely")

        Language.select(.korean, defaults: defaults)

        precondition(
            Language.preference(defaults: defaults) == .englishUK
        )
        print("PASS: Incomplete languages are not exposed")

        let enabled: [Language] = [
            .englishUK, .englishUS, .bulgarian,
            .german, .korean, .simplifiedChinese,
            .arabic
        ]

        func resolve(_ identifiers: [String]) -> Language {
            Language.resolve(
                .system,
                preferredLanguages: identifiers,
                enabled: enabled
            )
        }

        precondition(resolve(["ko-KR"]) == .korean)
        print("PASS: Korean regional language detection")

        precondition(resolve(["bg-BG"]) == .bulgarian)
        print("PASS: Bulgarian regional language detection")

        precondition(resolve(["en_US"]) == .englishUS)
        precondition(resolve(["en-GB"]) == .englishUK)
        print("PASS: British and American English distinguished")

        precondition(resolve(["de-DE"]) == .german)
        print("PASS: German regional language detection")

        precondition(resolve(["ja-JP", "ko-KR"]) == .korean)
        print("PASS: Preferred language ordering respected")

        precondition(resolve(["ja-JP"]) == .englishUK)
        print("PASS: Unsupported language falls back to English UK")

        precondition(resolve(["zh-Hans-CN"]) == .simplifiedChinese)
        precondition(resolve(["zh-CN"]) == .simplifiedChinese)
        precondition(resolve(["zh-Hant-TW"]) == .englishUK)
        precondition(resolve(["zh-TW"]) == .englishUK)
        print("PASS: Simplified and Traditional Chinese distinguished")

        precondition(
            Language.resolve(
                .bulgarian,
                preferredLanguages: ["en-US"],
                enabled: enabled
            ) == .bulgarian
        )
        print("PASS: Manual override takes precedence")

        precondition(Language.arabic.isRightToLeft)
        precondition(!Language.englishUK.isRightToLeft)
        print("PASS: Right-to-left language metadata")

        precondition(
            Language.englishUK.resourceIdentifiers ==
                ["en-GB", "en_GB", "en"]
        )
        print("PASS: British English resource fallback order")

        precondition(
            Language.korean.nativeName == "한국어"
        )
        precondition(
            Language.bulgarian.nativeName == "Български"
        )
        print("PASS: Native language names")

        precondition(
            Language.localized(
                "__nonexistent_zag_key__",
                fallback: "English fallback",
                language: .korean
            ) == "English fallback"
        )
        print("PASS: Missing translation falls back safely")

        print("SUCCESS: Zag Store language foundation tests passed")
    }
}
SWIFT

xcrun swiftc -parse-as-library "$(cd "$(dirname "$0")/.." && pwd)/Feather/Utilities/ZagPersonalTranslations.swift" \
    "$ROOT/Feather/Utilities/ZagAppLanguage.swift" \
    "$WORK/Tests.swift" \
    -o "$WORK/tests"

"$WORK/tests"
