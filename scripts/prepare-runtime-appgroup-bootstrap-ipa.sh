#!/bin/bash
# Prepare the unsigned Build 51 package for the legacy native signer in
# dev Zag Store Build 27. The ad-hoc executable signatures carry only an
# entitlement request; Build 27 must still obtain Apple-issued profiles and
# apply its normal signing identity before installation. Never install this
# bootstrap IPA directly.
set -euo pipefail

if [[ $# -ne 2 ]]; then
	echo "Usage: $0 <Build51-unsigned.ipa> <bootstrap-request.ipa>" >&2
	exit 64
fi

input=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
output_dir=$(cd "$(dirname "$2")" && pwd)
output="$output_dir/$(basename "$2")"
[[ -f "$input" && "$input" != "$output" ]] || { echo "Input must exist and output must be a different path." >&2; exit 65; }
mkdir -p "$output_dir"

work=$(mktemp -d "${TMPDIR:-/tmp}/zag-runtime-bootstrap.XXXXXX")
trap 'rm -rf "$work"' EXIT
unzip -tq "$input" >/dev/null
unzip -q "$input" -d "$work/unpacked"

shopt -s nullglob
apps=("$work/unpacked"/Payload/*.app)
[[ ${#apps[@]} -eq 1 ]] || { echo "Expected exactly one Payload app." >&2; exit 65; }
app=${apps[0]}
host_info="$app/Info.plist"
extension="$app/PlugIns/LiveProcess.appex"
extension_info="$extension/Info.plist"
[[ -f "$host_info" && -f "$extension_info" ]] || { echo "Expected the integrated LiveProcess extension." >&2; exit 65; }

group=$(/usr/libexec/PlistBuddy -c 'Print :ZagRuntimeAppGroup' "$host_info")
host_id=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$host_info")
extension_id=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$extension_info")
host_exec=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$host_info")
extension_exec=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$extension_info")
[[ "$group" == "group.app.zagstore.runtime" && "$extension_id" == "$host_id.LiveProcess" \
	&& "$host_exec" == "Feather" && "$extension_exec" == "LiveProcess" ]] \
	|| { echo "Bundle identity, executable layout, or fixed runtime group did not match." >&2; exit 65; }

entitlements="$work/request.plist"
cat > "$entitlements" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>com.apple.security.application-groups</key><array><string>group.app.zagstore.runtime</string></array></dict></plist>
PLIST

for executable in "$app/$host_exec" "$extension/$extension_exec"; do
	[[ -f "$executable" ]] || { echo "Missing expected executable: $executable" >&2; exit 65; }
	if codesign -d "$executable" >/dev/null 2>&1; then
		echo "Refusing to rewrite an already signed executable: $executable" >&2
		exit 65
	fi
done
[[ ! -e "$app/embedded.mobileprovision" && ! -e "$extension/embedded.mobileprovision" ]] \
	|| { echo "Refusing a package that already contains provisioning profiles." >&2; exit 65; }

for executable in "$app/$host_exec" "$extension/$extension_exec"; do
	codesign --force --sign - --entitlements "$entitlements" --timestamp=none "$executable"
	codesign --verify --strict --ignore-resources "$executable"
	dump="$work/$(basename "$(dirname "$executable")").entitlements.plist"
	codesign -d --entitlements :- "$executable" > "$dump" 2>/dev/null
	python3 - "$dump" <<'PY'
import plistlib, sys
with open(sys.argv[1], "rb") as f:
    ent = plistlib.load(f)
assert ent == {"com.apple.security.application-groups": ["group.app.zagstore.runtime"]}, ent
PY
done

ditto -c -k --keepParent "$work/unpacked/Payload" "$output"
unzip -tq "$output" >/dev/null
echo "Prepared legacy-signer request IPA (not installable until natively signed): $output"
shasum -a 256 "$output"
