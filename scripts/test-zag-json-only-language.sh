#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
APP="$WORK/Test.app/Contents"
mkdir -p "$APP/MacOS" "$APP/Resources"
cp "$ROOT"/Feather/Resources/TranslationDefaults/*.json "$APP/Resources/"
cat > "$APP/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>app.zagstore.json-language-tests</string><key>CFBundleExecutable</key><string>tests</string><key>CFBundlePackageType</key><string>APPL</string></dict></plist>
PLIST
xcrun swiftc -parse-as-library "$ROOT/Feather/Utilities/ZagPersonalTranslations.swift" "$ROOT/Feather/Utilities/ZagAppLanguage.swift" "$ROOT/Feather/Utilities/ZagLanguageRegistry.swift" "$ROOT/Feather/Utilities/ZagTranslationManifest.swift" "$ROOT/Feather/Utilities/ZagUpdateTrustStore.swift" "$ROOT/scripts/ZagJSONOnlyLanguageTests.swift" -o "$APP/MacOS/tests"
"$APP/MacOS/tests"
