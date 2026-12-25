"""desktop.Keychain: quiet first, explained interactive repeat, precise outcomes.

A scripted stand-in replaces the helper (no Keychain is used). The real helper
and the shipped 1.2.1/1.2.2 helpers are covered by
tests/keychain/test_keychain_upgrade.py on disposable keychains.
"""
import io
import json
import os
import stat
import subprocess
import sys
import tempfile
import textwrap
import unittest
from unittest.mock import patch

import desktop
import ui_protocol
from ui_protocol import Channel

FAKE = textwrap.dedent('''\
    #!{python}
    import json, os, sys, time
    plan_path = os.environ["FAKE_KEYCHAIN_PLAN"]
    with open(plan_path) as handle:
        plan = json.load(handle)
    interactive = sys.argv[-1] == "--interactive"
    key = sys.argv[1] + (":interactive" if interactive else "")
    with open(plan_path + ".calls", "a") as log:
        log.write(key + "\\n")
    steps = plan.get(key, [[1, ""]])
    code, output = steps.pop(0) if len(steps) > 1 else steps[0]
    with open(plan_path, "w") as handle:
        json.dump(plan, handle)
    if interactive and plan.get("answer_after"):
        time.sleep(plan["answer_after"])  # the person is still typing in the dialog
    if sys.argv[1].startswith("write"):
        sys.stdin.buffer.read()
    sys.stdout.write(output)
    sys.exit(code)
''')


