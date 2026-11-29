"""Build a signed-feed payload from already signed release assets; no network I/O."""
import base64
import hashlib
import json
from pathlib import Path
import re
import sys
import xml.etree.ElementTree as ET

SPARKLE = "http://www.andymatuschak.org/xml-namespaces/sparkle"
ET.register_namespace("sparkle", SPARKLE)
HOSTS = {"rehearsal": "https://zloader-staging.invalid/updates/",
         "release": "https://zloader.zagstore.app/updates/",
         "private": "https://zloader.zagstore.app/updates/"}


def asset(path, signature):
    path = Path(path)
    if not path.is_file() or path.is_symlink() or path.stat().st_size == 0:
        raise ValueError("Missing release asset")
    if len(base64.b64decode(signature, validate=True)) != 64:
        raise ValueError("Invalid asset signature")
    with path.open("rb") as stream:
        digest = hashlib.file_digest(stream, "sha256").hexdigest()
    return {"name": path.name, "size": path.stat().st_size,
            "sha256": digest, "signature": signature}


def create_feed(mode, channel, version, build, archive, archive_sig, notes, notes_sig):
    if mode not in HOSTS or (channel not in ("beta", "stable") if mode != "private" else channel != "private-test"):
        raise ValueError("Invalid release mode or channel")
    if not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", version) or not re.fullmatch(r"[1-9][0-9]*", build):
        raise ValueError("Invalid version/build")
    expected = f"zLoader-{version}-build.{build}-{channel}.zip"
    if Path(archive).name != expected or Path(notes).name != expected.removesuffix(".zip") + ".html":
        raise ValueError("Assets must match the exact version and channel")
    a, n = asset(archive, archive_sig), asset(notes, notes_sig)
    base = HOSTS[mode] + channel + "/"
    rss = ET.Element("rss", version="2.0")
    ch = ET.SubElement(rss, "channel")
    ET.SubElement(ch, "title").text = f"zLoader {channel} updates"
    ET.SubElement(ch, "link").text = base
    item = ET.SubElement(ch, "item")
    ET.SubElement(item, "title").text = f"zLoader {version} ({build})"
    ET.SubElement(item, f"{{{SPARKLE}}}version").text = build
    ET.SubElement(item, f"{{{SPARKLE}}}shortVersionString").text = version
    ET.SubElement(item, f"{{{SPARKLE}}}minimumSystemVersion").text = "26.0"
    # Each channel is isolated by its own feed URL; no shared appcast.
    ET.SubElement(item, "enclosure", {"url": base + a["name"], "length": str(a["size"]),
        "type": "application/octet-stream", f"{{{SPARKLE}}}edSignature": a["signature"]})
    ET.SubElement(item, f"{{{SPARKLE}}}releaseNotesLink", {
        f"{{{SPARKLE}}}edSignature": n["signature"],
        f"{{{SPARKLE}}}length": str(n["size"])}).text = base + n["name"]
    manifest = {"mode": mode, "channel": channel, "version": version, "build": build,
                "feed_url": base + ("installer-appcast.xml" if mode == "private" else "appcast.xml"), "archive": a, "release_notes": n}
    return ET.tostring(rss, encoding="utf-8", xml_declaration=True), manifest


def main():
    if len(sys.argv) != 9:
        raise SystemExit("Usage: desktop_release_feed.py MODE CHANNEL VERSION BUILD ARCHIVE ARCHIVE_SIG NOTES NOTES_SIG")
    xml, manifest = create_feed(*sys.argv[1:])
    out = Path(sys.argv[5]).parent
    with (out / Path(manifest["feed_url"]).name).open("xb") as stream:
        stream.write(xml)
    with (out / "release-manifest.json").open("x", encoding="utf-8") as stream:
        json.dump(manifest, stream, indent=2)
        stream.write("\n")


if __name__ == "__main__":
    main()
