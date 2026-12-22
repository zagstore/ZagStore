#!/bin/bash
# Isolated Runtime Lab only: Release build with the laboratory legacy-package
# import compiled in. Production builds (Makefile, release scripts) never pass
# ZAG_RUNTIME_LAB_LEGACY_IMPORT. Usage: build-runtime-lab-candidate.sh <build> <derived-data> <new-products-dir> <log>
set -euo pipefail
[[ $# -eq 4 ]] || { echo "Usage: $0 <build> <derived-data> <products-dir> <log>" >&2; exit 64; }
cd "$(dirname "$0")/.."
# A clean product every time. Feather.xcconfig installs into the checkout's
# _build/, which earlier lab builds updated in place, so a stale debug-build
# Feather.debug.dylib and __preview.dylib (18 Dec) shipped in Builds 50-65.
# The app is now installed into a new, empty folder inside the products folder,
# and the products folder must not exist yet.
[[ ! -e "$3" ]] || { echo "Products folder already exists: $3 (use a new one)" >&2; exit 65; }
mkdir -p "$3"
xcodebuild -project Feather.xcodeproj -scheme Feather -configuration Release -destination "generic/platform=iOS" \
	-derivedDataPath "$2" -skipPackagePluginValidation CODE_SIGNING_ALLOWED=NO ALWAYS_EMBED_SWIFT_STANDARD_LIBRARIES=NO \
	CURRENT_PROJECT_VERSION="$1" CONFIGURATION_BUILD_DIR="$3" DSTROOT="$3/dstroot" \
	DEBUG_INFORMATION_FORMAT=dwarf-with-dsym ENABLE_DEBUG_DYLIB=NO ENABLE_PREVIEWS=NO \
	'OTHER_SWIFT_FLAGS=$(inherited) -DZAG_RUNTIME_LAB_LEGACY_IMPORT' > "$4" 2>&1
grep -q "BUILD SUCCEEDED" "$4"
# The app must come from this build's install folder, never the checkout's _build/.
[[ "$(cd "$3/Feather.app" && pwd -P)" == "$(cd "$3/dstroot/Applications/Feather.app" && pwd -P)" ]] \
	|| { echo "Feather.app does not resolve to this build's install folder" >&2; exit 65; }
