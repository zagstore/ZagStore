"""Prepare one signed Windows Zag Loader update feed in a new local folder.

Nothing is uploaded. The output folder holds release.json and the two
packages, named and laid out exactly as the feed requires; publication is a
separate, approved step.

    python3 publish-windows-update.py --keychain zag-loader-windows-release-v1 \
        --installer ZagLoader-1.2.1-build.6-windows-x64-unsigned.exe \
        --portable ZagLoader-1.2.1-build.6-windows-x64.zip \
        --version 1.2.1 --build 6 --sequence 2 --notes notes.txt --output NEW_DIR

Rehearsal: --key-file /…/rehearsal.key --rehearsal-base http://127.0.0.1:PORT/feed/
"""
import argparse
import base64
import datetime as dt
import hashlib
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))
import windows_update  # noqa: E402
from windows_release import _encode  # noqa: E402

PRODUCTION_BASE = "https://" + windows_update._FEED_HOST + windows_update._FEED_DIRECTORY


def sign(arguments, payload_path):
    command = ["swift", str(HERE / "zag-windows-update-key.swift"), "sign", *arguments, str(payload_path)]
    signature = subprocess.run(command, check=True, capture_output=True, text=True).stdout.strip()
    raw = base64.b64decode(signature, validate=True)
    if len(raw) != 64:
        raise SystemExit("Unexpected signature length")
    return signature


def main():
    parser = argparse.ArgumentParser()
    key = parser.add_mutually_exclusive_group(required=True)
    key.add_argument("--keychain")
    key.add_argument("--key-file")
    parser.add_argument("--installer", required=True, type=Path)
    parser.add_argument("--portable", required=True, type=Path)
    parser.add_argument("--version", required=True)
    parser.add_argument("--build", required=True, type=int)
    parser.add_argument("--sequence", required=True, type=int)
    parser.add_argument("--notes", required=True, type=Path)
    parser.add_argument("--minimum-windows-build", type=int, default=19041)
    parser.add_argument("--valid-days", type=int, default=7, choices=range(1, 8))
    parser.add_argument("--rehearsal-base")
    parser.add_argument("--output", required=True, type=Path)
    options = parser.parse_args()

    rehearsal = options.rehearsal_base is not None
    if rehearsal != (options.key_file is not None):
        raise SystemExit("A rehearsal needs a test key file, and a test key file is only for a rehearsal")
    if rehearsal and not re.fullmatch(r"http://127\.0\.0\.1:[0-9]{2,5}/[a-z0-9/-]*/", options.rehearsal_base):
        raise SystemExit("Rehearsal feeds are served from the loopback address only")
    if options.output.exists():
        raise SystemExit("Choose a new output folder")
    base = options.rehearsal_base if rehearsal else PRODUCTION_BASE
    stem = f"ZagLoader-{options.version}-build.{options.build}-windows-x64"
    if options.installer.name not in (stem + ".exe", stem + "-unsigned.exe") or options.portable.name != stem + ".zip":
        raise SystemExit(f"Package names must match {stem}")

    def package(path):
        data = path.read_bytes()
        return {"name": path.name, "url": base + path.name, "sha256": hashlib.sha256(data).hexdigest(), "size": len(data)}

    now = dt.datetime.now(dt.timezone.utc).replace(microsecond=0)
    payload = {
        "schema": 2, "appId": "app.zagstore.loader", "platform": "windows", "architecture": "x64",
        "channel": "rehearsal" if rehearsal else "release", "sequence": options.sequence,
        "version": options.version, "build": options.build,
        "publishedAt": now.strftime("%Y-%m-%dT%H:%M:%SZ"),
        "expiresAt": (now + dt.timedelta(days=options.valid_days)).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "minimumWindowsBuild": options.minimum_windows_build,
        "releaseNotes": windows_update._notes(options.notes.read_text(encoding="utf-8")),
        "packages": {"installer": package(options.installer), "portable": package(options.portable)},
    }
    options.output.mkdir(mode=0o700, parents=True)
    contents = _encode(payload)
    payload_path = options.output / ".payload"
    payload_path.write_bytes(contents)
    key_arguments = ["--keychain", options.keychain] if options.keychain else ["--key-file", options.key_file]
    try:
        described = json.loads(subprocess.run(["swift", str(HERE / "zag-windows-update-key.swift"), "public",
                                               *key_arguments], check=True, capture_output=True, text=True).stdout)
        signature = sign(key_arguments, payload_path)
    finally:
        payload_path.unlink(missing_ok=True)
    envelope = _encode({"schema": 2, "keyId": described["keyId"],
                        "payload": base64.b64encode(contents).decode("ascii"), "signature": signature})
    (options.output / "release.json").write_bytes(envelope)
    for path in (options.installer, options.portable):
        shutil.copyfile(path, options.output / path.name)
    print(json.dumps({"output": str(options.output), "keyId": described["keyId"],
                      "sequence": options.sequence, "version": options.version, "build": options.build,
                      "expiresAt": payload["expiresAt"]}))


if __name__ == "__main__":
    main()