class KeychainTestBase(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.helper = os.path.join(self.directory.name, "helper")
        with open(self.helper, "w") as handle:
            handle.write(FAKE.format(python=sys.executable))
        os.chmod(self.helper, stat.S_IRWXU)
        self.plan_path = os.path.join(self.directory.name, "plan.json")
        self.addCleanup(patch.dict(os.environ, {"FAKE_KEYCHAIN_PLAN": self.plan_path}).stop)
        patch.dict(os.environ, {"FAKE_KEYCHAIN_PLAN": self.plan_path}).start()
        self.addCleanup(setattr, desktop, "KEYCHAIN_APPROVE", desktop.KEYCHAIN_APPROVE)

    def plan(self, **steps):
        with open(self.plan_path, "w") as handle:
            json.dump({key.replace("_i", ":interactive").replace("_", "-"): value for key, value in steps.items()},
                      handle)

    def calls(self):
        try:
            with open(self.plan_path + ".calls") as handle:
                return handle.read().split()
        except FileNotFoundError:
            return []

    def app(self, *replies):
        wire = b"".join((json.dumps(r) + "\n").encode() for r in replies)
        self.events = io.BytesIO()
        channel = Channel(input_stream=io.BytesIO(wire), event_stream=self.events, isolate_output=False)
        desktop.KEYCHAIN_APPROVE = channel.ask
        return desktop.Keychain(self.helper)

    def sent(self, kind=None):
        rows = [json.loads(line) for line in self.events.getvalue().splitlines()]
        return [r for r in rows if kind is None or r["type"] == kind]

    def outcomes(self):
        return [r["keychain"] for r in self.sent("auth_timeline") if r["phase"] == "keychain_access"]



@unittest.skipIf(os.name == "nt", "the macOS Keychain helper")
class KeychainFlowTests(KeychainTestBase):
    def test_accessible_items_never_prompt(self):
        self.plan(read_session=[[0, "SESSION"]])
        store = self.app()
        self.assertEqual(store.read_session("a" * 64), b"SESSION")
        self.assertEqual(self.calls(), ["read-session"])
        self.assertEqual(self.sent(), [])

    def test_permission_explained_then_granted(self):
        self.plan(read_session=[[4, ""]], read_session_i=[[0, "SESSION"]])
        store = self.app({"value": "KEYCHAIN"})
        self.assertEqual(store.read_session("a" * 64), b"SESSION")
        self.assertEqual(self.calls(), ["read-session", "read-session:interactive"])
        prompt = self.sent("prompt")
        self.assertEqual([p["message"] for p in prompt], [ui_protocol.KEYCHAIN_EXPLAIN_PERMISSION])
        self.assertEqual((prompt[0]["action"], prompt[0]["confirmation"]), ("Continue", "KEYCHAIN"))
        self.assertEqual([r["phase"] for r in self.sent("keychain")], ["waiting", "finished"])
        self.assertEqual(self.outcomes(), ["permission_required", "granted"])

    def test_one_explanation_per_run_for_several_old_items(self):
        self.plan(read_session=[[4, ""]], read_session_i=[[0, "S"]], read=[[4, ""]], read_i=[[0, "K"]])
        store = self.app({"value": "KEYCHAIN"})
        self.assertEqual(store.read_session("a" * 64), b"S")
        self.assertEqual(store.read("b" * 64), b"K")
        self.assertEqual(len(self.sent("prompt")), 1, "explained once; macOS asks per item")

    def test_cancel_in_zag_loader_never_opens_the_macos_dialog(self):
        self.plan(delete_session=[[4, ""]])
        store = self.app({"cancel": True})
        with self.assertRaises(desktop.KeychainUnavailable) as raised:
            store.delete_session("a" * 64)
        self.assertEqual(str(raised.exception), ui_protocol.KEYCHAIN_CANCELLED)
        self.assertEqual(self.calls(), ["delete-session"])
        self.assertEqual(self.outcomes(), ["permission_required", "cancelled"])

    def test_cancel_in_the_macos_dialog(self):
        self.plan(read_session=[[4, ""]], read_session_i=[[7, ""]])
        store = self.app({"value": "KEYCHAIN"})
        with self.assertRaises(desktop.KeychainUnavailable) as raised:
            store.read_session("a" * 64)
        self.assertEqual(str(raised.exception), ui_protocol.KEYCHAIN_CANCELLED)
        self.assertEqual(self.outcomes(), ["permission_required", "cancelled"])

    def test_denied_is_not_asked_again_in_the_same_run(self):
        self.plan(read_session=[[4, ""]], read_session_i=[[6, ""]], read=[[4, ""]])
        store = self.app({"value": "KEYCHAIN"})
        for call in (lambda: store.read_session("a" * 64), lambda: store.read("b" * 64)):
            with self.assertRaises(desktop.KeychainUnavailable) as raised:
                call()
            self.assertEqual(str(raised.exception), ui_protocol.KEYCHAIN_DENIED)
        self.assertEqual(self.calls(), ["read-session", "read-session:interactive", "read"])
        self.assertEqual(len(self.sent("prompt")), 1)

    def test_locked_keychain_explained_and_unlock_failure_reported(self):
        self.plan(write_session=[[5, ""]], write_session_i=[[5, ""]])
        store = self.app({"value": "KEYCHAIN"})
        with self.assertRaises(desktop.KeychainUnavailable) as raised:
            store.write_session("a" * 64, b"SESSION")
        self.assertEqual(str(raised.exception), ui_protocol.KEYCHAIN_LOCKED)
        self.assertEqual([p["message"] for p in self.sent("prompt")], [ui_protocol.KEYCHAIN_EXPLAIN_LOCKED])
        self.assertEqual(self.outcomes(), ["locked", "locked"])

    def test_reported_timeout_dialog_answer_is_never_cut_off(self):
        # 1.2.3 (8) e011269b: Sign Out killed the helper after 120 s while macOS
        # waited for a Keychain answer (TimeoutExpired at desktop.py:99). The quiet
        # call cannot wait for a person; the explained repeat is never timed out.
        self.plan(delete_session=[[4, ""]], delete_session_i=[[0, ""]], exists_session=[[3, ""]], answer_after=4)
        store = self.app({"value": "KEYCHAIN"})
        with patch.object(desktop, "KEYCHAIN_QUIET_TIMEOUT", 3):
            store.delete_session("a" * 64)
        self.assertEqual(self.calls(), ["delete-session", "delete-session:interactive", "exists-session"])
        self.assertEqual(self.outcomes(), ["permission_required", "granted", "removed"])

    def test_sign_out_reports_success_only_when_the_item_is_gone(self):
        self.plan(delete_session=[[0, ""]], exists_session=[[0, ""]])
        store = self.app()
        with self.assertRaises(ValueError) as raised:
            store.delete_session("a" * 64)
        self.assertEqual(str(raised.exception), ui_protocol.KEYCHAIN_NOT_REMOVED)
        self.assertEqual(self.outcomes(), ["still_present"])

    def test_without_the_app_nothing_is_interactive(self):
        self.plan(read_session=[[4, ""]])
        desktop.KEYCHAIN_APPROVE = None
        with self.assertRaises(desktop.KeychainUnavailable):
            desktop.Keychain(self.helper).read_session("a" * 64)
        self.assertEqual(self.calls(), ["read-session"])
        self.assertEqual(desktop.local_session_status(desktop.Keychain(self.helper), "person@example.com"),
                         {"account": "person@example.com", "expires": None, "name": ""})

    def test_other_failures_keep_their_messages(self):
        self.plan(read_session=[[1, ""]], delete_session=[[1, ""]])
        store = self.app()
        with self.assertRaisesRegex(ValueError, "^Could not read saved Apple ID session$"):
            store.read_session("a" * 64)
        with self.assertRaisesRegex(ValueError, "^Keychain session deletion failed$"):
            store.delete_session("a" * 64)
        self.assertEqual(self.sent("prompt"), [])

    def test_timeline_carries_no_secret(self):
        self.plan(read_session=[[4, ""]], read_session_i=[[0, "TOKEN-SECRET"]])
        store = self.app({"value": "KEYCHAIN"})
        store.read_session("a" * 64)
        wire = self.events.getvalue()
        self.assertNotIn(b"TOKEN-SECRET", wire)
        self.assertNotIn(b"a" * 64, wire, "not even the item scope")


NO_NETWORK = "import socket\n" \
    "def _refuse(*a, **k):\n    raise OSError('network disabled for the sign-out test')\n" \
    "socket.socket.connect = socket.socket.connect_ex = _refuse\n" \
    "socket.create_connection = socket.getaddrinfo = socket.gethostbyname = _refuse\n"


@unittest.skipIf(os.name == "nt", "the macOS Keychain helper")
class SignOutEngineTests(KeychainTestBase):
    """zag_loader.py sign-out end to end: local only, success only when removed."""

    def engine(self, *replies):
        packaged = os.path.join(self.directory.name, "helpers")
        os.makedirs(os.path.join(packaged, "lib"))
        for name in ("release", "handoff", "zag_desktop", "zag-desktop-anisette", "openssl"):
            path = os.path.join(packaged, name)
            with open(path, "w") as handle:
                handle.write("#!/bin/sh\nexit 99\n")  # never needed for sign-out
            os.chmod(path, 0o700)
        os.link(self.helper, os.path.join(packaged, "zag-desktop-signer"))
        for name in ("libssl.3.dylib", "libcrypto.3.dylib"):
            open(os.path.join(packaged, "lib", name), "w").close()
        site = os.path.join(self.directory.name, "site")
        os.makedirs(site)
        with open(os.path.join(site, "sitecustomize.py"), "w") as handle:
            handle.write(NO_NETWORK)
        env = {**os.environ, "PYTHONPATH": site, "PYTHONDONTWRITEBYTECODE": "1"}
        engine = os.path.join(os.path.dirname(os.path.abspath(desktop.__file__)), "zag_loader.py")
        wire = "".join(json.dumps(r) + "\n" for r in replies)
        result = subprocess.run([sys.executable, "-B", engine, "--precompiled-helpers", packaged, "--ui-pipe",
                                 "sign-out", "--account", "person@example.com"],
                                input=wire, text=True, capture_output=True, env=env, timeout=120)
        rows = [json.loads(line) for line in result.stdout.splitlines() if line.startswith("{")]
        return result, rows

    def test_sign_out_is_local_and_confirmed(self):
        self.plan(delete_session=[[0, ""]], exists_session=[[3, ""]])
        result, rows = self.engine()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn({"signed_out": "person@example.com"}, [r.get("result") for r in rows])
        self.assertEqual(self.calls(), ["delete-session", "exists-session"])
        self.assertIn("removed", [r.get("keychain") for r in rows])
        self.assertNotIn("network disabled", result.stderr)

    def test_sign_out_cancelled_at_the_explanation_keeps_the_account(self):
        self.plan(delete_session=[[4, ""]])
        result, rows = self.engine({"cancel": True})
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn({"signed_out": "person@example.com"}, [r.get("result") for r in rows])
        errors = [r["message"] for r in rows if r["type"] == "error"]
        self.assertEqual(len(errors), 1)
        self.assertTrue(errors[0].startswith(ui_protocol.KEYCHAIN_CANCELLED + " Diagnostics: "), errors[0])
        self.assertNotIn("Unexpected Zag Loader engine failure", errors[0])
        self.assertEqual(self.calls(), ["delete-session"])

    def test_sign_out_not_reported_while_the_item_remains(self):
        self.plan(delete_session=[[0, ""]], exists_session=[[0, ""]])
        result, rows = self.engine()
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn({"signed_out": "person@example.com"}, [r.get("result") for r in rows])
        errors = [r["message"] for r in rows if r["type"] == "error"]
        self.assertEqual(len(errors), 1)
        self.assertTrue(errors[0].startswith(ui_protocol.KEYCHAIN_NOT_REMOVED + " Diagnostics: "), errors[0])
        self.assertNotIn("Unexpected Zag Loader engine failure", errors[0])


if __name__ == "__main__":
    unittest.main()
