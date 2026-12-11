#!/bin/bash
# How beta, stable and nightly installations reach the first stable release.
# Usage: bash scripts/test-zag-stable-channel-migration.sh [path/to/Feather]
# With a path, only the manifest acceptance checks run against that tree
# (for example the published Beta 9 source); without one, the current
# tree's channel routing is checked as well.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SOURCE="${1:-$ROOT/Feather}"
WORK=$(mktemp -d "${TMPDIR:-/tmp/}zag-stable-channel.XXXXXX")
trap 'rm -rf "$WORK"' EXIT

xcrun swiftc -parse-as-library "$SOURCE/Utilities/ZagUpdateMetadataV2.swift" \
	"$SOURCE/Utilities/ZagPostUpdateMessage.swift" \
	"$ROOT/scripts/ZagStableChannelDiscoveryTests.swift" -o "$WORK/tests"
"$WORK/tests"
[[ $# -eq 0 ]] || exit 0

xcrun swiftc -parse-as-library "$SOURCE/Utilities/ZagUpdateChannelPreference.swift" \
	"$ROOT/scripts/ZagUpdateChannelPreferenceTests.swift" -o "$WORK/channel-tests"
"$WORK/channel-tests"

python3 - "$ROOT" <<'PY'
import pathlib, sys
root = pathlib.Path(sys.argv[1])
coord = (root / "Feather/Utilities/ZagSelfUpdateCoordinator.swift").read_text()
preference = (root / "Feather/Utilities/ZagUpdateChannelPreference.swift").read_text()
app = (root / "Feather/FeatherApp.swift").read_text()
settings = (root / "Feather/Views/Settings/ZagSelfUpdateStatusView.swift").read_text()
xcconfig = (root / "Feather.xcconfig").read_text()
project = (root / "Feather.xcodeproj/project.pbxproj").read_text()
checks = {
    "version 1.1.0 Beta 1, build 11, beta bundle channel":
        "FEATHER_PROJECT_VERSION=1.1.0\n" in xcconfig and "ZAG_RELEASE_CHANNEL=beta\n" in xcconfig
        and project.count("CURRENT_PROJECT_VERSION = 11;") == 2 and "ZAG_PRERELEASE_NUMBER=1\n" in xcconfig,
    "every channel is discovered through signed v2 metadata":
        coord.count("try await checkSignedChannel(channel)") == 2
        and coord.count("let release = try await checkSignedChannel(channel)") == 1
        and "channel == .beta, let endpoint" not in coord
        and "case .stable: return nil" not in coord,
    "unsigned v1 manifests are not used by channel checks":
        "checkForUpdate(manifestURL: channel.manifestURL)" not in coord
        and "fetchUpdate(manifestURL: channel.manifestURL)" not in coord,
    "beta replay history keeps its existing Keychain service":
        'service: "app.zagstore.ios.update-metadata-v2.production-beta"' in coord,
    "each channel has its own replay store":
        "production-stable" in coord and "production-nightly" in coord,
    "a missing manifest is 'not published', not a fallback":
        "catch ZagUpdateV2Discovery.DiscoveryError.httpStatus(404) {\n            throw UpdateError.channelNotPublished" in coord,
    "the post-update message names the installed build's own channel":
        "let releaseChannel = ZagInstalledRelease.bundleChannel(info: Bundle.main.infoDictionary ?? [:])\n                ?? pending.releaseChannel" in coord
        and "channel: releaseChannel," in coord,
    "Stable is the default channel, as the picker stores it":
        "static let defaultPreference = ZagUpdateChannelPreference.defaultValue" in coord
        and 'static let defaultValue = "off"' in preference
        and "static let preferenceKey = ZagUpdateChannelPreference.key" in coord,
    "the channel is resolved only through the migrated preference":
        "Self(rawValue: ZagUpdateChannelPreference.stored()) ?? .stable" in coord
        and "UserDefaults.standard.string(forKey: preferenceKey)" not in coord,
    "the migration runs at launch before any view or check":
        "\tinit() {\n\t\t// Before any view or update check reads the channel.\n\t\tZagUpdateChannelPreference.migrateToStableDefaultIfNeeded()\n" in app,
    "Settings and the picker fall back to the same default":
        settings.count("= ZagSelfUpdateCoordinator.UpdateChannel.defaultPreference") == 2
        and settings.count('ForEach(["off", "beta", "nightly"]') == 1,
}
for name, ok in checks.items():
    print(("PASS  " if ok else "FAIL  ") + name)
sys.exit(0 if all(checks.values()) else 1)
PY
echo "PASS: stable channel migration"
