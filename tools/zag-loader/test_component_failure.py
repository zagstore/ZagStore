"""A signed component that fails verification is reported by stage, path
inside the app, exit code and fixed tool phrases only (Zag Loader 1.0.1)."""
import importlib.util
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import ui_protocol  # noqa: E402

spec = importlib.util.spec_from_file_location("artifact_validation", HERE.parent.parent / "scripts/zag-personal-ota.py")
artifact = importlib.util.module_from_spec(spec)
spec.loader.exec_module(artifact)
message = ui_protocol.Channel.component_message


class ComponentFailure(unittest.TestCase):
    def test_strict_validation_failure_is_named(self):
        error = artifact.ComponentCheckFailure(
            "Verify Mach-O executable", "Payload/Dopamine.app/Frameworks/Titan.framework/Frameworks/libjailbreak.dylib",
            "codesign", 1, ["main executable failed strict validation"])
        self.assertEqual(message(error),
                         "Signature verification failed for Payload/Dopamine.app/Frameworks/Titan.framework/Frameworks/"
                         "libjailbreak.dylib (exit 1): main executable failed strict validation. Nothing was installed. "
                         "The signed copy was rejected before installation.")
        self.assertIsInstance(error, ValueError)

    def test_unexpected_fields_are_dropped(self):
        class Forged:
            component_check = True
            stage = "token=abc123"
            component = "/Users/someone/private.p12"
            code = 10 ** 6
            details = ["password=hunter2", "-----BEGIN PRIVATE KEY-----", "code object is not signed at all"]
        text = message(Forged())
        for secret in ("abc123", "/Users", "private.p12", "hunter2", "PRIVATE KEY", "1000000"):
            self.assertNotIn(secret, text)
        self.assertIn("code object is not signed at all", text)
        self.assertTrue(text.startswith("A signed component check failed:"))

    def test_parent_directory_paths_are_dropped(self):
        error = artifact.ComponentCheckFailure("Verify Mach-O executable", "Payload/../../etc/passwd", "codesign", 1, [])
        self.assertNotIn("passwd", message(error))
        self.assertIn("no recognised detail", message(error))

    @unittest.skipUnless(sys.platform == "darwin", "needs codesign")
    def test_command_raises_component_failure(self):
        with tempfile.TemporaryDirectory() as scratch:
            path = Path(scratch) / "not-signed.dylib"
            path.write_bytes(b"\xcf\xfa\xed\xfe" + b"\0" * 60)
            with self.assertRaises(artifact.ComponentCheckFailure) as caught:
                artifact.command("codesign", "--verify", "--strict", str(path),
                                 stage="Verify Mach-O executable", component=Path("Payload/X.app/not-signed.dylib"))
            self.assertEqual(caught.exception.component, "Payload/X.app/not-signed.dylib")
            self.assertNotIn(scratch, message(caught.exception))

    @unittest.skipUnless(os.environ.get("ZAG_ZSIGN_FAT_SAMPLE"), "set ZAG_ZSIGN_FAT_SAMPLE to a rejected universal library")
    def test_reproduced_zsign_output(self):
        with self.assertRaises(artifact.ComponentCheckFailure) as caught:
            artifact.command("codesign", "--verify", "--strict", os.environ["ZAG_ZSIGN_FAT_SAMPLE"],
                             stage="Verify Mach-O executable", component=Path("Payload/Sample.app/Frameworks/lib.dylib"))
        self.assertIn("main executable failed strict validation", message(caught.exception))


if __name__ == "__main__":
    unittest.main()
