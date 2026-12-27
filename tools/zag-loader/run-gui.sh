#!/usr/bin/env bash
set -Eeuo pipefail

if [[ "$(uname -s)" != Darwin ]]; then
    echo "Zag Loader's native graphical interface currently requires macOS." >&2
    exit 1
fi

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
SOURCE="$ROOT/tools/zag-loader/ZagLoaderApp.swift"
UPDATE_SOURCE="$ROOT/tools/zag-loader/InstallerUpdates.swift"
DEVICE_MODELS_SOURCE="$ROOT/tools/zag-loader/DesktopDeviceModels.swift"
ACCOUNT_MENU_SOURCE="$ROOT/tools/zag-loader/DesktopAccountMenu.swift"
AUTH_HISTORY_SOURCE="$ROOT/tools/zag-loader/DesktopAuthHistory.swift"
LOCALIZATION_SOURCE="$ROOT/tools/zag-loader/DesktopLocalization.swift"
CREDENTIAL_RELAY_SOURCE="$ROOT/tools/zag-loader/DesktopCredentialRelay.swift"
SPARKLE_ROOT="$HOME/Library/Caches/app.zagstore.desktop-installer-ui/sparkle/2.10.1"
CACHE="$HOME/Library/Caches/app.zagstore.desktop-installer-ui"
mkdir -p "$CACHE"
chmod 700 "$CACHE"

command -v xcrun >/dev/null || {
    echo "Install Xcode Command Line Tools before starting Zag Loader." >&2
    exit 1
}

[[ -d "$SPARKLE_ROOT/Sparkle.framework" ]] || {
    echo "Run bash tools/zag-loader/bootstrap-sparkle.sh first." >&2
    exit 1
}

# Compile the original iOS renderer and presentation model directly.
# Extract only the shared palette declaration from its iOS-specific icon file.
SPECTRUM_SOURCE="$ROOT/Feather/Views/Settings/ZagUpdateSpectrumSurface.swift"
PROGRESS_SOURCE="$ROOT/Feather/Utilities/ZagUpdateProgressPresentation.swift"
PALETTE_SOURCE="$CACHE/ZagLoaderSpectrumPalette.swift"
{
    echo 'import SwiftUI'
    sed -n '/^enum ZagSelfUpdateSpectrum {$/,/^}$/p' "$ROOT/Feather/Views/TabView/Bars/ZagAppsTabIcon.swift"
} > "$PALETTE_SOURCE"
grep -q '^enum ZagSelfUpdateSpectrum {' "$PALETTE_SOURCE"
# Reuse the original audited CMS verifier and its platform-neutral DER walker.
CMS_SOURCE="$ROOT/Feather/Utilities/FreeAccount/ZagCMSVerifier.swift"
DER_SOURCE="$CACHE/ZagLoaderDER.swift"
{
    echo 'import Foundation'
    sed -n '/^enum ZagDER {$/,/^}$/p' "$ROOT/Feather/Utilities/FreeAccount/ZagSigningKey.swift"
} > "$DER_SOURCE"
grep -q '^enum ZagDER {' "$DER_SOURCE"
RELEASE_METADATA_SOURCES=()
for name in MetadataV2 TrustStore RollbackStore VerifiedPipeline V2Discovery; do
    RELEASE_METADATA_SOURCES+=("$ROOT/Feather/Utilities/ZagUpdate${name}.swift")
done
BUILD_DEFINE=ZLOADER_NORMAL_BUILD
if [[ "${ZAG_FULL_UPDATE_TEST:-0}" == 1 ]]; then
    [[ "${ZAG_INSTALLER_NATIVE_GUI_DEV:-0}" == 1 && -n "${ZAG_INSTALLER_APP_OUTPUT:-}" && -n "${ZAG_INSTALLER_ENGINE_STAGE:-}" ]] || {
        echo "Full update test requires a separate bundled candidate." >&2; exit 1;
    }
    BUILD_DEFINE=ZLOADER_FULL_UPDATE_TEST
elif [[ "${ZAG_FULL_UPDATE_TEST:-0}" != 0 ]]; then
    echo "Invalid full update test flag." >&2; exit 1
