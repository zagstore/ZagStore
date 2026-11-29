import base64
from pathlib import Path
import tempfile
import unittest
import xml.etree.ElementTree as ET
from desktop_release_feed import create_feed, SPARKLE


class ReleaseFeedTests(unittest.TestCase):
    def test_separate_channels_and_signed_notes(self):
        sig = base64.b64encode(bytes(64)).decode()
        with tempfile.TemporaryDirectory() as tmp:
            for channel in ("beta", "stable"):
                a = Path(tmp) / f"zLoader-0.2.0-build.8-{channel}.zip"
                n = a.with_suffix(".html")
                a.write_bytes(b"archive")
                n.write_bytes(b"notes")
                xml, manifest = create_feed("rehearsal", channel, "0.2.0", "8", a, sig, n, sig)
                item = ET.fromstring(xml).find("./channel/item")
                link = item.find(f"{{{SPARKLE}}}releaseNotesLink")
                self.assertEqual(link.attrib[f"{{{SPARKLE}}}edSignature"], sig)
                self.assertEqual(link.attrib[f"{{{SPARKLE}}}length"], "5")
                self.assertTrue(link.text.startswith(f"https://zloader-staging.invalid/updates/{channel}/"))
                self.assertEqual(manifest["channel"], channel)
                with self.assertRaises(ValueError):
                    create_feed("rehearsal", "stable" if channel == "beta" else "beta",
                                "0.2.0", "8", a, sig, n, sig)
                with self.assertRaises(ValueError):
                    create_feed("rehearsal", channel, "0.2.0", "8", a, sig, n, "invalid")
