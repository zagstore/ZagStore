#!/bin/bash
# Packages an unsigned Release Feather.app as the isolated Zag Runtime Lab
# update (same identifiers as the installed Runtime Lab, so it installs as an
# update: no new App ID or installation slot), then produces the Build 27
# bootstrap request IPA. Refuses to continue if any Info.plist key other than
# the build number differs from the reference package.
#
# Usage: package-runtime-lab-candidate.sh <Feather.app> <reference-unsigned.ipa> <output-dir> <build>
set -euo pipefail
[[ $# -eq 4 ]] || { echo "Usage: $0 <Feather.app> <reference-unsigned.ipa> <output-dir> <build>" >&2; exit 64; }
src=$1 ref=$2 out=$3 build=$4
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
HOST_ID=com.cwd43.gu29 NAME="Zag Runtime Lab"
PB=/usr/libexec/PlistBuddy
work=$(mktemp -d "${TMPDIR:-/tmp}/zag-runtime-package.XXXXXX"); trap 'rm -rf "$work"' EXIT
mkdir -p "$out" "$work/ref" "$work/new/Payload"
unzip -q "$ref" -d "$work/ref"; refapp=$(ls -d "$work"/ref/Payload/*.app)
app="$work/new/Payload/Feather.app"; ditto "$src" "$app"
[[ "$($PB -c 'Print :CFBundleVersion' "$app/Info.plist")" == "$build" ]] || { echo "Build number is not $build" >&2; exit 65; }

$PB -c "Set :CFBundleIdentifier $HOST_ID" -c "Set :CFBundleDisplayName $NAME" "$app/Info.plist"
$PB -c "Set :CFBundleIdentifier $HOST_ID.LiveProcess" -c "Set :CFBundleDisplayName $NAME" "$app/PlugIns/LiveProcess.appex/Info.plist"
i=0; while v=$($PB -c "Print :BGTaskSchedulerPermittedIdentifiers:$i" "$app/Info.plist" 2>/dev/null); do
	[[ "$v" == app.zagstore.ios.* ]] && $PB -c "Set :BGTaskSchedulerPermittedIdentifiers:$i ${v/app.zagstore.ios/$HOST_ID}" "$app/Info.plist"; i=$((i+1)); done
i=0; while $PB -c "Print :CFBundleURLTypes:$i" "$app/Info.plist" >/dev/null 2>&1; do
	j=0; while v=$($PB -c "Print :CFBundleURLTypes:$i:CFBundleURLSchemes:$j" "$app/Info.plist" 2>/dev/null); do
		[[ "$v" == "zagstore-app.zagstore.ios" ]] && $PB -c "Set :CFBundleURLTypes:$i:CFBundleURLSchemes:$j zagstore-$HOST_ID" "$app/Info.plist"; j=$((j+1)); done
	i=$((i+1)); done

for plist in Info.plist PlugIns/LiveProcess.appex/Info.plist; do
	if ! diff <(plutil -p "$refapp/$plist" | grep -v CFBundleVersion) <(plutil -p "$app/$plist" | grep -v CFBundleVersion); then
		echo "Unexpected $plist difference from the reference package" >&2; exit 65
	fi
done
chmod -R 0755 "$app"
# Strip local symbols only where a matching dSYM exists, keep those dSYMs next
# to the package, then refuse leftovers and unloaded binaries.
python3 -I "$ROOT/scripts/zag-strip-embedded-binaries.py" "$app" "$(dirname "$src")" "$out/ZagRuntimeLab-Build$build-dSYMs"
bash "$ROOT/scripts/zag-check-bundle-contents.sh" "$app"
unsigned="$out/ZagRuntimeLab-Build$build-unsigned.ipa"
(cd "$work/new" && ditto -c -k --sequesterRsrc --keepParent Payload "$unsigned")
bash "$ROOT/scripts/prepare-runtime-appgroup-bootstrap-ipa.sh" "$unsigned" "$out/ZagRuntimeLab-Build$build-bootstrap-request.ipa"