fi
PRIVATE_UPDATES="${ZAG_PRIVATE_DESKTOP_UPDATES:-0}"
if [[ "$PRIVATE_UPDATES" == 1 ]]; then
    [[ "$BUILD_DEFINE" == ZLOADER_NORMAL_BUILD && "${ZAG_INSTALLER_NATIVE_GUI_DEV:-0}" == 1 && -n "${ZAG_INSTALLER_APP_OUTPUT:-}" && -n "${ZAG_INSTALLER_ENGINE_STAGE:-}" ]] || {
        echo "Private updates require a separate bundled functional candidate." >&2; exit 1;
    }
    BUILD_DEFINE=ZLOADER_PRIVATE_UPDATES
    echo "=== READ SPARKLE PRIVATE-CHANNEL PUBLIC KEY ==="
    PRIVATE_KEY="$("$SPARKLE_ROOT/bin/generate_keys" --account zloader-private-installer-v1 -p)"
    python3 - "$PRIVATE_KEY" <<'PY'
import base64, sys
assert len(base64.b64decode(sys.argv[1], validate=True)) == 32
PY
elif [[ "$PRIVATE_UPDATES" != 0 ]]; then
    echo "Invalid private updates flag." >&2; exit 1
fi
# The launch candidate starts a new version sequence, not a private-feed downgrade.
# Keep the proven private and isolated update fixtures on their existing build numbers.
LAUNCH_CANDIDATE="${ZAG_LAUNCH_CANDIDATE:-0}"
if [[ "$LAUNCH_CANDIDATE" == 1 ]]; then
    [[ "$BUILD_DEFINE" == ZLOADER_NORMAL_BUILD && "${ZAG_INSTALLER_NATIVE_GUI_DEV:-0}" == 1 && -n "${ZAG_INSTALLER_APP_OUTPUT:-}" && -n "${ZAG_INSTALLER_ENGINE_STAGE:-}" ]] || {
        echo "Launch candidate requires a separate bundled app without legacy private or isolated update flags." >&2; exit 1;
    }
    BUILD_DEFINE=ZLOADER_LAUNCH_CANDIDATE
    echo "=== READ SPARKLE LAUNCH PUBLIC KEY ==="
    # A second native build host needs only the public verification key.
    # Never copy the Sparkle private signing key between build hosts.
    if [[ -n "${ZAG_LAUNCH_PUBLIC_KEY:-}" ]]; then
        LAUNCH_PUBLIC_KEY="$ZAG_LAUNCH_PUBLIC_KEY"
    else
        LAUNCH_PUBLIC_KEY="$("$SPARKLE_ROOT/bin/generate_keys" --account zloader-launch-preview-v1 -p)"
    fi
    python3 - "$LAUNCH_PUBLIC_KEY" <<'PY'
import base64, sys
assert len(base64.b64decode(sys.argv[1], validate=True)) == 32
PY
elif [[ "$LAUNCH_CANDIDATE" != 0 ]]; then
    echo "Invalid launch candidate flag." >&2; exit 1
fi
# Companion remains a separately testable candidate until GUI responsiveness
# and physical-device renewal have been verified.
COMPANION_FLAGS=(-D ZLOADER_COMPANION_DISABLED)
if [[ "${ZAG_EXPERIMENTAL_COMPANION:-0}" == 1 ]]; then
    [[ "$BUILD_DEFINE" == ZLOADER_LAUNCH_CANDIDATE ]] || {
        echo "Companion testing requires a separate launch candidate." >&2; exit 1;
    }
    COMPANION_FLAGS=(-D ZLOADER_EXPERIMENTAL_COMPANION)
elif [[ "${ZAG_EXPERIMENTAL_COMPANION:-0}" != 0 ]]; then
    echo "Invalid companion flag." >&2; exit 1
fi
if [[ "${ZAG_SWIFTUI_MENU_TEST:-0}" == 1 ]]; then
    [[ "$BUILD_DEFINE" == ZLOADER_LAUNCH_CANDIDATE && "${ZAG_EXPERIMENTAL_COMPANION:-0}" == 0 ]] || {
        echo "SwiftUI menu isolation requires a separate launch candidate without the full companion." >&2; exit 1;
    }
    COMPANION_FLAGS=(-D ZLOADER_SWIFTUI_MENU_TEST)
    echo "=== SWIFTUI MENU ISOLATION (NO BACKGROUND SERVICE) ==="
elif [[ "${ZAG_SWIFTUI_MENU_TEST:-0}" != 0 ]]; then
    echo "Invalid SwiftUI menu test flag." >&2; exit 1
fi
if [[ "${ZAG_SWIFTUI_MENU_MANUAL:-0}" == 1 ]]; then
    [[ "${ZAG_SWIFTUI_MENU_TEST:-0}" == 1 ]] || {
        echo "Manual menu requires SwiftUI menu isolation." >&2; exit 1;
    }
    COMPANION_FLAGS+=(-D ZLOADER_SWIFTUI_MENU_MANUAL)
    echo "=== MANUAL MENU INVENTORY (NO AUTOMATIC RENEWAL) ==="
