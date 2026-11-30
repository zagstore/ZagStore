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
                self.assertEqual(item.findtext(f"{{{SPARKLE}}}minimumSystemVersion"), "13.0")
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

    def test_launch_preview_feed_is_separate(self):
        sig = base64.b64encode(bytes(64)).decode()
        with tempfile.TemporaryDirectory() as tmp:
            a = Path(tmp) / "zLoader-1.0.0-build.1-private-launch.zip"
            n = a.with_suffix(".html")
            a.write_bytes(b"archive")
            n.write_bytes(b"notes")
            xml, manifest = create_feed("private", "private-launch", "1.0.0", "1", a, sig, n, sig,
                                        inline_notes="Launch preview")
            base = "https://zloader.zagstore.app/updates/private-test/"
            self.assertEqual(manifest["feed_url"], base + "launch-appcast.xml")
            self.assertEqual(manifest["build"], "1")
            item = ET.fromstring(xml).find("./channel/item")
            self.assertEqual(item.findtext(f"{{{SPARKLE}}}minimumSystemVersion"), "13.0")
            self.assertEqual(item.find("enclosure").attrib["url"], base + a.name)
            for mode in ("release", "rehearsal"):
                with self.assertRaises(ValueError):
                    create_feed(mode, "private-launch", "1.0.0", "1", a, sig, n, sig)

    def test_private_feed_is_separate(self):
        sig = base64.b64encode(bytes(64)).decode()
        with tempfile.TemporaryDirectory() as tmp:
            a = Path(tmp) / "zLoader-0.2.2-build.10-private-test.zip"
            n = a.with_suffix(".html")
            a.write_bytes(b"archive")
            n.write_bytes(b"notes")
            xml, manifest = create_feed("private", "private-test", "0.2.2", "10", a, sig, n, sig,
                                        inline_notes="Faster notes\nA & B < C")
            self.assertEqual(manifest["feed_url"], "https://zloader.zagstore.app/updates/private-test/installer-appcast.xml")
            item = ET.fromstring(xml).find("./channel/item")
            self.assertEqual(item.find("enclosure").attrib["url"], "https://zloader.zagstore.app/updates/private-test/" + a.name)
            description = item.find("description")
            self.assertEqual(description.attrib[f"{{{SPARKLE}}}format"], "plain-text")
            self.assertTrue(description.text.endswith("Faster notes\nA & B < C"))
            self.assertIsNone(item.find(f"{{{SPARKLE}}}releaseNotesLink"))
            self.assertEqual(manifest["notes_delivery"], "inline")
            for invalid in (None, "", " ", "a" * 32769):
                with self.assertRaises(ValueError):
                    create_feed("private", "private-test", "0.2.2", "10", a, sig, n, sig, inline_notes=invalid)
            for mode, channel in (("release", "private-test"), ("private", "beta"), ("rehearsal", "private-test")):
                with self.assertRaises(ValueError):
                    create_feed(mode, channel, "0.2.2", "10", a, sig, n, sig)
