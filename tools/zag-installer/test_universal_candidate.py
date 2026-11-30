import importlib.util
from pathlib import Path
import tempfile
import unittest

spec = importlib.util.spec_from_file_location("universal", Path(__file__).with_name("assemble-universal-candidate.py"))
universal = importlib.util.module_from_spec(spec)
spec.loader.exec_module(universal)

class UniversalPlanTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.intel = Path(self.temp.name) / "intel.app"
        self.arm = Path(self.temp.name) / "arm.app"
        for root, arch in ((self.intel, b"x86_64"), (self.arm, b"arm64")):
            main = root / universal.MAIN
            main.parent.mkdir(parents=True)
            main.write_bytes(arch)
            (root / universal.ENGINE).mkdir(parents=True)
            (root / universal.ENGINE / "helper").write_bytes(arch)
            (root / universal.ENGINE / "module.py").write_text("same")
    def classify(self, path):
        return {path.read_text()} if path.read_bytes() in (b"x86_64", b"arm64") else set()
    def test_matching_resources_merge_only_thin_binaries(self):
        self.assertEqual(set(universal.plan(self.intel, self.arm, classify=self.classify)),
                         {universal.MAIN, universal.ENGINE / "helper"})
    def test_different_python_resources_fail(self):
        (self.arm / universal.ENGINE / "module.py").write_text("different")
        with self.assertRaisesRegex(ValueError, "Not matching thin"):
            universal.plan(self.intel, self.arm, classify=self.classify)
    def test_missing_path_fails(self):
        (self.arm / universal.ENGINE / "module.py").unlink()
        with self.assertRaisesRegex(ValueError, "Only in one architecture"):
            universal.plan(self.intel, self.arm, classify=self.classify)
    def test_external_symlink_fails(self):
        (self.arm / universal.ENGINE / "bad").symlink_to("/tmp")
        with self.assertRaisesRegex(ValueError, "External symlink"):
            universal.plan(self.intel, self.arm, classify=self.classify)
