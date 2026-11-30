#!/usr/bin/env bash
# Reproducible local zLoader 1.0.0 (1) candidate. No publication, signing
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
cargo test --locked --release --manifest-path tools/zag-installer/native-usb/Cargo.toml --features native-install-dev
echo "=== NATIVE USB BUILD ==="
cargo build --locked --release --manifest-path tools/zag-installer/native-usb/Cargo.toml --features native-install-dev
HELPER="$ROOT/tools/zag-installer/native-usb/target/release/zag-usb"
bash tools/zag-installer/build-native-candidate.sh "$PYTHON_STAGE" "$HELPER" "$APP"
python3 - "$APP" "$ZAG_PAIRING_HANDOFF_DEV" <<'PY'
import plistlib, sys
from pathlib import Path
info = plistlib.loads((Path(sys.argv[1]) / "Contents/Info.plist").read_bytes())
assert info["CFBundleShortVersionString"] == "1.0.0"
assert info["CFBundleVersion"] == "1"
assert info["LSMinimumSystemVersion"] == "13.0"
assert all(info.get(k) is True for k in ("ZagEngineBundled", "ZagNativeInstallDevelopment",
    "ZagSwiftUIMenuIsolation", "ZagSwiftUIMenuManual", "ZagSwiftUIMenuBackground", "ZagSwiftUIMenuVisibility"))
assert bool(info.get("ZagPairingHandoffDevelopment")) == (sys.argv[2] == "1")
assert not info.get("ZagPrivateDesktopUpdates")
print("PASS: exact zLoader 1.0.0 (1) candidate configuration")
PY
echo "PASS: local candidate only; physical acceptance and public distribution remain separate."
echo "$APP"
