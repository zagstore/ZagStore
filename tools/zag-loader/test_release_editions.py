"""Loader 1.2.2: Standard or Containers from the signed release; Zag VPN refused for Personal Teams."""
import io
import sys
import unittest
import zipfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
import releases  # noqa: E402


def ipa(*plugins):
    data = io.BytesIO()
    with zipfile.ZipFile(data, "w") as z:
        z.writestr("Payload/Feather.app/Info.plist", b"")
        for p in plugins:
            z.writestr(f"Payload/Feather.app/PlugIns/{p}/Info.plist", b"")
    return zipfile.ZipFile(io.BytesIO(data.getvalue()))


class Editions(unittest.TestCase):
    def test_choices(self):
        self.assertEqual(releases.edition_suffix("standard"), "")
        self.assertEqual(releases.edition_suffix("containers"), "-containers")
        for vpn in ("vpn", "containers-vpn"):
            with self.assertRaisesRegex(ValueError, "Packet Tunnel"):
                releases.edition_suffix(vpn)

    def test_layout(self):
        rel = Path("Payload/Feather.app")
        releases.check_layout(ipa(), rel, "")
        releases.check_layout(ipa("LiveProcess.appex"), rel, "-containers")
        for archive, edition in ((ipa("LiveProcess.appex"), ""), (ipa(), "-containers"),
                                 (ipa("LiveProcess.appex", "ZagTunnel.appex"), "-containers"),
                                 (ipa("ZagTunnel.appex"), "")):
            with self.assertRaises(ValueError):
                releases.check_layout(archive, rel, edition)


if __name__ == "__main__":
    unittest.main()
