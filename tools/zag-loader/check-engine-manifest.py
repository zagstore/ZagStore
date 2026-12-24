#!/usr/bin/env python3
"""One shared authentication engine for every Zag Loader build.

engine-manifest.json records the engine's crate version and a digest of its
tracked source. Every build lane (Windows x64, macOS arm64, macOS x86_64)
runs this check before building, so no platform can ship a different engine
without the manifest, and therefore review, changing too.

usage: check-engine-manifest.py [--write]
"""
import hashlib
import json
import pathlib
import re
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parents[2]
ENGINE = "AppleAuthCore/zag-isideload"
MANIFEST = ROOT / "tools/zag-loader/engine-manifest.json"
PLATFORMS = ["windows-x64", "macos-arm64", "macos-x86_64"]


def engine_state():
    # Git's stored content (blob ids), so checkouts with CRLF line endings
    # (Windows) give the same digest; uncommitted engine edits are refused.
    if subprocess.run(["git", "-C", str(ROOT), "diff", "--quiet", "HEAD", "--", ENGINE]).returncode != 0:
        raise SystemExit("Engine source has uncommitted changes")
    rows = subprocess.run(["git", "-C", str(ROOT), "ls-files", "-s", "-z", "--", ENGINE],
                          check=True, capture_output=True).stdout.decode().split("\0")
    entries = sorted((row.split("\t", 1)[1], row.split()[1]) for row in rows if row)
    entries = [(name, blob) for name, blob in entries if "/target/" not in name]
    if not entries:
        raise SystemExit("Engine source is missing")
    digest = hashlib.sha256()
    for name, blob in entries:
        digest.update(name.encode() + b"\0" + blob.encode() + b"\n")
    files = entries
    cargo = (ROOT / ENGINE / "Cargo.toml").read_text(encoding="utf-8")
    version = re.search(r'^version = "([^"]+)"', cargo, re.M).group(1)
    return {"engine": "zag-isideload", "version": version, "files": len(files),
            "source_sha256": digest.hexdigest(), "platforms": PLATFORMS}


def main():
    state = engine_state()
    if "--write" in sys.argv:
        MANIFEST.write_text(json.dumps(state, indent=2) + "\n", encoding="utf-8")
        print(f"Wrote engine manifest: {state['version']} {state['source_sha256']}")
        return
    recorded = json.loads(MANIFEST.read_text(encoding="utf-8"))
    if recorded != state:
        raise SystemExit("Engine source differs from engine-manifest.json "
                         f"(recorded {recorded.get('source_sha256')}, found {state['source_sha256']}). "
                         "Every platform must build the same reviewed engine; update the manifest deliberately.")
    print(f"PASS: shared engine {state['version']} {state['source_sha256']} ({state['files']} files) for "
          + ", ".join(PLATFORMS))


if __name__ == "__main__":
    main()
