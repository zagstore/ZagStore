"""CI only (upgrade test): synthetic saved sessions and ADI device records.

seed: for the first 3 synthetic Apple IDs a saved session and an ADI device
record, for the next 2 an ADI device record only, written through the same
DPAPI store as the app (windows_credentials.py). Values are synthetic and
never sent anywhere. verify: every seeded record still decrypts to exactly
what was written. Run with the repository's tools/zag-loader on sys.path.
"""
import hashlib
import json
import sys
import time

from windows_credentials import WindowsCredentials

PROFILE = "clean-room-windows-parity-v1"


def scope(*parts):
    return hashlib.sha256(json.dumps(parts, separators=(",", ":")).encode()).hexdigest()


def records(accounts, expires):
    for index, email in enumerate(accounts[:5]):
        account = email.casefold()
        yield "item", scope("anisette", PROFILE, account), hashlib.sha512(f"synthetic-adi-{index}".encode()).digest() * 4
        if index < 3:
            session = {"account": account, "accountID": f"synthetic-ci-{index}", "token": f"synthetic-ci-token-{index}",
                       "expires": expires, "teamName": "Synthetic CI Team"}
            yield "session", scope("native-xcode-auth-v1", account), json.dumps(session, separators=(",", ":")).encode()


def main():
    mode, accounts, state = sys.argv[1], sys.argv[2].split(","), sys.argv[3]
    store = WindowsCredentials()
    if mode == "seed":
        expires = int(time.time()) + 30 * 86400
        for kind, item, value in records(accounts, expires):
            (store.write_session if kind == "session" else store.write)(item, value)
        with open(state, "w", encoding="ascii") as stream:
            stream.write(str(expires))
    else:
        with open(state, encoding="ascii") as stream:
            expires = int(stream.read())
        for kind, item, value in records(accounts, expires):
            if (store.read_session if kind == "session" else store.read)(item) != value:
                raise SystemExit(f"Saved {kind} record changed or unreadable after the upgrade")
    print(f"PASS: {mode} 3 saved sessions and 5 ADI device records")


main()
