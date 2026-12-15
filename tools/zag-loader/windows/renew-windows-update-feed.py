"""Re-sign the current Windows update feed before it expires. Uploads nothing.

The feed is valid for at most 7 days so a stolen or replayed old feed stops
working quickly. Renewal keeps the release and its package digests unchanged,
verifies the current feed with the pinned production key first, then signs the
same release with a new validity window and the next sequence number. Run it
every 3 days (see app.zagstore.loader.windows-feed-renewal.plist), leaving a
4-day margin, and upload release.json only after review.

    python3 renew-windows-update-feed.py --keychain zag-loader-windows-release-v1 \
        --current PUBLISHED/release.json --output NEW_DIR
"""
import argparse
import base64
import datetime as dt
import json
from pathlib import Path
import subprocess
import sys

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))
import windows_update  # noqa: E402
from windows_release import _canonical, _encode  # noqa: E402

TOOL = HERE / "zag-windows-update-key.swift"


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--keychain", required=True)
    parser.add_argument("--current", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--valid-days", type=int, default=7, choices=range(1, 8))
    options = parser.parse_args()
    if options.output.exists():
        raise SystemExit("Choose a new output folder")

    raw = options.current.read_bytes()
    envelope = _canonical(raw, {"schema", "keyId", "payload", "signature"})
    key = windows_update._TRUSTED.get(envelope["keyId"])
    if envelope["schema"] != 2 or key is None:
        raise SystemExit("The current feed is not signed by a pinned production key")
    contents = base64.b64decode(envelope["payload"], validate=True)
    options.output.mkdir(mode=0o700, parents=True)
    current_payload = options.output / ".current"
    current_payload.write_bytes(contents)
    try:
        subprocess.run(["swift", TOOL, "verify", "--public", key.hex(), current_payload, envelope["signature"]],
                       check=True, capture_output=True)
    finally:
        current_payload.unlink(missing_ok=True)
    payload = _canonical(contents, windows_update._FEED_FIELDS)
    if payload["channel"] != "release":
        raise SystemExit("Only the production release feed is renewed here")

    described = json.loads(subprocess.run(["swift", TOOL, "public", "--keychain", options.keychain],
                                          check=True, capture_output=True, text=True).stdout)
    if described["keyId"] not in windows_update._TRUSTED:
        raise SystemExit("This Keychain key is not pinned in windows_update.py")
    now = dt.datetime.now(dt.timezone.utc).replace(microsecond=0)
    renewed = {**payload, "sequence": payload["sequence"] + 1,
               "publishedAt": now.strftime("%Y-%m-%dT%H:%M:%SZ"),
               "expiresAt": (now + dt.timedelta(days=options.valid_days)).strftime("%Y-%m-%dT%H:%M:%SZ")}
    contents = _encode(renewed)
    pending = options.output / ".payload"
    pending.write_bytes(contents)
    try:
        signature = subprocess.run(["swift", TOOL, "sign", "--keychain", options.keychain, pending],
                                   check=True, capture_output=True, text=True).stdout.strip()
        subprocess.run(["swift", TOOL, "verify", "--public", windows_update._TRUSTED[described["keyId"]].hex(),
                        pending, signature], check=True, capture_output=True)
    finally:
        pending.unlink(missing_ok=True)
    (options.output / "release.json").write_bytes(_encode({
        "schema": 2, "keyId": described["keyId"],
        "payload": base64.b64encode(contents).decode("ascii"), "signature": signature}))
    print(json.dumps({"output": str(options.output / "release.json"), "sequence": renewed["sequence"],
                      "version": renewed["version"], "build": renewed["build"], "expiresAt": renewed["expiresAt"]}))


if __name__ == "__main__":
    main()
