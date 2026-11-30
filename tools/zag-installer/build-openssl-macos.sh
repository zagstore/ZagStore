#!/usr/bin/env bash
# Build the pinned upstream OpenSSL release for the native macOS 13 target.
# Stdout is the validated prefix; all build logs go to stderr.
set -Eeuo pipefail
umask 077
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
[[ "$(uname -s)" == Darwin ]] || { echo "macOS required" >&2; exit 1; }
ARCH="$(uname -m)"
case "$ARCH" in
  x86_64) CONFIG=darwin64-x86_64-cc ;;
  arm64) CONFIG=darwin64-arm64-cc ;;
  *) echo "Unsupported architecture: $ARCH" >&2; exit 1 ;;
esac
[[ "$(sysctl -n sysctl.proc_translated 2>/dev/null || true)" != 1 ]] || {
  echo "Use a native Terminal session, not Rosetta" >&2; exit 1;
}
VERSION=3.5.9
SHA256=603f5602e2eef00d77fbd429d34dcd5822bb301757a1bc9cdb24c670f1eb859a
URL="https://github.com/openssl/openssl/releases/download/openssl-$VERSION/openssl-$VERSION.tar.gz"
export MACOSX_DEPLOYMENT_TARGET=13.0
export SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
export CC="$(xcrun --sdk macosx --find clang)"
CACHE="$HOME/Library/Caches/zLoader/openssl"
mkdir -p "$CACHE"
chmod 700 "$CACHE"
# Include the build recipe, toolchain, SDK and target in the cache identity.
TAG="$( { printf '%s\n' "$VERSION" "$SHA256" "$ARCH" "$MACOSX_DEPLOYMENT_TARGET" "$SDKROOT"; "$CC" --version; /usr/bin/shasum -a 256 "$0"; } | /usr/bin/shasum -a 256 | awk '{print substr($1,1,24)}')"
PREFIX="$CACHE/$VERSION-$ARCH-macos13-$TAG"
validate() {
    python3 - "$ROOT" "$PREFIX" "$ARCH" <<'PY'
import importlib.util, subprocess, sys
from pathlib import Path
root, prefix = map(Path, sys.argv[1:3])
arch = sys.argv[3]
spec = importlib.util.spec_from_file_location("audit", root / "tools/zag-installer/audit-desktop-architectures.py")
audit = importlib.util.module_from_spec(spec)
spec.loader.exec_module(audit)
for relative in ("bin/openssl", "lib/libssl.3.dylib", "lib/libcrypto.3.dylib", "lib/libcrypto.a"):
    path = prefix / relative
    if not path.is_file() or path.is_symlink():
        raise SystemExit(f"Missing regular OpenSSL artifact: {relative}")
    # -verify_arch consumes every following argument as an architecture.
    subprocess.run(["/usr/bin/lipo", str(path), "-verify_arch", arch], check=True)
    versions = audit.minimum_versions(path, arch)
    if not versions or any(v + (0,) * (3-len(v)) > (13,0,0) for v in versions):
        raise SystemExit(f"Unsupported or unknown minimum macOS: {relative}: {versions[:8]}")
    print(f"PASS: {relative} targets macOS <= 13.0 ({arch})", file=sys.stderr)
PY
    local audit_status=$?
    [[ "$audit_status" == 0 ]] || return "$audit_status"
    [[ -f "$PREFIX/share/zloader-openssl/LICENSE.txt" ]] || return 1
    "$PREFIX/bin/openssl" version | grep -F "OpenSSL $VERSION" >&2 || return 1
    "$PREFIX/bin/openssl" dgst -sha256 </dev/null >&2 || return 1
}
if [[ -d "$PREFIX" ]]; then
    validate
    printf '%s\n' "$PREFIX"
    exit 0
fi
LOCK="$PREFIX.lock"
mkdir "$LOCK" || { echo "Another OpenSSL build is active (or stale lock: $LOCK)" >&2; exit 1; }
WORK=""
trap '[[ -z "$WORK" ]] || rm -rf "$WORK"; rmdir "$LOCK" 2>/dev/null || true' EXIT
if [[ -d "$PREFIX" ]]; then
    validate
    printf '%s\n' "$PREFIX"
    exit 0
fi
WORK="$(mktemp -d "$CACHE/.build.XXXXXXXX")"
echo "=== VERIFIED OPENSSL SOURCE ===" >&2
/usr/bin/curl --fail --location --proto '=https' --proto-redir '=https' --retry 2 \
    --output "$WORK/source.tar.gz" "$URL" >&2
printf '%s  %s\n' "$SHA256" "$WORK/source.tar.gz" | /usr/bin/shasum -a 256 -c >&2
/usr/bin/tar -xzf "$WORK/source.tar.gz" -C "$WORK"
cd "$WORK/openssl-$VERSION"
echo "=== BUILD OPENSSL $VERSION FOR $ARCH / MACOS 13 ===" >&2
# Avoid ambient build flags or Homebrew libraries changing the deployment target.
unset CFLAGS CXXFLAGS CPPFLAGS LDFLAGS LIBRARY_PATH CPATH C_INCLUDE_PATH CPLUS_INCLUDE_PATH
./Configure "$CONFIG" shared --prefix="$PREFIX" --openssldir="$PREFIX/ssl" \
    --libdir=lib -mmacosx-version-min=13.0 >&2
JOBS="$(sysctl -n hw.logicalcpu)"
make -j "$JOBS" >&2
make install_sw DESTDIR="$WORK/install" >&2
STAGED="$WORK/install$PREFIX"
mkdir -p "$STAGED/share/zloader-openssl"
cp LICENSE.txt "$STAGED/share/zloader-openssl/LICENSE.txt"
# Publish only a complete build; no global installation or sudo.
mv "$STAGED" "$PREFIX"
if ! (set -e; validate); then
    QUARANTINE="$PREFIX.invalid.$(date +%Y%m%d-%H%M%S).$"
    mv "$PREFIX" "$QUARANTINE"
    echo "OpenSSL build failed deployment validation; artifacts preserved at $QUARANTINE" >&2
    exit 1
fi
printf '%s\n' "$PREFIX"
