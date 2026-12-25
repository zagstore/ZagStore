"""Upgrade regression tests: Keychain items saved by the shipped 1.2.1 and 1.2.2
helpers, used by the new helper. Real helper binaries, disposable keychains only.

Every helper process is confined by the isolation library (isolate.c): it may
only use one keychain file under the test root, cannot show a macOS dialog, and
exits rather than touch a locked keychain. The harness proves the library is
loaded in each process. The user's login keychain is never opened.

Run by run-keychain-upgrade-tests.sh, which provides:
  ZAG_KEYCHAIN_TEST_ROOT     an empty directory for the disposable keychains
  ZAG_KEYCHAIN_TEST_SHIM     the built isolation library
  ZAG_KEYCHAIN_TEST_HELPERS  signer-1.2.1, signer-1.2.2 (shipped) and signer-new
"""
import io
import json
import os
import pathlib
import secrets
import subprocess
import sys
import time
import unittest
from unittest.mock import patch

HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent.parent))

from harness import Isolated  # noqa: E402

ROOT = os.environ.get("ZAG_KEYCHAIN_TEST_ROOT")
SHIM = os.environ.get("ZAG_KEYCHAIN_TEST_SHIM")
HELPERS = os.environ.get("ZAG_KEYCHAIN_TEST_HELPERS")
SESSION = "app.zagstore.desktop-installer.session.v1"
RECEIPTS = "app.zagstore.desktop-installer.v1"
PASSWORD = "test-pass"
SECRET = b'{"account":"test","token":"TOKEN-SECRET"}'


@unittest.skipUnless(ROOT and SHIM and HELPERS and sys.platform == "darwin",
                     "run through run-keychain-upgrade-tests.sh")
class KeychainUpgradeTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.iso = Isolated(ROOT, SHIM)
        cls.h = {name: pathlib.Path(HELPERS) / name for name in ("signer-1.2.1", "signer-1.2.2", "signer-new")}

    def setUp(self):
        self.keychain = self.iso.keychain("upgrade")

    def tearDown(self):
        subprocess.run(["security", "delete-keychain", str(self.keychain)], check=True)

    def run_helper(self, name, *args, data=None):
        started = time.monotonic()
        result = self.iso.run(self.h[name], self.keychain, *args, data=data)
        result.seconds = time.monotonic() - started
        return result

    def scope(self):
        return secrets.token_hex(32)

    # Items saved by the shipped helpers -------------------------------------------------

    def test_items_from_1_2_1_and_1_2_2_need_permission_once_and_are_never_damaged(self):
        for creator in ("signer-1.2.1", "signer-1.2.2"):
            with self.subTest(creator=creator):
                item = self.scope()
                self.assertEqual(self.run_helper(creator, "write-session", item, data=SECRET).returncode, 0)
                for operation in ("read-session", "delete-session"):
                    result = self.run_helper("signer-new", operation, item)
                    self.assertEqual(result.returncode, 4, operation + ": permission needed, not a failure")
                    self.assertLess(result.seconds, 10, operation + ": answered at once, never waiting")
                    self.assertEqual(result.stdout, b"")
                # Checking that it exists never needs permission (attributes only).
                self.assertEqual(self.run_helper("signer-new", "exists-session", item).returncode, 0)
                # The refused calls changed nothing: the old helper still reads its item.
                self.assertEqual(self.run_helper(creator, "read-session", item).stdout, SECRET)

    def test_receipts_and_signing_items_follow_the_same_rules(self):
        item = self.scope()
        self.assertEqual(self.run_helper("signer-1.2.2", "write", item, data=b"receipt").returncode, 0)
        self.assertEqual(self.run_helper("signer-new", "read", item).returncode, 4)
        self.assertEqual(self.run_helper("signer-1.2.2", "read", item).stdout, b"receipt")

    def test_permission_granted_once_then_every_access_is_silent(self):
        item = self.scope()
        # The state "Always Allow" leaves: the item's read list names both helpers.
        subprocess.run(["security", "add-generic-password", "-s", SESSION, "-a", item, "-w", "granted",
                        "-T", str(self.h["signer-1.2.2"]), "-T", str(self.h["signer-new"]), str(self.keychain)],
                       check=True, timeout=20)
        for _ in range(3):
            result = self.run_helper("signer-new", "read-session", item)
            self.assertEqual((result.returncode, result.stdout), (0, b"granted"))
        self.assertEqual(self.run_helper("signer-1.2.1", "read-session", item).returncode, 1,
                         "a helper that was never allowed stays refused")
        self.assertEqual(self.run_helper("signer-new", "delete-session", item).returncode, 0)
        self.assertEqual(self.run_helper("signer-new", "exists-session", item).returncode, 3)

    def test_permission_denied_in_the_dialog_is_reported_as_denied(self):
        # The isolation library refuses every dialog, so an interactive call
        # receives exactly what a "Deny" answer produces.
        item = self.scope()
        self.run_helper("signer-1.2.2", "write-session", item, data=SECRET)
        result = self.run_helper("signer-new", "read-session", item, "--interactive")
        self.assertEqual(result.returncode, 6)
        self.assertEqual(self.run_helper("signer-1.2.2", "read-session", item).stdout, SECRET)

    def test_locked_keychain_is_detected_before_any_item_is_touched(self):
        item = self.scope()
        self.run_helper("signer-new", "write-session", item, data=SECRET)
        subprocess.run(["security", "lock-keychain", str(self.keychain)], check=True)
        for operation in ("read-session", "write-session", "delete-session", "exists-session", "read", "write"):
            result = self.run_helper("signer-new", operation, item, data=b"x" if "write" in operation else None)
            self.assertEqual(result.returncode, 5, operation)
            self.assertNotIn("refused-locked", result.calls, operation + ": no item call on a locked keychain")
        subprocess.run(["security", "unlock-keychain", "-p", PASSWORD, str(self.keychain)], check=True)
        self.assertEqual(self.run_helper("signer-new", "read-session", item).stdout, SECRET, "nothing changed")

    def test_missing_items(self):
        item = self.scope()
        self.assertEqual(self.run_helper("signer-new", "read-session", item).returncode, 3)
        self.assertEqual(self.run_helper("signer-new", "exists-session", item).returncode, 3)
        self.assertEqual(self.run_helper("signer-new", "delete-session", item).returncode, 0, "already absent")

    def test_saving_over_an_old_session_keeps_its_protection(self):
        item = self.scope()
        self.run_helper("signer-1.2.2", "write-session", item, data=b"old")
        self.assertEqual(self.run_helper("signer-new", "write-session", item, data=SECRET).returncode, 0)
        self.assertEqual(self.run_helper("signer-1.2.2", "read-session", item).stdout, SECRET)
        self.assertEqual(self.run_helper("signer-new", "read-session", item).returncode, 4, "still protected")

    def test_apple_ids_are_isolated(self):
        first, second = self.scope(), self.scope()
        self.run_helper("signer-new", "write-session", first, data=b"first")
        self.run_helper("signer-new", "write-session", second, data=b"second")
        self.assertEqual(self.run_helper("signer-new", "delete-session", first).returncode, 0)
        self.assertEqual(self.run_helper("signer-new", "exists-session", first).returncode, 3)
        self.assertEqual(self.run_helper("signer-new", "read-session", second).stdout, b"second")

    def test_new_helper_items_are_silent_for_the_new_helper(self):
        item = self.scope()
        self.run_helper("signer-new", "write-session", item, data=SECRET)
        for _ in range(2):
            self.assertEqual(self.run_helper("signer-new", "read-session", item).stdout, SECRET)
        self.assertEqual(self.run_helper("signer-new", "delete-session", item).returncode, 0)
        self.assertEqual(self.run_helper("signer-new", "exists-session", item).returncode, 3)

    # The engine flow (desktop.Keychain) with the real new helper ---------------------------

    def engine(self, replies):
        """desktop.Keychain over the confined new helper, with a scripted app."""
        import desktop
        import ui_protocol
        log = pathlib.Path(ROOT) / ("engine-" + secrets.token_hex(4) + ".log")
        env = {"ZAG_TEST_ROOT": str(pathlib.Path(ROOT).resolve()), "ZAG_TEST_KEYCHAIN": str(self.keychain),
               "ZAG_TEST_LOG": str(log), "DYLD_INSERT_LIBRARIES": str(pathlib.Path(SHIM).resolve())}
        # Same launcher and environment the engine uses; prove confinement first.
        canary = subprocess.run([str(self.h["signer-new"]), "read-session", "not-a-scope"],
                                env={**os.environ, **env}, capture_output=True, timeout=30)
        self.assertEqual(canary.returncode, 1)
        self.assertEqual(log.read_text().splitlines()[:1], ["loaded"], "isolation library not loaded")
        wire = b"".join((json.dumps(r) + "\n").encode() for r in replies)
        events = io.BytesIO()
        channel = ui_protocol.Channel(input_stream=io.BytesIO(wire), event_stream=events, isolate_output=False)
        self.addCleanup(patch.dict(os.environ, env).stop)
        patch.dict(os.environ, env).start()
        self.addCleanup(setattr, desktop, "KEYCHAIN_APPROVE", desktop.KEYCHAIN_APPROVE)
        desktop.KEYCHAIN_APPROVE = channel.ask
        return desktop.Keychain(str(self.h["signer-new"])), events, log

    @staticmethod
    def sent(events):
        return [json.loads(line) for line in events.getvalue().splitlines()]

    def test_engine_explains_before_macos_asks_and_reports_denial(self):
        import desktop
        import ui_protocol
        item = self.scope()
        self.run_helper("signer-1.2.2", "write-session", item, data=SECRET)
        store, events, _ = self.engine([{"value": "KEYCHAIN"}])
        with self.assertRaises(desktop.KeychainUnavailable) as raised:
            store.read_session(item)
        self.assertEqual(str(raised.exception), ui_protocol.KEYCHAIN_DENIED)
        rows = self.sent(events)
        kinds = [(r["type"], r.get("phase")) for r in rows]
        prompt = kinds.index(("prompt", None))
        self.assertEqual(rows[prompt]["message"], ui_protocol.KEYCHAIN_EXPLAIN_PERMISSION)
        self.assertEqual(rows[prompt]["action"], "Continue")
        self.assertLess(prompt, kinds.index(("keychain", "waiting")), "explained before the dialog")
        self.assertLess(kinds.index(("keychain", "waiting")), kinds.index(("keychain", "finished")))
        outcomes = [r["keychain"] for r in rows if r["type"] == "auth_timeline" and r["phase"] == "keychain_access"]
        self.assertEqual(outcomes, ["permission_required", "denied"])
        self.assertNotIn(b"TOKEN-SECRET", events.getvalue())
        # Denied once: a second item in the same run is not asked again.
        with self.assertRaises(desktop.KeychainUnavailable):
            store.read_session(item)
        self.assertEqual(sum(r["type"] == "prompt" for r in self.sent(events)), 1)
        self.assertEqual(self.run_helper("signer-1.2.2", "read-session", item).stdout, SECRET, "nothing changed")

    def test_engine_cancel_in_zag_loader_never_opens_the_macos_dialog(self):
        import desktop
        import ui_protocol
        item = self.scope()
        self.run_helper("signer-1.2.2", "write-session", item, data=SECRET)
        store, events, log = self.engine([{"cancel": True}])
        with self.assertRaises(desktop.KeychainUnavailable) as raised:
            store.delete_session(item)
        self.assertEqual(str(raised.exception), ui_protocol.KEYCHAIN_CANCELLED)
        self.assertNotIn(("keychain", "waiting"), [(r["type"], r.get("phase")) for r in self.sent(events)])
        self.assertEqual(self.run_helper("signer-new", "exists-session", item).returncode, 0, "account unchanged")

    def test_engine_sign_out_succeeds_only_after_the_item_is_gone(self):
        import desktop
        item = self.scope()
        store, events, _ = self.engine([])
        store.write_session(item, SECRET)
        store.delete_session(item)
        self.assertEqual(self.run_helper("signer-new", "exists-session", item).returncode, 3)
        outcomes = [r["keychain"] for r in self.sent(events) if r["type"] == "auth_timeline"]
        self.assertEqual(outcomes, ["removed"])
        self.assertIsNone(store.read_session(item))

    def test_engine_locked_keychain_explains_and_cancel_keeps_state(self):
        import desktop
        import ui_protocol
        item = self.scope()
        self.run_helper("signer-new", "write-session", item, data=SECRET)
        subprocess.run(["security", "lock-keychain", str(self.keychain)], check=True)
        store, events, log = self.engine([{"cancel": True}])
        with self.assertRaises(desktop.KeychainUnavailable) as raised:
            store.delete_session(item)
        self.assertEqual(str(raised.exception), ui_protocol.KEYCHAIN_CANCELLED)
        prompts = [r["message"] for r in self.sent(events) if r["type"] == "prompt"]
        self.assertEqual(prompts, [ui_protocol.KEYCHAIN_EXPLAIN_LOCKED])
        self.assertNotIn("refused-locked", log.read_text())
        subprocess.run(["security", "unlock-keychain", "-p", PASSWORD, str(self.keychain)], check=True)
        self.assertEqual(self.run_helper("signer-new", "read-session", item).stdout, SECRET)

    def test_launch_status_never_asks(self):
        import desktop
        item_account = "person@example.com"
        self.run_helper("signer-1.2.2", "write-session", desktop.session_scope(item_account), data=SECRET)
        store, events, _ = self.engine([])
        desktop.KEYCHAIN_APPROVE = None  # session-status runs without the graphical transport
        status = desktop.local_session_status(store, item_account)
        self.assertEqual(status, {"account": item_account, "expires": None, "name": ""})
        self.assertEqual(events.getvalue(), b"")


if __name__ == "__main__":
    unittest.main()
