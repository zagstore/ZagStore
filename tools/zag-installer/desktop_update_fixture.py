"""Generate strictly offline Sparkle release fixtures; never publish them."""
import base64
import hashlib
import json
from pathlib import Path
import re
import sys
import xml.etree.ElementTree as ET

SPARKLE = "http://www.andymatuschak.org/xml-namespaces/sparkle"
BASE_URL = "https://zloader-staging.invalid/"
ET.register_namespace("sparkle", SPARKLE)


def validate_b64(value, size):
    if len(base64.b64decode(value, validate=True)) != size:
        raise ValueError("Invalid public key or signature length")


def fixture(archive, version, build, public_key, signature):
    archive = Path(archive)
    if not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", version):
        raise ValueError("Invalid version")
    if not re.fullmatch(r"[1-9][0-9]*", build):
        raise ValueError("Invalid build")
    if archive.name != f"zLoader-{version}-build.{build}-staging.zip" or not archive.is_file() or archive.is_symlink():
        raise ValueError("Invalid staging archive")
    validate_b64(public_key, 32)
    validate_b64(signature, 64)
    size = archive.stat().st_size
    if size <= 0:
        raise ValueError("Empty archive")
    digest = hashlib.sha256()
    with archive.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    rss = ET.Element("rss", {"version": "2.0"})
    channel = ET.SubElement(rss, "channel")
    ET.SubElement(channel, "title").text = "zLoader offline staging ONLY"
    ET.SubElement(channel, "link").text = BASE_URL
    ET.SubElement(channel, "description").text = "Private fixture; not a release feed."
    item = ET.SubElement(channel, "item")
    ET.SubElement(item, "title").text = f"zLoader {version} ({build}) · staging"
    ET.SubElement(item, f"{{{SPARKLE}}}version").text = build
    ET.SubElement(item, f"{{{SPARKLE}}}shortVersionString").text = version
    ET.SubElement(item, f"{{{SPARKLE}}}minimumSystemVersion").text = "26.0"
    ET.SubElement(item, "enclosure", {
        "url": BASE_URL + archive.name,
        "length": str(size),
        "type": "application/octet-stream",
        f"{{{SPARKLE}}}edSignature": signature,
    })
    manifest = {"purpose": "offline-staging-only", "version": version, "build": build,
                "archive": archive.name, "size": size, "sha256": digest.hexdigest(),
                "public_key": public_key, "archive_signature": signature}
    return ET.tostring(rss, encoding="utf-8", xml_declaration=True), manifest


def main():
    if len(sys.argv) != 6:
        raise SystemExit("Usage: desktop_update_fixture.py ARCHIVE VERSION BUILD PUBLIC_KEY SIGNATURE")
    archive = Path(sys.argv[1])
    xml, manifest = fixture(archive, *sys.argv[2:])
    with (archive.parent / "appcast.xml").open("xb") as stream:
        stream.write(xml)
    with (archive.parent / "staging-manifest.json").open("x", encoding="utf-8") as stream:
        json.dump(manifest, stream, indent=2)
        stream.write("\n")


if __name__ == "__main__":
    main()
