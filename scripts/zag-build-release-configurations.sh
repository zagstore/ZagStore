#!/bin/bash
# Package the four configurations of one release from one compiled app
# (which carries PlugIns/LiveProcess.appex):
#   <stem>.ipa  <stem>-vpn.ipa  <stem>-containers.ipa  <stem>-containers-vpn.ipa
# Standard is the app without LiveProcess; Zag VPN uses the established
# zag-build-vpn-companion.sh; the Containers files come from the same build.
# Unsigned: no certificate, profile or key is used.
# Usage: zag-build-release-configurations.sh COMPILED.app OUT-DIR STEM
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="${1:?compiled app}"; OUT="${2:?output directory}"; STEM="${3:?asset stem, e.g. ZagStore-1.1.0-beta.3}"
[[ -d "$SRC/PlugIns/LiveProcess.appex" ]] || { echo "FAIL: compiled app has no LiveProcess"; exit 1; }
mkdir -p "$OUT"
for s in "" -vpn -containers -containers-vpn; do [[ ! -e "$OUT/$STEM$s.ipa" ]] || { echo "FAIL: $OUT/$STEM$s.ipa exists"; exit 1; }; done
WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT

mkdir -p "$WORK/standard/Payload" "$WORK/runtime"
ditto "$SRC" "$WORK/standard/Payload/Feather.app"
APP="$WORK/standard/Payload/Feather.app"
ditto "$APP/PlugIns/LiveProcess.appex" "$WORK/runtime/LiveProcess.appex"
rm -rf "$APP/PlugIns/LiveProcess.appex"
rmdir "$APP/PlugIns" 2>/dev/null || true
[[ ! -e "$APP/PlugIns" ]] || { echo "FAIL: unexpected extensions: $(ls "$APP/PlugIns")"; exit 1; }
bash "$ROOT/scripts/zag-check-bundle-contents.sh" "$APP"
(cd "$WORK/standard" && zip -qry -X "$OUT/$STEM.ipa" Payload)
unzip -tq "$OUT/$STEM.ipa" >/dev/null

bash "$ROOT/scripts/zag-build-vpn-companion.sh" "$OUT/$STEM.ipa" "$OUT/$STEM-vpn.ipa"
python3 "$ROOT/scripts/zag_release_configurations.py" create "$OUT/$STEM.ipa" "$OUT/$STEM-vpn.ipa" \
  "$WORK/runtime/LiveProcess.appex" "$OUT/$STEM-containers.ipa" "$OUT/$STEM-containers-vpn.ipa"
for s in -containers -containers-vpn; do bash "$ROOT/scripts/zag-check-bundle-contents.sh" "$OUT/$STEM$s.ipa"; done
python3 "$ROOT/scripts/zag_release_configurations.py" verify "$OUT/$STEM.ipa" "$OUT/$STEM-vpn.ipa" \
  "$OUT/$STEM-containers.ipa" "$OUT/$STEM-containers-vpn.ipa"
(cd "$OUT" && for s in "" -vpn -containers -containers-vpn; do shasum -a 256 "$STEM$s.ipa" > "$STEM$s.ipa.sha256"; done; cat "$STEM"*.sha256)
echo "PASS: four configurations packaged in $OUT"
