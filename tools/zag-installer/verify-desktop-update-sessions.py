"""Compare real local Apple ID session readback across an isolated full-app update.

Only the existing session-status command reads Keychain data. This wrapper never
writes real account preferences, requests Apple authentication, or exports tokens.
Account metadata stays in process memory; stdout contains counts only.
"""
import json
import os
from pathlib import Path
import plistlib
import subprocess
import sys
import time

DOMAIN = "app.zagstore.installer"
TEST_DOMAIN = "app.zagstore.zloader.full-update-test"


class CheckFailed(Exception):
    pass


def require(condition, message):
    if not condition:
        raise CheckFailed(message)


def prefs():
    def read(key):
        result = subprocess.run(
            ["/usr/bin/defaults", "read", DOMAIN, key],
            capture_output=True, text=True, timeout=15,
        )
        return result.stdout.rstrip("\n") if result.returncode == 0 else None

    raw = read("rememberedAppleIDs")
    legacy = read("rememberedAppleID")
    require(raw is not None, "No remembered Apple ID catalog found in the real zLoader preferences.")
    try:
        accounts = json.loads(raw)
    except (ValueError, TypeError):
        raise CheckFailed("Real Apple ID catalog could not be decoded.") from None
    require(isinstance(accounts, list) and 0 < len(accounts) <= 20
            and all(isinstance(a, str) and 0 < len(a) <= 320 and a == a.strip()
                    and all(ord(c) >= 32 and ord(c) != 127 for c in a) for a in accounts),
            "Remembered Apple ID catalog is empty or invalid.")
    require(len({a.casefold() for a in accounts}) == len(accounts),
            "Duplicate accounts in the remembered catalog.")
    return raw, legacy, accounts


def engine_for(app, expected_domain):
    require(app.is_absolute() and app.is_dir() and not app.is_symlink(),
            "Expected an existing absolute application bundle.")
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    require(info.get("CFBundleIdentifier") == expected_domain
            and info.get("ZagEngineBundled") is True,
            "Unexpected application identity or missing bundled engine.")
    require(subprocess.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", str(app)],
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode == 0,
            "Application code signature could not be verified.")
    return app / "Contents/Resources/DesktopEngine", info


def read_sessions(engine, accounts):
    command = [str(engine / "python/bin/python3"), "-B",
               str(engine / "tools/zag-installer/zag_installer.py"),
               "--precompiled-helpers", str(engine / "helpers"), "session-status"]
    for account in accounts:
        command.extend(["--account", account])
    try:
        result = subprocess.run(command, capture_output=True, timeout=300,
                                env={"HOME": str(Path.home()), "PATH": "/usr/bin:/bin",
                                     "PYTHONDONTWRITEBYTECODE": "1"},
                                stdin=subprocess.DEVNULL)
        require(result.returncode == 0 and len(result.stdout) <= 65536,
                "Read-only Keychain status failed. Check any macOS Keychain access prompt.")
        rows = json.loads(result.stdout)
        require(isinstance(rows, list) and len(rows) == len(accounts),
                "Incomplete Apple ID session readback.")
        require(all(isinstance(row, dict) and set(row) == {"account", "expires", "name"}
                    and isinstance(row["account"], str) and isinstance(row["name"], str)
                    and (row["expires"] is None or type(row["expires"]) in (int, float))
                    for row in rows), "Unexpected Apple ID session metadata.")
        indexed = {row["account"]: (row["expires"], row["name"]) for row in rows}
        require(set(indexed) == set(accounts), "Apple ID catalog mismatch.")
        return indexed
    except (ValueError, OSError, subprocess.TimeoutExpired):
        raise CheckFailed("Unable to read local Apple ID session metadata.") from None


def signed_count(rows, now):
    return sum(expiry is not None and expiry > now + 60 for expiry, _ in rows.values())


def main():
    require(sys.platform == "darwin" and len(sys.argv) == 4,
            "Usage: verify-desktop-update-sessions.py REAL_APP NATIVE_USB_HELPER NEW_TEST_DIRECTORY")
    app, helper, work = map(Path, sys.argv[1:])
    require(work.is_absolute() and not work.exists() and not work.is_symlink(),
            "Choose a new absolute test directory.")
    engine, info = engine_for(app, DOMAIN)
    require(info.get("ZagUpdatesReady") is False, "Use a normal development candidate.")
    before_prefs = prefs()
    before = read_sessions(engine, before_prefs[2])
    count = signed_count(before, time.time())
    require(count > 0, "No valid saved Apple ID sessions to test. Sign in normally first.")
    print(f"PASS: {len(before)} real remembered Apple IDs; {count} valid saved sessions before update.", flush=True)
    runner = Path(__file__).with_name("test-desktop-update-local.sh")
    result = subprocess.run(["/bin/bash", str(runner), str(work),
                             str(engine / "python"), str(helper)])
    require(result.returncode == 0, "Full-app update verification did not complete.")
    updated_engine, updated_info = engine_for(work / "zLoader Full Update Test.app", TEST_DOMAIN)
    require(updated_info.get("CFBundleVersion") == "9", "Updated build 9 not found.")
    after_prefs = prefs()
    require(after_prefs == before_prefs, "Real remembered-account preferences changed during test.")
    after = read_sessions(updated_engine, after_prefs[2])
    require(before == after, "Saved session metadata changed during test; no preservation claim made.")
    require(signed_count(after, time.time()) == count,
            "A session expired during the test; repeat with valid sessions.")
    print(f"PASS: {count} real saved Apple ID sessions readable by updated build 9.")
    print("PASS: original account catalog and saved session metadata unchanged.")
    print("No sign-in, sign-out, device operation or production app replacement was performed.")
    print("Signing certificate/private-key usability and production bundle identity update remain untested.")


if __name__ == "__main__":
    try:
        main()
    except CheckFailed as exc:
        print("FAIL: " + str(exc), file=sys.stderr)
        sys.exit(1)
    except (OSError, ValueError, subprocess.SubprocessError):
        print("FAIL: local update verification could not complete; no account data printed.", file=sys.stderr)
        sys.exit(1)
