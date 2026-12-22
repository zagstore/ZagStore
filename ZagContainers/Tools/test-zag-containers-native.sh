#!/bin/bash
# Phase 2: Zag Store's guest preparation and package against the host installer, on the Mac.
set -euo pipefail
cd "$(dirname "$0")/../.."
OUT="$PWD/ZagContainers/Tools/native-tests/build"; rm -rf "${OUT:?}"; mkdir -p "$OUT"
# The vendored patch must still be LiveContainer's: regenerate and compare.
cp Feather/Utilities/ZagContainers/ZagLCPatch.m "$OUT/ZagLCPatch.m.committed"
python3 ZagContainers/Tools/vendor-lc-patcher.py >/dev/null
cmp -s Feather/Utilities/ZagContainers/ZagLCPatch.m "$OUT/ZagLCPatch.m.committed" && echo "PASS: Vendored patch matches the pinned LiveContainer source" || { echo "FAIL: vendored patch differs; run vendor-lc-patcher.py"; exit 1; }
for v in 1.0:app.zagstore.containers.guestprobe:probe 1.1:app.zagstore.containers.guestprobe:probe-v2 1.0:app.zagstore.containers.guestprobe2:probe2; do
  IFS=: read -r ver id name <<< "$v"
  ZAG_PROBE_VERSION=$ver ZAG_PROBE_ID=$id ZAG_PROBE_OUT="$OUT/$name.ipa" ZagContainers/TestGuest/build.sh >/dev/null
done
clang -c -fobjc-arc -fmodules -Wno-everything -I Feather/Utilities/ZagContainers Feather/Utilities/ZagContainers/ZagLCPatch.m -o "$OUT/ZagLCPatch.o"
swiftc -O -import-objc-header Feather/Utilities/ZagContainers/ZagLCPatch.h -o "$OUT/native-tests" \
  ZagContainers/Tools/native-tests/main.swift Feather/Utilities/ZagContainers/ZagContainerGuestPackage.swift \
  Feather/Utilities/ZagContainers/ZagContainerSecurity.swift Feather/Utilities/ZagContainers/ZagContainerGuestPreparer.swift \
  ZagContainers/Host/Zag/ZagGuestInstaller.swift ZagContainers/Host/Zag/ZagDataArchive.swift "$OUT/ZagLCPatch.o"
"$OUT/native-tests" "$OUT/probe.ipa" "$OUT/probe2.ipa" "$OUT/probe-v2.ipa" "$OUT/scratch"
