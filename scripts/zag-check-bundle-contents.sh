#!/bin/bash
# Fail if a Zag Store app bundle or IPA contains files that must never ship:
# source code, editor/backup copies, build configuration, or key material.
#
# Why: Feather/ is an Xcode synchronized folder, so any non-source file placed
# in it is copied into the app by "Copy Bundle Resources" automatically.
#
# Usage: scripts/zag-check-bundle-contents.sh <path/to/App.app | path/to/App.ipa>
set -euo pipefail

TARGET="${1:-}"
if [[ -z "$TARGET" || ! -e "$TARGET" ]]; then
	echo "Usage: $0 <path/to/App.app | path/to/App.ipa>" >&2
	exit 2
fi

# Lower-case file-name patterns (shell globs, matched against the base name).
FORBIDDEN=(
	'*.swift' '*.swift.*' '*.m.*' '*.h.*'
	'*.backup' '*.backup-*' '*-backup' '*.before-*' '*.bak' '*.bak-*' '*.orig' '*.rej' '*~'
	'*.xcconfig' '*.xcconfig.*'
	'*.p12' '*.pem' '*.key' 'server.crt' 'commonname.txt'
	# Xcode debug-build and Previews leftovers (Build 50-65 shipped a stale 148 MB one).
	'*.debug.dylib' '__preview.dylib'
)

list_entries() {
	if [[ -d "$TARGET" ]]; then
		(cd "$TARGET" && find . -type f -print | sed 's#^\./##')
	else
		unzip -Z1 "$TARGET"
	fi
}

ENTRIES=$(list_entries) || { echo "Unable to list $TARGET" >&2; exit 2; }
[[ -n "$ENTRIES" ]] || { echo "No files found in $TARGET" >&2; exit 2; }

LEAKS=()
while IFS= read -r entry; do
	[[ -z "$entry" || "$entry" == */ ]] && continue
	name=$(basename "$entry" | tr '[:upper:]' '[:lower:]')
	for pattern in "${FORBIDDEN[@]}"; do
		# shellcheck disable=SC2053
		if [[ "$name" == $pattern ]]; then
			LEAKS+=("$entry")
			break
		fi
	done
done <<< "$ENTRIES"

if (( ${#LEAKS[@]} > 0 )); then
	echo "Forbidden files found in $TARGET (${#LEAKS[@]}):" >&2
	printf '  %s\n' "${LEAKS[@]}" >&2
	echo "Move them out of the Feather/ source folder and rebuild." >&2
	exit 1
fi

# A test-only build (scripts/build-zag-first-launch-test.sh) has first-launch reporting
# compiled on; it must never be released. ZAG_ALLOW_FIRST_LAUNCH_TEST_BUILD=1 permits it for
# the approved preview acceptance only; publish-zag-release.zsh always clears it.
TEST_MARKER=ZAG-FIRST-LAUNCH-TEST-BUILD-NOT-FOR-RELEASE
if [[ -d "$TARGET" ]]; then
	grep -rqaF "$TEST_MARKER" "$TARGET" && marked=1 || marked=0
else
	# Not grep -q: it exits at the first match, unzip then dies of SIGPIPE and, under
	# pipefail, a marked IPA would read as unmarked. grep -c consumes the whole stream.
	hits=$(unzip -p "$TARGET" | grep -acF "$TEST_MARKER" || true)
	(( ${hits:-0} > 0 )) && marked=1 || marked=0
fi
if (( marked )) && [[ "${ZAG_ALLOW_FIRST_LAUNCH_TEST_BUILD:-}" != 1 ]]; then
	echo "Refusing $TARGET: first-launch test build (reporting compiled on); not for release." >&2
	exit 1
fi

# Every Mach-O must be loaded by the app: no stale or unreferenced binaries, no
# embedded dSYMs. Checked on the app itself, or on the app inside an IPA.
CHECK_DIR="$(cd "$(dirname "$0")" && pwd)"
if [[ -d "$TARGET" ]]; then
	python3 -I "$CHECK_DIR/zag-check-bundle-machos.py" "$TARGET"
else
	unpacked=$(mktemp -d "${TMPDIR:-/tmp}/zag-bundle-check.XXXXXX")
	trap 'rm -rf "$unpacked"' EXIT
	unzip -q "$TARGET" 'Payload/*' -d "$unpacked"
	for app in "$unpacked"/Payload/*.app; do python3 -I "$CHECK_DIR/zag-check-bundle-machos.py" "$app"; done
fi

echo "Bundle contents check passed: $TARGET"
