#!/bin/bash
# Regression tests for scripts/zag-check-bundle-contents.sh.
# Usage: bash scripts/test-zag-check-bundle-contents.sh
set -euo pipefail

GUARD="$(cd "$(dirname "$0")" && pwd)/zag-check-bundle-contents.sh"
WORK=$(mktemp -d "${TMPDIR:-/tmp/}zag-bundle-guard.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
FAILURES=0

# Real Mach-O fixtures, so the guard's load-command stage (zag-check-bundle-machos.py)
# sees an app whose every binary is loaded: the executable links the framework via
# @rpath, the extension has its own executable, TweakLoader is loaded by path.
BIN="$WORK/bin"; mkdir -p "$BIN"
echo 'int zag_fixture(void) { return 1; }' > "$BIN/lib.c"
echo 'int zag_fixture(void); int main(void) { return zag_fixture(); }' > "$BIN/main.c"
echo 'int main(void) { return 0; }' > "$BIN/plain.c"
xcrun clang -dynamiclib -install_name @rpath/OpenSSL.framework/OpenSSL -o "$BIN/OpenSSL" "$BIN/lib.c"
xcrun clang -o "$BIN/Feather" "$BIN/main.c" "$BIN/OpenSSL" -Wl,-rpath,@executable_path/Frameworks
xcrun clang -o "$BIN/LiveProcess" "$BIN/plain.c"
xcrun clang -dynamiclib -install_name @rpath/TweakLoader.dylib -o "$BIN/TweakLoader.dylib" "$BIN/lib.c"

plist() { # path executable
	printf '<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict><key>CFBundleExecutable</key><string>%s</string></dict></plist>\n' "$2" > "$1"
}

make_app() {
	local app="$WORK/$1/Payload/Feather.app"
	mkdir -p "$app/Frameworks/OpenSSL.framework" "$app/en.lproj" "$app/PlugIns/LiveProcess.appex"
	touch "$app/Assets.car" "$app/en.lproj/Localizable.strings" "$app/ZagSplashCinematic.mp4" "$app/ellekit.deb"
	plist "$app/Info.plist" Feather
	plist "$app/PlugIns/LiveProcess.appex/Info.plist" LiveProcess
	cp "$BIN/Feather" "$app/Feather"
	cp "$BIN/OpenSSL" "$app/Frameworks/OpenSSL.framework/OpenSSL"
	cp "$BIN/LiveProcess" "$app/PlugIns/LiveProcess.appex/LiveProcess"
	cp "$BIN/TweakLoader.dylib" "$app/Frameworks/TweakLoader.dylib"
	echo "$app"
}

expect() {
	local want="$1" label="$2" target="$3" status=0
	bash "$GUARD" "$target" >/dev/null 2>&1 || status=$?
	if [[ "$status" == "$want" ]]; then
		echo "PASS  $label"
	else
		echo "FAIL  $label (expected exit $want, got $status)"
		FAILURES=$((FAILURES + 1))
	fi
}

clean=$(make_app clean)
expect 0 "clean app passes" "$clean"
(cd "$WORK/clean" && zip -qr clean.ipa Payload)
expect 0 "clean ipa passes" "$WORK/clean/clean.ipa"

for leak in \
	"SettingsView.swift.avatar-move-20261015-065434.backup" \
	"ZagSelfUpdateStatusView.swift.before-reopen-guidance-20261015-043420" \
	"ZagSelfUpdateSignatureDiagnosticsView.swift.cms-v1-backup" \
	"FR.swift.before-cleanup" \
	"ZsignHandler.swift.before-restore" \
	"Feather.xcconfig" \
	"LeakedSource.swift" \
	"Frameworks/OpenSSL.framework/Notes.BACKUP" \
	"server.pem" \
	"identity.p12"; do
	name=$(echo "$leak" | tr '/.' '__')
	app=$(make_app "$name")
	mkdir -p "$(dirname "$app/$leak")"
	touch "$app/$leak"
	expect 1 "rejects app with $leak" "$app"
	(cd "$WORK/$name" && zip -qr leak.ipa Payload)
	expect 1 "rejects ipa with $leak" "$WORK/$name/leak.ipa"
done

expect 2 "missing target is a usage error" "$WORK/does-not-exist"

# Mach-O stage: every binary must be loaded; no debug or preview leftovers.
rejects() { # label setup-command...
	local label="$1"; shift
	local name; name=$(echo "$label" | tr -c 'A-Za-z0-9\n' '_')
	local app; app=$(make_app "$name")
	(cd "$app" && eval "$@")
	expect 1 "rejects app: $label" "$app"
	(cd "$WORK/$name" && zip -qry m.ipa Payload)
	expect 1 "rejects ipa: $label" "$WORK/$name/m.ipa"
}
rejects "binary nothing loads" 'cp Frameworks/OpenSSL.framework/OpenSSL Frameworks/Stale.dylib'
rejects "stale Xcode debug dylib" 'cp Frameworks/OpenSSL.framework/OpenSSL Feather.debug.dylib'
rejects "Previews dylib" 'cp Frameworks/OpenSSL.framework/OpenSSL __preview.dylib'
rejects "embedded dSYM" 'mkdir -p Feather.app.dSYM/Contents'
rejects "extension binary nothing loads" 'cp PlugIns/LiveProcess.appex/LiveProcess PlugIns/LiveProcess.appex/Extra'
rejects "unreadable Info.plist" 'echo broken > Info.plist'
rejects "unreadable extension Info.plist" 'echo broken > PlugIns/LiveProcess.appex/Info.plist'
status=0; bash "$GUARD" "$(make_app plist-crash)" >/dev/null 2>"$WORK/err" || status=$?
if ! grep -q Traceback "$WORK/err"; then echo "PASS  Mach-O stage reports problems without crashing"; else echo "FAIL  Mach-O stage crashed"; FAILURES=$((FAILURES + 1)); fi

# First-launch test builds (reporting compiled on) are never releasable.
marked=$(make_app marked)
# A real executable that links the framework and carries the compiled-in marker.
printf '%s\n' 'int zag_fixture(void);' '__attribute__((used)) const char *zag_marker = "ZAG-FIRST-LAUNCH-TEST-BUILD-NOT-FOR-RELEASE";' \
	'int main(void) { return zag_fixture() + (zag_marker[0] == 0); }' > "$BIN/marked.c"
xcrun clang -o "$marked/Feather" "$BIN/marked.c" "$BIN/OpenSSL" -Wl,-rpath,@executable_path/Frameworks
expect 1 "rejects a first-launch test build (app)" "$marked"
(cd "$WORK/marked" && zip -qr marked.ipa Payload)
expect 1 "rejects a first-launch test build (ipa)" "$WORK/marked/marked.ipa"
# The marker early in a large archive: the IPA scan must read past grep's first match.
big=$(make_app marked-large)
cp "$marked/Feather" "$big/Feather"
head -c 8000000 /dev/urandom > "$big/ZagSplashCinematic.mp4"
(cd "$WORK/marked-large" && zip -qr0 m.ipa Payload)
expect 1 "rejects a first-launch test build inside a large ipa" "$WORK/marked-large/m.ipa"
status=0; ZAG_ALLOW_FIRST_LAUNCH_TEST_BUILD=1 bash "$GUARD" "$WORK/marked/marked.ipa" >/dev/null 2>&1 || status=$?
if [[ "$status" == 0 ]]; then echo "PASS  explicit override for the approved acceptance"; else echo "FAIL  override (exit $status)"; FAILURES=$((FAILURES + 1)); fi
status=0; ZAG_ALLOW_FIRST_LAUNCH_TEST_BUILD=yes bash "$GUARD" "$WORK/marked/marked.ipa" >/dev/null 2>&1 || status=$?
if [[ "$status" == 1 ]]; then echo "PASS  only the exact override value is accepted"; else echo "FAIL  loose override (exit $status)"; FAILURES=$((FAILURES + 1)); fi

if (( FAILURES > 0 )); then
	echo "$FAILURES test(s) failed"
	exit 1
fi
echo "All bundle guard tests passed"
