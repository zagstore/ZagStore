import plistlib
import tempfile
import unittest
from pathlib import Path

import ipa_preview


class CustomizationTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.app = Path(self.temp.name) / "Example.app"
        self.extension = self.app / "PlugIns" / "Widget.appex"
        self.extension.mkdir(parents=True)
        self.info = {"CFBundleIdentifier": "com.example.app", "CFBundleName": "Example",
                     "CFBundleShortVersionString": "1.0", "CFBundleVersion": "1"}
        (self.app / "Info.plist").write_bytes(plistlib.dumps(self.info))
        self.child = dict(self.info, CFBundleIdentifier="com.example.app.widget")
        (self.extension / "Info.plist").write_bytes(plistlib.dumps(self.child))
        self.staged = {"app": self.app, "info": self.info,
                       "components": {"": "", "PlugIns/Widget.appex": ".widget"}}

    def test_default_is_unchanged(self):
        original = (self.app / "Info.plist").read_bytes()
        self.assertEqual(ipa_preview.apply_customization(self.staged), self.info)
        self.assertEqual((self.app / "Info.plist").read_bytes(), original)

    def test_overrides_keep_identity_and_extensions(self):
        result = ipa_preview.apply_customization(self.staged, name="Example Plus", version="2.1", build="7", file_sharing=True)
        self.assertEqual(result["CFBundleIdentifier"], self.info["CFBundleIdentifier"])
        self.assertEqual(result["CFBundleDisplayName"], "Example Plus")
        self.assertIs(result["UIFileSharingEnabled"], True)
        self.assertEqual(plistlib.loads((self.app / "Info.plist").read_bytes()), result)
        child = plistlib.loads((self.extension / "Info.plist").read_bytes())
        self.assertEqual(child["CFBundleIdentifier"], self.child["CFBundleIdentifier"])
        self.assertEqual((child["CFBundleShortVersionString"], child["CFBundleVersion"]), ("2.1", "7"))
        self.assertEqual(self.info["CFBundleVersion"], "1")

    def test_invalid_options_do_not_write(self):
        original = (self.app / "Info.plist").read_bytes()
        for options in ({"name": ""}, {"name": "a\nb"}, {"version": "2-beta"}, {"build": "0.1.2.3.4"}, {"file_sharing": 1}):
            with self.subTest(options=options), self.assertRaises(ValueError):
                ipa_preview.apply_customization(self.staged, **options)
            self.assertEqual((self.app / "Info.plist").read_bytes(), original)

    def test_instance_preserves_extension_suffix_and_is_distinct(self):
        original = self.info["CFBundleIdentifier"]
        logical = ipa_preview.configure_instance(self.staged, instance="Second")
        self.assertNotEqual(ipa_preview.mapped_import_bundle(original, "ABCDEFGHIJ"),
                            ipa_preview.mapped_import_bundle(logical, "ABCDEFGHIJ"))
        self.assertEqual(plistlib.loads((self.app / "Info.plist").read_bytes())["CFBundleIdentifier"], logical)
        self.assertEqual(plistlib.loads((self.extension / "Info.plist").read_bytes())["CFBundleIdentifier"], logical + ".widget")
        self.assertEqual(ipa_preview.imported_components(self.app, logical), self.staged["components"])

    def test_remove_extensions_only_when_requested(self):
        ipa_preview.configure_instance(self.staged)
        self.assertTrue(self.extension.exists())
        ipa_preview.configure_instance(self.staged, remove_extensions=True)
        self.assertFalse(self.extension.exists())
        self.assertEqual(self.staged["components"], {"": ""})

    def test_reserved_source_namespace_is_refused(self):
        self.staged["info"]["CFBundleIdentifier"] = "app.zloader.instance.example"
        with self.assertRaisesRegex(ValueError, "Reserved zLoader identity"):
            ipa_preview.configure_instance(self.staged, instance="Second")
        self.assertTrue(self.extension.exists())

    def test_invalid_instance_does_not_remove_extensions(self):
        with self.assertRaises(ValueError):
            ipa_preview.configure_instance(self.staged, instance="../invalid", remove_extensions=True)
        self.assertTrue(self.extension.exists())


if __name__ == "__main__":
    unittest.main()
