#!/usr/bin/env bash
# Build a separate, locally signed candidate from current source. No device writes.
set -Eeuo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
[[ "$(uname -s)" == Darwin && $# == 3 ]] || {
    echo "Usage: $0 PRIVATE_PYTHON_STAGE NATIVE_USB_HELPER NEW_APP_PATH" >&2; exit 1;
}
PYTHON_STAGE="$1"
USB_HELPER="$2"
APP="$3"
[[ "$APP" == /*.app && ! -e "$APP" && ! -L "$APP" ]] || { echo "Choose a new absolute app path." >&2; exit 1; }
[[ -d "$PYTHON_STAGE" && ! -L "$PYTHON_STAGE" && -x "$PYTHON_STAGE/bin/python3" ]] || {
    echo "Missing private Python runtime: $PYTHON_STAGE/bin/python3" >&2; exit 1;
}
[[ -f "$USB_HELPER" && -x "$USB_HELPER" && ! -L "$USB_HELPER" ]] || {
    echo "Missing executable native USB helper: $USB_HELPER" >&2
    echo "Rebuild zag-usb with --features native-install-dev before packaging." >&2
    exit 1
}
[[ "$("$USB_HELPER" capabilities)" == '{"native_install_dev":true}' ]] || { echo "Native USB helper is not enabled." >&2; exit 1; }
# Build natively; a translated shell must not silently produce an Intel bundle on Apple Silicon.
ARCH="$(uname -m)"
[[ "$ARCH" == x86_64 || "$ARCH" == arm64 ]]
if [[ "$(sysctl -n sysctl.proc_translated 2>/dev/null || true)" == 1 ]]; then
    echo "Use a native arm64 Terminal session, not Rosetta, for Apple Silicon packaging." >&2
    exit 1
fi
for binary in "$USB_HELPER" "$PYTHON_STAGE/bin/python3"; do
    /usr/bin/lipo "$binary" -verify_arch "$ARCH" || {
        echo "Missing native $ARCH slice: $binary" >&2; exit 1;
    }
done
export MACOSX_DEPLOYMENT_TARGET=13.0
echo "=== MACOS 13 OPENSSL ==="
ZAG_OPENSSL_PREFIX="$(bash "$ROOT/tools/zag-loader/build-openssl-macos.sh")"
export ZAG_OPENSSL_PREFIX
export PATH="$ZAG_OPENSSL_PREFIX/bin:$HOME/.cargo/bin:$PATH"
export PYTHONDONTWRITEBYTECODE=1
WORK="$(mktemp -d /tmp/zag-candidate.XXXXXXXX)"
trap 'rm -rf "$WORK"' EXIT
cd "$ROOT"
(cd tools/zag-loader && python3 -m unittest discover -q)
if [[ "${ZAG_PAIRING_HANDOFF_DEV:-0}" == 1 ]]; then
    RP="$ROOT/tools/zag-loader/modern-pairing-probe"
    cargo test --manifest-path "$RP/Cargo.toml"
    cargo build --release --manifest-path "$RP/Cargo.toml" --bin zag-modern-pairing-create
    export ZAG_MODERN_PAIRING_HELPER="$RP/target/release/zag-modern-pairing-create"
    /usr/bin/lipo "$ZAG_MODERN_PAIRING_HELPER" -verify_arch "$ARCH"
fi
bash tools/zag-loader/package-helpers.sh "$WORK/helpers"
bash tools/zag-loader/relocate-helpers.sh "$WORK/helpers" "$WORK/relocated"
ZAG_INSTALLER_USB_HELPER="$USB_HELPER" bash tools/zag-loader/package-engine.sh "$WORK/relocated" "$WORK/engine"
# Default to the user-verified native SwiftUI companion architecture for
# normal launch candidates. Explicit isolation/rollback flags still win.
if [[ "${ZAG_LAUNCH_CANDIDATE:-1}" == 1 && "${ZAG_EXPERIMENTAL_COMPANION:-0}" == 0 &&
      -z "${ZAG_SWIFTUI_MENU_TEST+x}${ZAG_SWIFTUI_MENU_MANUAL+x}${ZAG_SWIFTUI_MENU_BACKGROUND+x}${ZAG_SWIFTUI_MENU_VISIBILITY+x}" ]]; then
    export ZAG_SWIFTUI_MENU_TEST=1 ZAG_SWIFTUI_MENU_MANUAL=1
    export ZAG_SWIFTUI_MENU_BACKGROUND=1 ZAG_SWIFTUI_MENU_VISIBILITY=1
fi
ZAG_INSTALLER_ENGINE_STAGE="$WORK/engine" ZAG_INSTALLER_PYTHON_STAGE="$PYTHON_STAGE" \
    ZAG_LAUNCH_CANDIDATE="${ZAG_LAUNCH_CANDIDATE:-1}" ZAG_INSTALLER_NATIVE_GUI_DEV=1 ZAG_INSTALLER_APP_OUTPUT="$APP" bash tools/zag-loader/run-gui.sh
codesign --verify --deep --strict "$APP"
python3 tools/zag-loader/audit-desktop-architectures.py "$APP" --require "$ARCH" --deployment 13.0 --strict-deployment
echo "=== CANDIDATE VERSION ==="
/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$APP/Contents/Info.plist"
echo "PASS: local candidate built; no installation or pairing performed."