elif [[ "${ZAG_SWIFTUI_MENU_MANUAL:-0}" != 0 ]]; then
    echo "Invalid manual menu flag." >&2; exit 1
fi
if [[ "${ZAG_SWIFTUI_MENU_BACKGROUND:-0}" == 1 ]]; then
    [[ "${ZAG_SWIFTUI_MENU_MANUAL:-0}" == 1 ]] || {
        echo "Background menu requires the manual SwiftUI candidate." >&2; exit 1;
    }
    COMPANION_FLAGS+=(-D ZLOADER_SWIFTUI_MENU_BACKGROUND)
    echo "=== OPT-IN BACKGROUND MENU ==="
elif [[ "${ZAG_SWIFTUI_MENU_BACKGROUND:-0}" != 0 ]]; then
    echo "Invalid background menu flag." >&2; exit 1
fi
if [[ "${ZAG_SWIFTUI_MENU_VISIBILITY:-0}" == 1 ]]; then
    [[ "${ZAG_SWIFTUI_MENU_BACKGROUND:-0}" == 1 ]] || {
        echo "Visibility test requires the stable background SwiftUI candidate." >&2; exit 1;
    }
    COMPANION_FLAGS+=(-D ZLOADER_SWIFTUI_MENU_VISIBILITY)
    echo "=== SWIFTUI MENU VISIBILITY ==="
elif [[ "${ZAG_SWIFTUI_MENU_VISIBILITY:-0}" != 0 ]]; then
    echo "Invalid menu visibility flag." >&2; exit 1
fi
echo "=== DEVICE MODEL REGRESSION TESTS ==="
xcrun swiftc -target "$(uname -m)-apple-macosx13.0" -parse-as-library \
    "$DEVICE_MODELS_SOURCE" "$ROOT/tools/zag-loader/tests/DesktopDeviceModelsTests.swift" \
    -o "$CACHE/zloader-device-model-tests"
"$CACHE/zloader-device-model-tests"
echo "=== ACCOUNT MENU REGRESSION TESTS ==="
xcrun swiftc -target "$(uname -m)-apple-macosx13.0" -parse-as-library \
    "$ACCOUNT_MENU_SOURCE" "$ROOT/tools/zag-loader/tests/DesktopAccountMenuTests.swift" \
    -o "$CACHE/zloader-account-menu-tests"
"$CACHE/zloader-account-menu-tests"
echo "=== AUTHENTICATION DIAGNOSTICS REGRESSION TESTS ==="
xcrun swiftc -target "$(uname -m)-apple-macosx13.0" -parse-as-library \
    "$AUTH_HISTORY_SOURCE" "$ROOT/tools/zag-loader/tests/DesktopAuthHistoryTests.swift" \
    -o "$CACHE/zloader-auth-history-tests"
"$CACHE/zloader-auth-history-tests"
echo "=== LOCALISATION REGRESSION TESTS ==="
xcrun swiftc -target "$(uname -m)-apple-macosx13.0" -parse-as-library \
    "$LOCALIZATION_SOURCE" "$ROOT/tools/zag-loader/tests/DesktopLocalizationTests.swift" \
    -o "$CACHE/zloader-localization-tests"
"$CACHE/zloader-localization-tests" "$ROOT/tools/zag-loader/Localizations"
echo "=== PARSE SWIFT SOURCE ==="
xcrun swiftc -D "$BUILD_DEFINE" "${COMPANION_FLAGS[@]}" -parse "$SOURCE" "$UPDATE_SOURCE" "$DEVICE_MODELS_SOURCE" "$ACCOUNT_MENU_SOURCE" "$AUTH_HISTORY_SOURCE" "$LOCALIZATION_SOURCE" "$CREDENTIAL_RELAY_SOURCE" "$SPECTRUM_SOURCE" "$PROGRESS_SOURCE" "$PALETTE_SOURCE" "$CMS_SOURCE" "$DER_SOURCE" "${RELEASE_METADATA_SOURCES[@]}"
export MACOSX_DEPLOYMENT_TARGET=13.0
echo "=== COMPILE OPTIMISED GUI (macOS $MACOSX_DEPLOYMENT_TARGET) ==="
xcrun swiftc -target "$(uname -m)-apple-macosx13.0" -D "$BUILD_DEFINE" "${COMPANION_FLAGS[@]}" -parse-as-library -O -framework SwiftUI -framework AppKit -framework UserNotifications -framework ServiceManagement -framework LocalAuthentication \
    -F "$SPARKLE_ROOT" -framework Sparkle \
    -Xlinker -rpath -Xlinker "@executable_path/../Frameworks" \
    "$SOURCE" "$UPDATE_SOURCE" "$DEVICE_MODELS_SOURCE" "$ACCOUNT_MENU_SOURCE" "$AUTH_HISTORY_SOURCE" "$LOCALIZATION_SOURCE" "$CREDENTIAL_RELAY_SOURCE" "$SPECTRUM_SOURCE" "$PROGRESS_SOURCE" "$PALETTE_SOURCE" "$CMS_SOURCE" "$DER_SOURCE" "${RELEASE_METADATA_SOURCES[@]}" -o "$CACHE/ZagLoader"

