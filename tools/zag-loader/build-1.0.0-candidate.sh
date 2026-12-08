#!/usr/bin/env bash
# Reproducible local Zag Loader candidate: 1.1.0 (3) unless ZAG_LOADER_VERSION
# and ZAG_LOADER_BUILD say otherwise. No publication, signing
# identity changes, device writes, or implicit pairing activation.
set -Eeuo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
[[ "$(uname -s)" == Darwin && $# == 2 ]] || {
    echo "Usage: $0 PRIVATE_PYTHON_STAGE NEW_APP_PATH" >&2; exit 1
}
PYTHON_STAGE="$1"
APP="$2"
[[ -d "$PYTHON_STAGE" && -x "$PYTHON_STAGE/bin/python3" && "$APP" == /*.app && ! -e "$APP" && ! -L "$APP" ]] || {
    echo "Provide a valid private Python runtime and a new absolute app path." >&2; exit 1
}
cd "$ROOT"
export MACOSX_DEPLOYMENT_TARGET=13.0
export ZAG_LAUNCH_CANDIDATE=1 ZAG_PRIVATE_DESKTOP_UPDATES=0 ZAG_FULL_UPDATE_TEST=0
export ZAG_EXPERIMENTAL_COMPANION=0 ZAG_SWIFTUI_MENU_TEST=1 ZAG_SWIFTUI_MENU_MANUAL=1
export ZAG_SWIFTUI_MENU_BACKGROUND=1 ZAG_SWIFTUI_MENU_VISIBILITY=1
export ZAG_PAIRING_HANDOFF_DEV="${ZAG_PAIRING_HANDOFF_DEV:-0}"
[[ "$ZAG_PAIRING_HANDOFF_DEV" == 0 || "$ZAG_PAIRING_HANDOFF_DEV" == 1 ]] || {
    echo "Invalid pairing candidate flag." >&2; exit 1
}
export PATH="$HOME/.cargo/bin:$PATH"
echo "=== SOURCE REVISION ==="
git rev-parse HEAD
git submodule status --recursive
echo "=== NATIVE USB TESTS ==="
cargo test --locked --release --manifest-path tools/zag-loader/native-usb/Cargo.toml --features native-install-dev
echo "=== NATIVE USB BUILD ==="
cargo build --locked --release --manifest-path tools/zag-loader/native-usb/Cargo.toml --features native-install-dev
HELPER="$ROOT/tools/zag-loader/native-usb/target/release/zag-usb"
echo "=== PINNED OPENSSL 3 FOR TVOS TLS REGRESSION ==="
ZAG_OPENSSL_PREFIX="$(bash tools/zag-loader/build-openssl-macos.sh)"
export ZAG_OPENSSL_PREFIX
export PATH="$ZAG_OPENSSL_PREFIX/bin:$PATH"
echo "=== NATIVE TVOS TESTS AND BUILD ==="
cargo test --locked --release --manifest-path tools/zag-loader/native-tvos/Cargo.toml --features native-install-dev
cargo build --locked --release --manifest-path tools/zag-loader/native-tvos/Cargo.toml --features native-install-dev
export ZAG_INSTALLER_TVOS_HELPER="$ROOT/tools/zag-loader/native-tvos/target/release/zag-tvos"
/usr/bin/lipo "$ZAG_INSTALLER_TVOS_HELPER" -verify_arch "$(uname -m)"
python3 - "$ZAG_INSTALLER_TVOS_HELPER" <<'PY_TVOS'
import json, subprocess, sys
c = json.loads(subprocess.check_output([sys.argv[1], "capabilities"], timeout=10))
assert all(c.get(k) is True for k in ("ok", "native_install_dev", "tvos_app_extensions", "tvos_import_updates", "keychain")), c
PY_TVOS
export ZAG_TVOS_DEVELOPMENT=1 ZAG_TVOS_PUBLIC_RELEASE=1
[[ "${ZAG_PUBLIC_DESKTOP_UPDATES:-0}" == 1 ]]
bash tools/zag-loader/build-native-candidate.sh "$PYTHON_STAGE" "$HELPER" "$APP"
python3 - "$APP" "$ZAG_PAIRING_HANDOFF_DEV" "${ZAG_LOADER_VERSION:-1.1.0}" "${ZAG_LOADER_BUILD:-3}" <<'PY'
import plistlib, sys
from pathlib import Path
info = plistlib.loads((Path(sys.argv[1]) / "Contents/Info.plist").read_bytes())
assert info["CFBundleShortVersionString"] == sys.argv[3]
assert info["CFBundleVersion"] == sys.argv[4]
assert info["LSMinimumSystemVersion"] == "13.0"
assert all(info.get(k) is True for k in ("ZagEngineBundled", "ZagNativeInstallDevelopment",
    "ZagSwiftUIMenuIsolation", "ZagSwiftUIMenuManual", "ZagSwiftUIMenuBackground", "ZagSwiftUIMenuVisibility"))
assert bool(info.get("ZagPairingHandoffDevelopment")) == (sys.argv[2] == "1")
assert not info.get("ZagPrivateDesktopUpdates")
assert all(info.get(k) is True for k in ("ZagTVOSDevelopment", "ZagTVOSAppExtensions", "ZagPublicUpdates", "ZagUpdatesReady"))
print(f"PASS: exact Zag Loader {sys.argv[3]} ({sys.argv[4]}) candidate configuration")
PY
echo "PASS: local candidate only; physical acceptance and public distribution remain separate."
echo "$APP"
