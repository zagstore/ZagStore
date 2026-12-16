#!/bin/bash
# Acceptance tests for dynamic over-the-air languages (local fixtures, no network).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
APP="$WORK/Test.app/Contents"
mkdir -p "$APP/MacOS" "$APP/Resources"
cp "$ROOT"/Feather/Resources/TranslationDefaults/*.json "$APP/Resources/"
cat > "$APP/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>app.zagstore.dynamic-language-tests</string><key>CFBundleExecutable</key><string>tests</string><key>CFBundlePackageType</key><string>APPL</string></dict></plist>
PLIST
U="$ROOT/Feather/Utilities"
xcrun swiftc -parse-as-library "$U/ZagPersonalTranslations.swift" "$U/ZagAppLanguage.swift" "$U/ZagLanguageRegistry.swift" \
    "$U/ZagTranslationManifest.swift" "$U/ZagUpdateTrustStore.swift" "$ROOT/scripts/ZagDynamicLanguageTests.swift" -o "$APP/MacOS/tests"
"$APP/MacOS/tests"
