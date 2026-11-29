#!/usr/bin/env bash
# Verify tampered data is rejected by the exact pinned Sparkle signing tool.
set -Eeuo pipefail
umask 077
[[ "$(uname -s)" == Darwin && $# == 1 ]] || { echo "Usage: $0 REHEARSAL_RELEASE_DIRECTORY" >&2; exit 1; }
OUT="$1"
SPARKLE="$HOME/Library/Caches/app.zagstore.desktop-installer-ui/sparkle/2.10.1/bin/sign_update"
ACCOUNT=zloader-staging-v1
test -x "$SPARKLE"
WORK="$(mktemp -d /tmp/zloader-negative.XXXXXXXX)"
trap 'rm -rf "$WORK"' EXIT
python3 - "$OUT" "$WORK" <<'PY'
import json, pathlib, shutil, sys
src, dst = map(pathlib.Path, sys.argv[1:])
m = json.loads((src / "release-manifest.json").read_text())
assert m["mode"] == "rehearsal"
for field, name in [("archive", "archive.zip"), ("release_notes", "notes.html")]:
    original = src / m[field]["name"]
    shutil.copyfile(original, dst / name)
    (dst / (name + ".sig")).write_text(m[field]["signature"])
shutil.copyfile(src / "appcast.xml", dst / "appcast.xml")
PY
for FILE in archive.zip notes.html; do
    SIG="$(cat "$WORK/$FILE.sig")"
    "$SPARKLE" --account "$ACCOUNT" --verify "$WORK/$FILE" "$SIG" >/dev/null
    printf '\nchanged\n' >> "$WORK/$FILE"
    if "$SPARKLE" --account "$ACCOUNT" --verify "$WORK/$FILE" "$SIG" >/dev/null 2>&1; then
        echo "FAIL: tampered $FILE accepted" >&2; exit 1
    fi
    echo "PASS: tampered $FILE rejected"
done
"$SPARKLE" --account "$ACCOUNT" --verify "$WORK/appcast.xml" >/dev/null
python3 - "$WORK/appcast.xml" <<'PY'
from pathlib import Path
import sys
p = Path(sys.argv[1])
data = p.read_bytes()
assert b"zLoader" in data
p.write_bytes(data.replace(b"zLoader", b"xLoader", 1))
PY
if "$SPARKLE" --account "$ACCOUNT" --verify "$WORK/appcast.xml" >/dev/null 2>&1; then
    echo "FAIL: tampered feed accepted" >&2; exit 1
fi
echo "PASS: tampered appcast rejected"
