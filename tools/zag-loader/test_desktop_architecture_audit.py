"""Regression tests for architecture gating, using mocked macOS tool output."""
import contextlib
import importlib.util
import io
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location("architecture_audit", Path(__file__).with_name("audit-desktop-architectures.py"))
audit = importlib.util.module_from_spec(spec)
spec.loader.exec_module(audit)

class ArchitectureAuditTests(unittest.TestCase):
    def check_bundle(self, slices, required=(), fail=False, contents={}):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            for name in slices:
                (root / name).write_bytes(contents.get(name, b""))
            def run(args, **kwargs):
                name = Path(args[-1]).name
                if args[0].endswith("/file"):
                    return subprocess.CompletedProcess(args, 0, "Mach-O executable", "")
                return subprocess.CompletedProcess(args, int(fail), slices[name], "")
            with patch.object(audit.subprocess, "run", side_effect=run), contextlib.redirect_stdout(io.StringIO()):
                return audit.audit(root, required)

    def test_native_intel_candidate(self):
        self.assertEqual(self.check_bundle({"main":"x86_64", "helper":"arm64 x86_64"}, ("x86_64",)), 0)

    def test_reject_wrong_native_helper(self):
        self.assertEqual(self.check_bundle({"main":"arm64", "helper":"x86_64"}, ("arm64",)), 1)

    def test_shared_feed_requires_both_slices(self):
        self.assertEqual(self.check_bundle({"main":"arm64 x86_64", "python":"x86_64"}, ("arm64","x86_64")), 1)
        self.assertEqual(self.check_bundle({"main":"arm64 x86_64", "python":"x86_64 arm64"}, ("arm64","x86_64")), 0)

    def test_reject_test_only_fault_injection_in_any_slice(self):
        self.assertEqual(self.check_bundle({"main":"arm64 x86_64", "zag-usb":"arm64 x86_64"}, ("arm64","x86_64"),
                                           contents={"zag-usb": b"\0ZAG_PAIRING_FAULT\0"}), 1)
        self.assertEqual(self.check_bundle({"main":"arm64 x86_64", "zag-usb":"arm64 x86_64"}, ("arm64","x86_64"),
                                           contents={"zag-usb": b"\0pairing-check\0"}), 0)

    def test_audit_tool_failure_is_closed(self):
        self.assertEqual(self.check_bundle({"main":"arm64"}, ("arm64",), fail=True), 1)

    def test_report_only_does_not_reject_thin_candidate(self):
        self.assertEqual(self.check_bundle({"main":"x86_64"}), 0)

if __name__ == "__main__":
    unittest.main()
