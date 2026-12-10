import copy
import importlib.util
import json
from pathlib import Path
import tempfile
import unittest

spec = importlib.util.spec_from_file_location("catalog_validator", Path(__file__).with_name("validate-language-catalogs.py"))
validator = importlib.util.module_from_spec(spec)
spec.loader.exec_module(validator)

class LanguageCatalogTests(unittest.TestCase):
    def setUp(self):
        self.english = validator.read_catalog("en")
        self.pack = dict(schemaVersion=1, catalogVersion=1, language="bg", contributors=["Example"], translations=validator.read_catalog("bg"))

    def test_catalogs_and_manifest(self):
        validator.validate_manifest(validator.read_json(validator.ROOT / "manifest.json", 32768))
        for language in validator.LANGUAGES:
            self.assertEqual(validator.read_catalog(language).keys(), self.english.keys())

    def test_valid_pack(self):
        self.assertEqual(validator.validate_submission(self.pack, self.english), self.pack["translations"])

    def test_bad_metadata(self):
        for key, value in [("language", "../en"), ("language", "en"), ("schemaVersion", True), ("catalogVersion", 99), ("contributors", ["A\nB"]), ("contributors", ["A", "A"]), ("contributors", [123])]:
            with self.subTest(key=key, value=value):
                pack = dict(self.pack, **{key: value})
                with self.assertRaises(ValueError): validator.validate_submission(pack, self.english)

    def test_missing_extra_and_unsafe_translation(self):
        for mode in ("missing", "extra", "format", "control", "oversize"):
            pack = copy.deepcopy(self.pack)
            key = next(iter(pack["translations"]))
            if mode == "missing": del pack["translations"][key]
            elif mode == "extra": pack["translations"]["__not_a_catalogue_key__"] = "X"
            else: pack["translations"][key] = {"format": "%@", "control": "a\x00b", "oversize": "x" * 2049}[mode]
            with self.subTest(mode=mode), self.assertRaises(ValueError): validator.validate_submission(pack, self.english)

    def test_json_limits_and_duplicate_keys(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "pack.json"
            path.write_text('{"language":"bg","language":"de"}')
            with self.assertRaises(ValueError): validator.read_json(path, 1024)
            path.write_text(json.dumps(self.pack))
            with self.assertRaises(ValueError): validator.read_json(path, 8)
            link = path.with_name("link.json")
            link.symlink_to(path)
            with self.assertRaises(ValueError): validator.read_json(link, 262144)

    def test_placeholders_preserved(self):
        pack = copy.deepcopy(self.pack)
        key = "Version {0} ({1})"
        pack["translations"][key] = "Version {0}"
        with self.assertRaises(ValueError):
            validator.validate_submission(pack, self.english)

    def test_merge_preserves_existing_values(self):
        with tempfile.TemporaryDirectory() as directory:
            folder = Path(directory)
            target = folder / "en.json"
            target.write_text(json.dumps({"Manage Certificates": "My Certificates", "legacy key": "Keep this"}))
            validator.merge_overrides(folder)
            data = json.loads(target.read_text())
            self.assertEqual(data["Manage Certificates"], "My Certificates")
            self.assertEqual(data["legacy key"], "Keep this")
            self.assertEqual(set(data), set(self.english) | {"legacy key"})
            first = target.read_bytes()
            validator.merge_overrides(folder)
            self.assertEqual(target.read_bytes(), first)

    def test_merge_invalid_input_does_not_change_files(self):
        with tempfile.TemporaryDirectory() as directory:
            folder = Path(directory)
            first = folder / "en.json"
            first.write_text('{"General":"Custom"}')
            (folder / "bg.json").write_text('{"Version {0} ({1})":"Version {0}"}')
            with self.assertRaises(ValueError):
                validator.merge_overrides(folder)
            self.assertEqual(first.read_text(), '{"General":"Custom"}')
            self.assertFalse((folder / "de.json").exists())

    def test_refresh_regional_english_defaults(self):
        with tempfile.TemporaryDirectory() as directory:
            folder = Path(directory)
            target = folder / "bg.json"
            target.write_text(json.dumps({"Next expiry": "Next expiration", "Install": "Моя дума"}))
            validator.merge_overrides(folder, refresh_untranslated=True)
            data = json.loads(target.read_text())
            self.assertEqual(data["Next expiry"], validator.read_catalog("bg")["Next expiry"])
            self.assertEqual(data["Install"], "Моя дума")

    def test_refresh_untranslated_overrides(self):
        with tempfile.TemporaryDirectory() as directory:
            folder = Path(directory)
            target = folder / "bg.json"
            target.write_text(json.dumps({"Donate": "Donate", "Install": "Моя дума"}))
            validator.merge_overrides(folder, refresh_untranslated=True)
            data = json.loads(target.read_text())
            self.assertEqual(data["Donate"], validator.read_catalog("bg")["Donate"])
            self.assertEqual(data["Install"], "Моя дума")
            self.assertTrue((folder / "en-US.json").exists())
