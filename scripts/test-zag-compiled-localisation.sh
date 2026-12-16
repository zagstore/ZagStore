#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

BUNDLE="$WORK/ZagLanguageFixture.bundle"

mkdir -p "$BUNDLE/Contents/Resources"

cat > "$BUNDLE/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN"
"http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key>
    <string>app.zagstore.localisation-tests</string>
    <key>CFBundlePackageType</key>
    <string>BNDL</string>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
</dict>
</plist>
PLIST

xcrun xcstringstool compile \
    --output-directory "$BUNDLE/Contents/Resources" \
    "$ROOT/Feather/Resources/Localizable.xcstrings"

cat > "$WORK/Tests.swift" <<'SWIFT'
import Foundation

@main
struct Tests {
    static func main() {
        let bundle = Bundle(
            path: CommandLine.arguments[1]
        )!

        func check(
            _ key: String,
            _ language: ZagAppLanguage,
            _ expected: String
        ) {
            let actual = ZagAppLanguage.localized(
                key,
                language: language,
                bundle: bundle
            )

            precondition(
                actual == expected,
                "\(language.rawValue): \(key): \(actual)"
            )

            print(
                "PASS: \(language.rawValue) — \(key): \(actual)"
            )
        }

        check("Language", .bulgarian, "Език")
        check("Language", .korean, "언어")
        check("Today", .bulgarian, "Днес")
        check("Games", .bulgarian, "Игри")
        check("Apps", .bulgarian, "Приложения")
        check("External VPN", .bulgarian, "Външен VPN")

        check(
            "Status Dot Colour",
            .englishUK,
            "Status Dot Colour"
        )

        check(
            "Status Dot Colour",
            .englishUS,
            "Status Dot Color"
        )

        let fallback = ZagAppLanguage.localized(
            "__missing_localisation_test__",
            fallback: "English fallback",
            language: .korean,
            bundle: bundle
        )

        precondition(fallback == "English fallback")

        print("PASS: Missing translation fallback")
        print("SUCCESS: Compiled localisation tests passed")
    }
}
SWIFT

xcrun swiftc -parse-as-library "$(cd "$(dirname "$0")/.." && pwd)/Feather/Utilities/ZagPersonalTranslations.swift" \
    "$ROOT/Feather/Utilities/ZagAppLanguage.swift" \
    "$ROOT/Feather/Utilities/ZagLanguageRegistry.swift" \
    "$ROOT/Feather/Utilities/ZagTranslationManifest.swift" \
    "$ROOT/Feather/Utilities/ZagUpdateTrustStore.swift" \
    "$WORK/Tests.swift" \
    -o "$WORK/tests"

"$WORK/tests" "$BUNDLE"
