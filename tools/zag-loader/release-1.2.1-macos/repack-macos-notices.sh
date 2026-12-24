#!/bin/bash
# Replace Contents/Resources/ThirdPartyNotices in a Zag Loader 1.2.1 (6) macOS
# DMG and Sparkle archive, re-seal the ad-hoc signature and re-sign the update.
# Usage: repack-macos-notices.sh ARCH DMG ZIP APPCAST NOTICES_DIR OUT_DIR
set -Eeuo pipefail
ARCH="$1"; DMG="$2"; ZIP="$3"; APPCAST="$4"; NOTICES="$5"; OUT="$6"
SP="$HOME/Library/Caches/app.zagstore.desktop-installer-ui/sparkle/2.10.1/bin"
ACCOUNT=zloader-launch-preview-v1
TOOLS="$(cd "$(dirname "$0")" && pwd)"
[[ "$("$SP/generate_keys" --account $ACCOUNT -p)" == "mmrUMaubenBt8Glyy3kp0+Cku33hlZuMlXPh2ki/ij4=" ]]
[[ ! -e "$OUT" ]]; mkdir -p "$OUT/work" "$OUT/updates/$ARCH"
W="$OUT/work"
hdiutil convert -quiet "$DMG" -format UDRW -o "$W/rw.dmg"
mkdir "$W/mnt"
hdiutil attach -quiet -nobrowse -mountpoint "$W/mnt" "$W/rw.dmg"
trap 'hdiutil detach -quiet "$W/mnt" 2>/dev/null || true' EXIT
APP="$W/mnt/Zag Loader.app"
mkdir "$W/before"; ditto "$APP" "$W/before/Zag Loader.app"
mkdir "$W/zip"; ditto -x -k "$ZIP" "$W/zip"
python3 -I "$TOOLS/tree.py" "$W/before/Zag Loader.app" "$W/zip/Zag Loader.app" | python3 -c 'import json,sys; d=json.load(sys.stdin); assert not (d["only_a"] or d["only_b"] or d["differ"]), d; print("PASS: DMG app equals the Sparkle archive app,", d["count"][0], "entries")'
PLIST="$APP/Contents/Info.plist"
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PLIST")" == 1.2.1 && "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$PLIST")" == 6 ]]
rm -rf "$APP/Contents/Resources/ThirdPartyNotices"
ditto "$NOTICES" "$APP/Contents/Resources/ThirdPartyNotices"
codesign --force --sign - --preserve-metadata=identifier,entitlements,requirements,flags "$APP"
codesign --verify --deep --strict "$APP"
echo "PASS: re-sealed, codesign --verify --deep --strict"
python3 -I "$TOOLS/tree.py" "$W/before/Zag Loader.app" "$APP" > "$W/delta.json"
python3 - "$W/delta.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
ok = lambda k: k.startswith('Contents/Resources/ThirdPartyNotices') or k in ('Contents/_CodeSignature/CodeResources', 'Contents/MacOS/ZagLoader')
bad = [k for k in d['only_a'] + d['only_b'] + d['differ'] if not ok(k)]
assert not bad, bad
print('PASS: only ThirdPartyNotices, CodeResources and the main executable signature changed:', len(d['differ']), 'changed,', len(d['only_a']), 'removed,', len(d['only_b']), 'added')
PY
for f in "$W/before/Zag Loader.app/Contents/MacOS/ZagLoader" "$APP/Contents/MacOS/ZagLoader"; do cp "$f" "$f.unsigned"; codesign --remove-signature "$f.unsigned"; done
cmp -s "$W/before/Zag Loader.app/Contents/MacOS/ZagLoader.unsigned" "$APP/Contents/MacOS/ZagLoader.unsigned" && echo "PASS: main executable code identical apart from its signature"
rm -f "$W/before/Zag Loader.app/Contents/MacOS/ZagLoader.unsigned" "$APP/Contents/MacOS/ZagLoader.unsigned"
codesign --verify --deep --strict "$APP"
mkdir "$W/app"; ditto "$APP" "$W/app/Zag Loader.app"
hdiutil detach -quiet "$W/mnt"; trap - EXIT
NAME="$(basename "$DMG")"
hdiutil convert -quiet "$W/rw.dmg" -format UDZO -imagekey zlib-level=9 -o "$OUT/$NAME"
hdiutil verify -quiet "$OUT/$NAME" && echo "PASS: $NAME checksum verified"
mkdir "$W/check"; hdiutil attach -quiet -nobrowse -readonly -mountpoint "$W/check" "$OUT/$NAME"
python3 -I "$TOOLS/tree.py" "$W/check/Zag Loader.app" "$W/app/Zag Loader.app" | python3 -c 'import json,sys; d=json.load(sys.stdin); assert not (d["only_a"] or d["only_b"] or d["differ"]), d'
[[ "$(readlink "$W/check/Applications")" == /Applications ]]
codesign --verify --deep --strict "$W/check/Zag Loader.app"; hdiutil detach -quiet "$W/check"
echo "PASS: new DMG holds the re-sealed app and the Applications link"
ARCHIVE="$OUT/updates/$ARCH/$(basename "$ZIP")"
ditto -c -k --sequesterRsrc --keepParent "$W/app/Zag Loader.app" "$ARCHIVE"
mkdir "$W/unzip"; ditto -x -k "$ARCHIVE" "$W/unzip"; codesign --verify --deep --strict "$W/unzip/Zag Loader.app"
python3 -I "$TOOLS/tree.py" "$W/unzip/Zag Loader.app" "$W/app/Zag Loader.app" | python3 -c 'import json,sys; d=json.load(sys.stdin); assert not (d["only_a"] or d["only_b"] or d["differ"]), d'
SIG="$("$SP/sign_update" --account $ACCOUNT -p "$ARCHIVE")"
"$SP/sign_update" --account $ACCOUNT --verify "$ARCHIVE" "$SIG"
LEN=$(stat -f %z "$ARCHIVE")
python3 - "$APPCAST" "$OUT/updates/$ARCH/appcast.xml" "$LEN" "$SIG" <<'PY'
import re, sys
src, dst, length, sig = sys.argv[1:]
x = open(src).read()
x = re.sub(r'<!-- sparkle-signatures:.*?-->\s*$', '', x, flags=re.S)
n = 0
def enc(m):
    global n; n += 1
    t = re.sub(r'length="\d+"', f'length="{length}"', m.group(0))
    return re.sub(r'sparkle:edSignature="[^"]+"', f'sparkle:edSignature="{sig}"', t)
x = re.sub(r'<enclosure [^>]*>', enc, x)
assert n == 1
open(dst, 'w').write(x)
PY
"$SP/sign_update" --account $ACCOUNT "$OUT/updates/$ARCH/appcast.xml"
"$SP/sign_update" --account $ACCOUNT --verify "$OUT/updates/$ARCH/appcast.xml"
echo "PASS: Sparkle archive and appcast signed and verified with the 1.2.1 key"
(cd "$OUT" && shasum -a 256 "$NAME" "updates/$ARCH/$(basename "$ZIP")" "updates/$ARCH/appcast.xml" > SHA256SUMS && shasum -a 256 -c SHA256SUMS >/dev/null)
rm -rf "$W"
cat "$OUT/SHA256SUMS"