APP="$HOME/Applications/zLoader.app"
NATIVE_DEV="${ZAG_INSTALLER_NATIVE_GUI_DEV:-0}"
if [[ -n "${ZAG_INSTALLER_APP_OUTPUT:-}" ]]; then
    APP="$ZAG_INSTALLER_APP_OUTPUT"
    [[ "$APP" == /*.app && ! -e "$APP" && ! -L "$APP" ]] || {
        echo "Specify an absolute, new .app output path." >&2; exit 1;
    }
elif [[ -d "/Applications/zLoader.app" ]]; then
    APP="/Applications/zLoader.app"
fi
if [[ "$NATIVE_DEV" == 1 ]]; then
    [[ -n "${ZAG_INSTALLER_APP_OUTPUT:-}" && -n "${ZAG_INSTALLER_ENGINE_STAGE:-}" ]] || {
        echo "Native GUI development requires a separate app output and staged engine." >&2; exit 1;
    }
    [[ "$("$ZAG_INSTALLER_ENGINE_STAGE/helpers/zag-usb" capabilities)" == '{"native_install_dev":true}' ]] || {
        echo "Native GUI development requires the explicitly feature-enabled USB helper." >&2; exit 1;
    }
elif [[ "$NATIVE_DEV" != 0 ]]; then
    echo "Invalid native GUI development setting." >&2; exit 1
fi
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
# Bundle only reviewed, fixed language identifiers. No remote language-pack fetching.
python3 "$ROOT/tools/zag-loader/validate-language-catalogs.py"
LANGUAGE_CODES="$(python3 -c 'import json,sys; print(" ".join(x["id"] for x in json.load(open(sys.argv[1]))["languages"]))' "$ROOT/tools/zag-loader/Localizations/manifest.json")"
for lang in $LANGUAGE_CODES; do
    catalog="$ROOT/tools/zag-loader/Localizations/$lang.lproj/Localizable.strings"
    /usr/bin/plutil -lint "$catalog"
    mkdir -p "$APP/Contents/Resources/$lang.lproj"
    cp "$catalog" "$APP/Contents/Resources/$lang.lproj/Localizable.strings"
done
python3 "$ROOT/tools/zag-loader/validate-language-catalogs.py" --export-overrides "$APP/Contents/Resources/TranslationDefaults"
cp "$ROOT/tools/zag-loader/Localizations/manifest.json" "$APP/Contents/Resources/ZagLoaderLanguages.json"
/usr/bin/ditto "$SPARKLE_ROOT/Sparkle.framework" "$APP/Contents/Frameworks/Sparkle.framework"
NOTICES="$APP/Contents/Resources/ThirdPartyNotices"
mkdir -p "$NOTICES"
cp "$ROOT/AppleAuthCore/zag-isideload/LICENSE-isideload-MIT" "$NOTICES/isideload-MIT.txt"
cp "$ROOT/AppleAuthCore/zag-isideload/LICENSE-MPL-2.0" "$NOTICES/MPL-2.0.txt"
cp "$ROOT/AppleAuthCore/zag-isideload/LICENCE-INVENTORY.tsv" "$NOTICES/isideload-LICENCE-INVENTORY.tsv"
for f in README.txt Rust-crates-NOTICES.txt Rust-crates.tsv IDeviceKit-LICENSE.txt Zsign-LICENSE.txt Zsign-LICENSE-LC.txt; do
    cp "$ROOT/tools/zag-loader/third-party/macos/$f" "$NOTICES/$f"
done
cp "$SPARKLE_ROOT/LICENSE" "$NOTICES/Sparkle-LICENSE.txt"
cp "$ROOT/LICENSE" "$NOTICES/ZagStore-LICENSE.txt"
printf '%s\n' "$(git -C "$ROOT" rev-parse HEAD)" > "$NOTICES/SourceRevision.txt"
for variant in zagstore zagstore_dark; do
    source="$ROOT/tools/zag-loader/icons/${variant}_installer.png"
    [[ -s "$source" ]] || { echo "Missing approved installer artwork: $source" >&2; exit 1; }
    cp "$source" "$APP/Contents/Resources/${variant}_installer.png"
done
cp "$ROOT/tools/zag-loader/icons/github.svg" "$APP/Contents/Resources/zloader-github.svg"
cp "$ROOT/Feather/Resources/Assets.xcassets/ZagSocialDiscord.imageset/discord.svg" "$APP/Contents/Resources/zloader-discord.svg"
cp "$ROOT/tools/zag-loader/icons/reddit.svg" "$APP/Contents/Resources/zloader-reddit.svg"
printf '%s\n' 'GitHub, Discord and Reddit brand silhouettes: Simple Icons. https://simpleicons.org/' > "$NOTICES/SocialIcons.txt"
ICON_OUTPUT="$(mktemp -d "$CACHE/native-icon.XXXXXXXX")"
trap 'rm -rf "$ICON_OUTPUT"' EXIT

echo "=== COMPILE APPLICATION ICONS ==="
xcrun actool "$ROOT/tools/zag-loader/icons/ZagLoader.icon" \
    --compile "$ICON_OUTPUT" \
    --platform macosx \
    --minimum-deployment-target 26.0 \
    --app-icon ZagLoader \
    --output-partial-info-plist "$ICON_OUTPUT/IconInfo.plist" \
    --output-format human-readable-text \
    --notices --warnings --errors

test -s "$ICON_OUTPUT/Assets.car"
test -s "$ICON_OUTPUT/ZagLoader.icns"

cp "$ICON_OUTPUT/Assets.car" "$APP/Contents/Resources/"
# The modern Icon Composer asset remains available on Tahoe; provide a
# conventional ICNS from the approved artwork for earlier macOS versions.
ICONSET="$ICON_OUTPUT/ZagLoader.iconset"
mkdir "$ICONSET"
for size in 16 32 128 256 512; do
    /usr/bin/sips -z "$size" "$size" "$ROOT/tools/zag-loader/icons/zagstore_installer.png" --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
    double=$((size * 2))
    /usr/bin/sips -z "$double" "$double" "$ROOT/tools/zag-loader/icons/zagstore_installer.png" --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done
/usr/bin/iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/ZagLoader.icns"
rm -f "$APP/Contents/Resources/ZagLoaderDark.icns"

install -m 755 "$CACHE/ZagLoader" "$APP/Contents/MacOS/ZagLoader"

# Opt-in development packaging: bundle the already-verified isolated engine.
# No source checkout or helper compilation is used by the GUI in this mode.
ENGINE_STAGE="${ZAG_INSTALLER_ENGINE_STAGE:-}"
ENGINE_DEST="$APP/Contents/Resources/DesktopEngine"
if [[ -n "$ENGINE_STAGE" ]]; then
    [[ -d "$ENGINE_STAGE" && ! -L "$ENGINE_STAGE" ]] || {
        echo "Invalid staged installer engine." >&2; exit 1;
    }
    ENGINE_STAGE="$(cd "$ENGINE_STAGE" && pwd -P)"
    for source in tools/zag-loader/zag_loader.py tools/zag-loader/native_preflight.py \
                  scripts/zag-personal-ota.py \
                  AppleAuthCore/zag-isideload/src/assets/apple_root.cer \
                  helpers/release helpers/handoff helpers/zag_desktop helpers/zag-usb \
                  helpers/zag-desktop-anisette helpers/zag-desktop-signer helpers/openssl \
                  helpers/lib/libssl.3.dylib helpers/lib/libcrypto.3.dylib; do
        [[ -f "$ENGINE_STAGE/$source" && ! -L "$ENGINE_STAGE/$source" ]] || {
            echo "Incomplete staged engine: $source" >&2; exit 1;
        }
    done
    ENGINE_NEXT="$APP/Contents/Resources/.DesktopEngine.next"
    rm -rf "$ENGINE_NEXT"
    [[ -x "$ENGINE_STAGE/helpers/zag-usb" ]] || { echo "Native USB helper is not executable." >&2; exit 1; }
    echo "=== COPY BUNDLED ENGINE ==="
    /usr/bin/ditto "$ENGINE_STAGE" "$ENGINE_NEXT"
    PYTHON_STAGE="${ZAG_INSTALLER_PYTHON_STAGE:-}"
    [[ -d "$PYTHON_STAGE" && ! -L "$PYTHON_STAGE" && -x "$PYTHON_STAGE/bin/python3" ]] || {
        echo "Bundled engine requires a verified private Python runtime via ZAG_INSTALLER_PYTHON_STAGE." >&2
        exit 1
    }
    echo "=== COPY AND VERIFY PRIVATE PYTHON RUNTIME ==="
    /usr/bin/ditto "$PYTHON_STAGE" "$ENGINE_NEXT/python"
    env -i HOME="$HOME" PATH=/usr/bin:/bin \
        "$ENGINE_NEXT/python/bin/python3" -I -B -c \
        'import sys,ssl,hashlib,plistlib,zipfile; assert sys.version_info[:3] == (3,14,10)'
    env -i HOME="$HOME" PATH="$ENGINE_NEXT/helpers:/usr/bin:/bin" \
        "$ENGINE_NEXT/python/bin/python3" -B \
        "$ENGINE_NEXT/tools/zag-loader/zag_loader.py" --help >/dev/null
    rm -rf "$ENGINE_DEST"
    mv "$ENGINE_NEXT" "$ENGINE_DEST"
else
    rm -rf "$ENGINE_DEST"
fi

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key><string>en</string>
    <key>CFBundleName</key><string>Zag Loader</string>
    <key>CFBundleDisplayName</key><string>Zag Loader</string>
    <key>CFBundleIdentifier</key><string>app.zagstore.installer</string>
    <key>CFBundleExecutable</key><string>ZagLoader</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key><string>iOS Application Package</string>
            <key>CFBundleTypeRole</key><string>Viewer</string>
            <key>LSHandlerRank</key><string>Alternate</string>
            <key>LSItemContentTypes</key><array><string>com.apple.itunes.ipa</string></array>
            <key>CFBundleTypeExtensions</key><array><string>ipa</string></array>
        </dict>
    </array>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>CFBundleIconFile</key><string>ZagLoader</string>
    <key>CFBundleIconName</key><string>ZagLoader</string>
    <key>CFBundleShortVersionString</key><string>0.2.0</string>
    <key>CFBundleVersion</key><string>5</string>
    <key>SUEnableAutomaticChecks</key><true/>
    <key>SUScheduledCheckInterval</key><integer>86400</integer>
    <key>SUAutomaticallyUpdate</key><false/>
    <key>SUPublicEDKey</key><string>fJxMeEWbjDNHPzsWKgrJ83ymzKyh5u9Cx5Pi3HfEoWg=</string>
    <key>ZagUpdatesReady</key><false/>
    <key>ZagEngineBundled</key><false/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
    <key>LSUIElement</key><false/>
    <key>LSBackgroundOnly</key><false/>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST
if [[ "${ZAG_SWIFTUI_MENU_TEST:-0}" == 1 ]]; then
    /usr/libexec/PlistBuddy -c "Add :ZagSwiftUIMenuIsolation bool true" "$APP/Contents/Info.plist"
    if [[ "${ZAG_SWIFTUI_MENU_MANUAL:-0}" == 1 ]]; then
        /usr/libexec/PlistBuddy -c "Add :ZagSwiftUIMenuManual bool true" "$APP/Contents/Info.plist"
        if [[ "${ZAG_SWIFTUI_MENU_BACKGROUND:-0}" == 1 ]]; then
            /usr/libexec/PlistBuddy -c "Add :ZagSwiftUIMenuBackground bool true" "$APP/Contents/Info.plist"
            if [[ "${ZAG_SWIFTUI_MENU_VISIBILITY:-0}" == 1 ]]; then
                /usr/libexec/PlistBuddy -c "Add :ZagSwiftUIMenuVisibility bool true" "$APP/Contents/Info.plist"
            fi
        fi
    fi
fi
if [[ -n "$ENGINE_STAGE" ]]; then
    /usr/libexec/PlistBuddy -c "Set :ZagEngineBundled true" "$APP/Contents/Info.plist"
fi
if [[ "$NATIVE_DEV" == 1 ]]; then
    /usr/libexec/PlistBuddy -c "Add :ZagNativeInstallDevelopment bool true" "$APP/Contents/Info.plist"
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion 8" "$APP/Contents/Info.plist"
fi
if [[ "${ZAG_LOCAL_CANDIDATE_DEV:-0}" == 1 ]]; then
    [[ "$NATIVE_DEV" == 1 && "$BUILD_DEFINE" == ZLOADER_LAUNCH_CANDIDATE && -n "$ENGINE_STAGE" ]] || {
        echo "Local candidate support requires a bundled launch development candidate." >&2; exit 1;
    }
    /usr/libexec/PlistBuddy -c "Add :ZagLocalCandidateDevelopment bool true" "$APP/Contents/Info.plist"
elif [[ "${ZAG_LOCAL_CANDIDATE_DEV:-0}" != 0 ]]; then
    echo "Invalid local candidate development flag." >&2; exit 1
fi
if [[ "${ZAG_PAIRING_HANDOFF_DEV:-0}" == 1 ]]; then
    [[ "$NATIVE_DEV" == 1 && "$BUILD_DEFINE" != ZLOADER_FULL_UPDATE_TEST && -n "$ENGINE_STAGE" ]] || {
        echo "Pairing integration requires a native development engine." >&2; exit 1;
    }
    /usr/libexec/PlistBuddy -c "Add :ZagPairingHandoffDevelopment bool true" "$APP/Contents/Info.plist"
elif [[ "${ZAG_PAIRING_HANDOFF_DEV:-0}" != 0 ]]; then
    echo "Invalid pairing integration flag." >&2; exit 1
fi
if [[ "$BUILD_DEFINE" == ZLOADER_FULL_UPDATE_TEST ]]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier app.zagstore.zloader.full-update-test" "$APP/Contents/Info.plist"
    /usr/libexec/PlistBuddy -c "Set :CFBundleName Zag Loader Full Update Test" "$APP/Contents/Info.plist"
    /usr/libexec/PlistBuddy -c "Set :CFBundleDisplayName Zag Loader Full Update Test" "$APP/Contents/Info.plist"
fi
if [[ "$BUILD_DEFINE" == ZLOADER_PRIVATE_UPDATES ]]; then
    python3 - "$APP/Contents/Info.plist" "$PRIVATE_KEY" <<'PY'
import plistlib, sys
from pathlib import Path
path = Path(sys.argv[1])
info = plistlib.loads(path.read_bytes())
assert info["CFBundleIdentifier"] == "app.zagstore.installer"
assert info["ZagNativeInstallDevelopment"] is True and info["ZagEngineBundled"] is True
info.update(CFBundleShortVersionString="0.2.1", CFBundleVersion="9",
    ZagPrivateDesktopUpdates=True, ZagUpdatesReady=True,
    SUFeedURL="https://zloader.zagstore.app/updates/private-test/installer-appcast.xml",
    SUPublicEDKey=sys.argv[2], SURequireSignedFeed=True,
    SUVerifyUpdateBeforeExtraction=True, SUEnableAutomaticChecks=True,
    SUAutomaticallyUpdate=False, LSMinimumSystemVersion="13.0")
path.write_bytes(plistlib.dumps(info))
PY
fi
if [[ "$LAUNCH_CANDIDATE" == 1 ]]; then
    python3 - "$APP/Contents/Info.plist" "$LAUNCH_PUBLIC_KEY" <<'PY'
import plistlib, sys
from pathlib import Path
path = Path(sys.argv[1])
info = plistlib.loads(path.read_bytes())
assert info["CFBundleIdentifier"] == "app.zagstore.installer"
assert info["ZagEngineBundled"] is True and info["ZagNativeInstallDevelopment"] is True
assert info["ZagUpdatesReady"] is False and "SUFeedURL" not in info
assert not info.get("ZagPrivateDesktopUpdates")
info.update(CFBundleShortVersionString="1.0.1", CFBundleVersion="2",
    LSMinimumSystemVersion="13.0", ZagLaunchPreview=True, ZagUpdatesReady=True,
    SUFeedURL="https://zloader.zagstore.app/updates/private-test/launch-appcast.xml",
    SUPublicEDKey=sys.argv[2], SURequireSignedFeed=True, SUVerifyUpdateBeforeExtraction=True,
    SUEnableAutomaticChecks=True, SUAutomaticallyUpdate=False)
path.write_bytes(plistlib.dumps(info))
PY
fi

if [[ "${ZAG_TVOS_PUBLIC_RELEASE:-0}" == 1 ]]; then
    [[ "${ZAG_TVOS_DEVELOPMENT:-0}" == 1 && "${ZAG_PUBLIC_DESKTOP_UPDATES:-0}" == 1 && "$BUILD_DEFINE" == ZLOADER_LAUNCH_CANDIDATE ]]
elif [[ "${ZAG_TVOS_PUBLIC_RELEASE:-0}" != 0 ]]; then
    echo 'Invalid public tvOS release flag' >&2; exit 1
fi
if [[ "${ZAG_TVOS_DEVELOPMENT:-0}" == 1 ]]; then
    [[ "$NATIVE_DEV" == 1 && -x "$ENGINE_DEST/helpers/zag-tvos" && -f "$ENGINE_DEST/tools/zag-loader/tvos_gui.py" ]]
    python3 - "$APP/Contents/Info.plist" "$ENGINE_DEST/helpers/zag-tvos" "${ZAG_LOADER_VERSION:-1.2.2}" "${ZAG_LOADER_BUILD:-7}" <<'PY_TVOS_INFO'
import json,plistlib,re,subprocess,sys
from pathlib import Path
path=Path(sys.argv[1]); info=plistlib.loads(path.read_bytes())
assert re.fullmatch(r"[1-9][0-9]*\.[0-9]+\.[0-9]+", sys.argv[3]) and re.fullmatch(r"[1-9][0-9]*", sys.argv[4])
info.update(CFBundleShortVersionString=sys.argv[3], CFBundleVersion=sys.argv[4], ZagTVOSDevelopment=True,
            ZagUpdatesReady=False, SUEnableAutomaticChecks=False, SUAutomaticallyUpdate=False,
            ZagLoaderAnalyticsEnabled=False)
caps=json.loads(subprocess.check_output([sys.argv[2], "capabilities"], timeout=10))
assert caps.get("ok") is True and caps.get("native_install_dev") is True
if caps.get("tvos_app_extensions") is True:
    assert (Path(sys.argv[2]).parent.parent / "tools/zag-loader/tvos_extensions.py").is_file()
    info["ZagTVOSAppExtensions"] = True
info.pop("SUFeedURL",None)
info.pop("ZagPublicUpdates",None)
# The subsequent analytics flag owns this key; do not leave a false value in a public build.
info.pop("ZagLoaderAnalyticsEnabled",None)
path.write_bytes(plistlib.dumps(info))
PY_TVOS_INFO
    if [[ "${ZAG_TVOS_PUBLIC_RELEASE:-0}" != 1 ]]; then
        [[ "${ZAG_PUBLIC_DESKTOP_UPDATES:-0}" == 0 && "${ZAG_LOADER_ANALYTICS_ENABLED:-0}" == 0 ]]
    fi
fi

# BEGIN PUBLIC DESKTOP UPDATE CONFIGURATION
case "${ZAG_PUBLIC_DESKTOP_UPDATES:-0}" in
    0) ;;
    1)
        [[ "$BUILD_DEFINE" == ZLOADER_LAUNCH_CANDIDATE ]] || exit 1
        python3 - "$APP/Contents/Info.plist" "$(uname -m)" <<'PY_PUBLIC'
import plistlib, sys
from pathlib import Path
path = Path(sys.argv[1]); arch = sys.argv[2]
assert arch in ("x86_64", "arm64")
info = plistlib.loads(path.read_bytes())
assert info["ZagLaunchPreview"] is True
info.update(ZagPublicUpdates=True, ZagUpdatesReady=True,
    SUFeedURL=f"https://zagloader.zagstore.app/updates/stable/{arch}/appcast.xml",
    SUEnableAutomaticChecks=True, SURequireSignedFeed=True,
    SUVerifyUpdateBeforeExtraction=True, SUAutomaticallyUpdate=False)
path.write_bytes(plistlib.dumps(info))
PY_PUBLIC
        ;;
    *) echo "Invalid public update configuration" >&2; exit 1 ;;
esac
# END PUBLIC DESKTOP UPDATE CONFIGURATION

# BEGIN ZAG ANALYTICS BUILD FLAG

case "${ZAG_LOADER_ANALYTICS_ENABLED:-0}" in
    0)
        ;;
    1)
        /usr/libexec/PlistBuddy \
            -c "Add :ZagLoaderAnalyticsEnabled bool true" \
            "$APP/Contents/Info.plist"
        ;;
    *)
        echo "Invalid analytics build flag" >&2
        exit 1
        ;;
esac

# END ZAG ANALYTICS BUILD FLAG

plutil -lint "$APP/Contents/Info.plist"
echo "=== SIGN AND VERIFY APPLICATION ==="
bash "$ROOT/tools/zag-loader/sign-desktop-app.sh" "$APP"
otool -L "$APP/Contents/MacOS/ZagLoader" | grep "Sparkle.framework"
touch "$APP"
if [[ "$NATIVE_DEV" == 1 ]]; then
    echo "Built separate native USB development candidate: $APP"
else
    open -n --env "ZAG_INSTALLER_ROOT=$ROOT" "$APP"
    echo "Launched $APP"
fi
