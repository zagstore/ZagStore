#!/bin/bash
# IPA archive safety: compiles the app's ZagIPAArchiveSafety with the exact
# Minizip the app links (Zip package checkout at the pinned revision) and
# runs it on generated fixtures: path traversal, absolute and drive paths,
# unsafe symbolic links, entries inside links, oversized entries, aggregate
# limits and malformed archives. Host only; nothing is extracted.
#   ZAG_ZIP_CHECKOUT  optional: the Zip package checkout (default: Xcode's)
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
WORK=$(mktemp -d "${TMPDIR:-/tmp/}zag-archive-safety.XXXXXX")
trap 'rm -rf "$WORK"' EXIT

RESOLVED="$ROOT/Feather.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
PIN=$(python3 -I -c 'import json,sys; print(next(p["state"]["revision"] for p in json.load(open(sys.argv[1]))["pins"] if p["identity"] == "zip"))' "$RESOLVED")
ZIP="${ZAG_ZIP_CHECKOUT:-}"
if [ -z "$ZIP" ]; then
	for candidate in "$HOME"/Library/Developer/Xcode/DerivedData/Feather-*/SourcePackages/checkouts/Zip; do
		[ "$(git -C "$candidate" rev-parse HEAD 2>/dev/null)" = "$PIN" ] && { ZIP="$candidate"; break; }
	done
fi
[ -n "$ZIP" ] && [ "$(git -C "$ZIP" rev-parse HEAD)" = "$PIN" ] \
	|| { echo "FAIL  no Zip checkout at the pinned revision $PIN (resolve packages in Xcode or set ZAG_ZIP_CHECKOUT)"; exit 1; }
echo "Zip checkout: $ZIP ($PIN)"
MINIZIP="$ZIP/Zip/minizip"

python3 -I "$ROOT/scripts/zag_ipa_archive_fixtures.py" "$WORK/fixtures" >/dev/null
for c in unzip ioapi; do
	xcrun clang -c -O1 -w -I "$MINIZIP/include" "$MINIZIP/$c.c" -o "$WORK/$c.o"
done
xcrun swiftc -parse-as-library -I "$MINIZIP/module" -Xcc -I"$MINIZIP/include" \
	"$ROOT/Feather/Utilities/ZagIPAArchiveSafety.swift" "$ROOT/scripts/ZagIPAArchiveSafetyTests.swift" \
	"$WORK/unzip.o" "$WORK/ioapi.o" -lz -o "$WORK/tests"

# The importer validates before it extracts.
grep -q 'try ZagIPAArchiveSafety.validate(self._ipa)' "$ROOT/Feather/Utilities/Handlers/AppFileHandler.swift" \
	|| { echo "FAIL  the importer no longer validates the archive"; exit 1; }
"$WORK/tests" "$WORK/fixtures"
