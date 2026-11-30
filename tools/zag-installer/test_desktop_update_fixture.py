import base64
import hashlib
from pathlib import Path
import tempfile
import unittest
import xml.etree.ElementTree as ET

from desktop_update_fixture import fixture, SPARKLE


class DesktopUpdateFixtureTests(unittest.TestCase):
    def test_fixture_is_bound_to_archive_and_never_public(self):
        with tempfile.TemporaryDirectory() as folder:
            archive = Path(folder) / "zLoader-0.2.0-build.8-staging.zip"
            archive.write_bytes(b"test fixture")
            key = base64.b64encode(bytes(32)).decode()
            sig = base64.b64encode(bytes(64)).decode()
            xml, manifest = fixture(archive, "0.2.0", "8", key, sig)
            item = ET.fromstring(xml).find("./channel/item")
            enclosure = item.find("enclosure")
            self.assertEqual(item.findtext(f"{{{SPARKLE}}}version"), "8")
            self.assertEqual(item.findtext(f"{{{SPARKLE}}}minimumSystemVersion"), "13.0")
            self.assertEqual(enclosure.attrib["length"], str(archive.stat().st_size))
            self.assertEqual(enclosure.attrib[f"{{{SPARKLE}}}edSignature"], sig)
            self.assertTrue(enclosure.attrib["url"].startswith("https://zloader-staging.invalid/"))
            self.assertEqual(manifest["sha256"], hashlib.sha256(archive.read_bytes()).hexdigest())
            self.assertEqual(manifest["purpose"], "offline-staging-only")
            for args in [("0.2.0", "9", key, sig), ("0.2", "8", key, sig),
                         ("0.2.0", "8", "bad", sig), ("0.2.0", "8", key, key)]:
                with self.assertRaises(ValueError):
                    fixture(archive, *args)
            archive.write_bytes(b"")
            with self.assertRaises(ValueError):
                fixture(archive, "0.2.0", "8", key, sig)
