#!/bin/bash
# Archive, verify or restore the prebuilt binary dependencies that git does not track.
#
#   zag-binary-deps.sh archive DIR   write DIR/zag-binary-deps.tar.gz and DIR/SHA256SUMS
#   zag-binary-deps.sh verify        check the tree against docs/BINARY-DEPENDENCIES.sha256
#   zag-binary-deps.sh restore DIR   extract DIR's archive into the tree, then verify
#
# Each item can also be rebuilt from source; see docs/BINARY-DEPENDENCIES.md.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MANIFEST="$ROOT/docs/BINARY-DEPENDENCIES.sha256"
ITEMS=(
	IDeviceKitten/swift/IDevice.xcframework
	IDeviceKitten/swift/include/idevice.h
	IDeviceKitten/cpp/include/idevice.h
	IDeviceKitten/ffi/idevice.h
	RPPairingCore/ZagRPPairingCore.xcframework
	RPPairingCore/build
	AppleAuthCore/zag-apple-bridge/target/aarch64-apple-ios/release/libzag_apple_bridge.a
)
list() { cd "$ROOT" && find "${ITEMS[@]}" -type f | LC_ALL=C sort; }
case "${1:-}" in
archive)
	out="${2:?usage: archive DIR}"; mkdir -p "$out"
	[ ! -e "$out/zag-binary-deps.tar.gz" ] || { echo "refusing to overwrite $out/zag-binary-deps.tar.gz" >&2; exit 1; }
	(cd "$ROOT" && list | tr '\n' '\0' | xargs -0 shasum -a 256) > "$MANIFEST"
	(cd "$ROOT" && list | tar -czf "$out/zag-binary-deps.tar.gz" -T -)
	cp "$MANIFEST" "$out/BINARY-DEPENDENCIES.sha256"
	(cd "$out" && shasum -a 256 zag-binary-deps.tar.gz > SHA256SUMS)
	echo "archived $(wc -l < "$MANIFEST" | tr -d ' ') files to $out";;
verify)
	(cd "$ROOT" && shasum -a 256 -c --quiet "$MANIFEST") && echo "PASS: $(wc -l < "$MANIFEST" | tr -d ' ') binary dependency files match the manifest";;
restore)
	src="${2:?usage: restore DIR}"
	(cd "$src" && shasum -a 256 -c --quiet SHA256SUMS)
	(cd "$ROOT" && tar -xzf "$src/zag-binary-deps.tar.gz")
	"$0" verify;;
*) sed -n '2,8p' "$0" >&2; exit 2;;
esac
