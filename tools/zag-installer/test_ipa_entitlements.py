import plistlib
import struct
import tempfile
import unittest
import zipfile
from pathlib import Path
import ipa_preview

class IPAEntitlementPreviewTests(unittest.TestCase):
    def test_platform_and_original_entitlements(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "test.ipa"
            keys = {"application-identifier": "synthetic.private.value", "aps-environment": "development"}
            xml = plistlib.dumps(keys)
            slot = struct.pack(">II", 0xfade7171, len(xml) + 8) + xml
            sig = struct.pack(">IIIII", 0xfade0cc0, 20 + len(slot), 1, 5, 20) + slot
            header = struct.pack("<IIIIIIII", 0xfeedfacf, 0x100000c, 0, 2, 1, 16, 0, 0)
            command = struct.pack("<IIII", 0x1d, 16, 48, len(sig))
            info = {"CFBundleIdentifier": "example.test", "CFBundleExecutable": "Test",
                    "CFBundleSupportedPlatforms": ["AppleTVOS"], "UIDeviceFamily": [3]}
            with zipfile.ZipFile(path, "w") as archive:
                archive.writestr("Payload/Test.app/Info.plist", plistlib.dumps(info))
                archive.writestr("Payload/Test.app/Test", header + command + sig)
            preview = ipa_preview.inspect(path)
            self.assertEqual(preview["platforms"], ["AppleTVOS"])
            self.assertEqual(preview["deviceFamilies"], [3])
            self.assertEqual(preview["entitlements"], sorted(keys))
            self.assertNotIn("synthetic.private.value", str(preview))

    def test_unknown_executable_is_not_empty_entitlements(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "test.ipa"
            with zipfile.ZipFile(path, "w") as archive:
                archive.writestr("Payload/Test.app/Info.plist", plistlib.dumps({
                    "CFBundleIdentifier": "example.test", "CFBundleExecutable": "Test"}))
                archive.writestr("Payload/Test.app/Test", b"unknown")
            self.assertIsNone(ipa_preview.inspect(path)["entitlements"])
