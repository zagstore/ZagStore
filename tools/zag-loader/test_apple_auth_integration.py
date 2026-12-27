"""End-to-end production sign-in path, offline.

Real: AppIDInventory and its engine subprocess protocol, NativeAnisette and
its helper subprocess IPC (identity, headers, provision, login with the code
exchange), the UI Channel with an app-side responder thread (prompts and the
credential relay), BrokerStore over that relay, timeline validation, history
persistence, session validation and the UI error rendering.
Simulated: Apple (inside a stand-in helper executable), the engine binary
(a stand-in speaking the engine's event protocol) and the broker's Keychain
side (FakeBroker). No network, no Keychain."""
import base64
import contextlib
import hashlib
import io
import json
import os
import re
import sys
import tempfile
import textwrap
import threading
import time
import unittest
from pathlib import Path
from unittest import mock

import auth_history
import desktop
import ui_protocol
from test_credential_relay import FakeBroker

EMAIL = "user@example.com"
TEAM = "ABCDE12345"

HELPER = r'''
import base64, hashlib, json, os, sys
log = os.environ["FAKE_LOG"]
def note(**entry):
    with open(log, "a") as handle:
        handle.write(json.dumps(entry) + "\n")
def out(value):
    sys.stdout.write(json.dumps(value) + "\n"); sys.stdout.flush()
mode = sys.argv[1]
headers = {"X-Apple-I-MD": "synthetic", "X-Apple-I-MD-M": "synthetic", "X-Apple-I-MD-LU": "synthetic",
           "X-Apple-I-MD-RINFO": "17106176", "X-Mme-Device-Id": "00000000-0000-0000-0000-000000000000",
           "X-Apple-I-Client-Time": "2026-12-26T00:00:00Z", "X-Apple-I-TimeZone": "UTC", "X-Apple-Locale": "en_US"}
if mode == "identity":
    state = sys.stdin.buffer.read()
    classification = "new" if not state else "genuine" if state.startswith(b"fresh-profile-") else "legacy"
    out({"profile_format": classification, "identity": {"X-MMe-Client-Info": "<MacBookPro13,3> <Mac OS X;26.6;25F84> <com.apple.AuthKit/1 (com.apple.akd/1.0)>"}})
elif mode in ("headers", "provision"):
    state = sys.stdin.buffer.read()
    note(mode=mode, state=hashlib.sha256(state).hexdigest())
    if mode == "provision":
        out({"state": base64.b64encode(b"fresh-profile-" + os.urandom(4).hex().encode()).decode(), "headers": headers,
             "trace": "lookup 200 (text/x-xml-plist, 1 B, new, http/1.1, tx 1, 5 ms) > start-provisioning 200 > finish-provisioning 200"})
    else:
        out({"headers": headers})
elif mode == "login":
    request = json.loads(sys.stdin.readline())
    note(mode="login", state=hashlib.sha256(base64.b64decode(request["state"])).hexdigest(),
         password=bool(request["password"]))
    scenario = os.environ["FAKE_SCENARIO"]
    if scenario.startswith("rejected"):
        stage = "init" if scenario == "rejected-init" else "complete"
        out({"result": "rejected", "apple_code": -29004,
             "trace": "lookup 200 > init 200" + (" > complete 200" if stage == "complete" else "")})
    elif scenario == "unreachable":
        out({"result": "failed", "trace": "lookup 200 > init no-response"})
    else:
        out({"event": "code", "retry": False, "method": "trusted_device", "phones": []})
        reply = json.loads(sys.stdin.readline())
        note(mode="code-reply", reply=sorted(reply))
        if reply.get("code") == "123456":
            out({"result": "session", "trace": "lookup 200 > init 200 > complete 200 > verify-code 200 > restart",
                 "session": {"account_id": "000123", "token": "synthetic token", "expires_at_ms": int(1000 * (__import__("time").time() + 86400))}})
        else:
            out({"result": "cancelled", "trace": "lookup 200 > init 200 > complete 200"})
'''

ENGINE = r'''
import json, os, sys
def ask(event):
    sys.stdout.write(json.dumps(event) + "\n"); sys.stdout.flush()
    return json.loads(sys.stdin.readline())
ask({"event": "configuration"})
ask({"event": "native_identity"})
ask({"event": "native_headers", "prepare": True})
session = ask({"event": "saved_session"})
assert isinstance(session, dict) and session["token"], session
if os.environ.get("FAKE_SCENARIO") == "developer-rejected":
    ask({"event": "session_rejected"})
    sys.exit(1)
ask({"event": "team", "account": session["accountID"], "teams": [{"id": "ABCDE12345", "name": "Example Person"}]})
ask({"event": "session_validated", "session": session})
'''


class App(threading.Thread):
    """The macOS app's side of the private pipe: answers prompts as a person
    would and relays credential requests to the broker, as ZagLoaderApp does."""

    def __init__(self, events, replies, broker, code, confirm_repair=True):
        super().__init__(daemon=True)
        self.events, self.replies, self.broker, self.code = events, replies, broker, code
        self.seen = []
        self.confirm_repair = confirm_repair

    def answer(self, value):
        self.replies.write((json.dumps(value) + "\n").encode())
        self.replies.flush()

    def run(self):
        for line in self.events:
            event = json.loads(line)
            self.seen.append(event)
            if event.get("type") == "credential":
                self.answer({"credential": self.broker(event["request"])})
            elif event.get("type") == "prompt":
                message = event["message"]
                if message.startswith("Apple ID session credentials"):
                    self.answer({"value": json.dumps({"email": EMAIL, "password": "pw", "keep": True})})
                elif event.get("confirmation") == "REPAIR-ADI" and not self.confirm_repair:
                    self.answer({"cancel": True})
                elif event.get("confirmation"):
                    self.answer({"value": event["confirmation"]})
                elif self.code is None:
                    self.answer({"cancel": True})
                else:
                    self.answer({"value": self.code})


class ProductionSignInTests(unittest.TestCase):
    def setUp(self):
        self.home = tempfile.TemporaryDirectory()
        root = Path(self.home.name)
        self.log = root / "helper.log"
        for name, body in (("zag-desktop-anisette", HELPER), ("zag_desktop", ENGINE)):
            path = root / name
            path.write_text(f"#!{sys.executable} -I\n" + textwrap.dedent(body))
            path.chmod(0o755)
        self.helper, self.engine = str(root / "zag-desktop-anisette"), str(root / "zag_desktop")
        self.history = str(root / auth_history.FILE_NAME)

    def tearDown(self):
        self.home.cleanup()

    def helper_calls(self):
        if not self.log.exists():
            return []
        return [json.loads(line) for line in self.log.read_text().splitlines()]

    def sign_in(self, broker, scenario, code="123456", *, repair=False, confirm_repair=True):
        with contextlib.ExitStack() as streams:
            app_read, engine_write = os.pipe()
            engine_read, app_write = os.pipe()
            events = streams.enter_context(os.fdopen(app_read, "rb"))
            replies = streams.enter_context(os.fdopen(app_write, "wb"))
            channel = ui_protocol.Channel(input_stream=streams.enter_context(os.fdopen(engine_read, "rb")),
                                          event_stream=streams.enter_context(os.fdopen(engine_write, "wb")), isolate_output=False)
            channel.persistent_sessions = True
            app = App(events, replies, broker, code, confirm_repair)
            app.start()
            try:
                store = desktop.BrokerStore(channel.credential)
                portal = desktop.AppIDInventory(store, "openssl", lambda teams: teams[0]["id"], channel.ask, self.helper,
                                                authentication_only=True, repair_profile=repair)
                error = None
                with mock.patch.dict(os.environ, {"ZAG_AUTH_HISTORY": self.history, "FAKE_LOG": str(self.log),
                                                  "FAKE_SCENARIO": scenario}), \
                        mock.patch.object(desktop, "TIMELINE_ENABLED", True), \
                        mock.patch.object(desktop, "APPLE_AUTH_SIGN_IN", True), \
                        mock.patch.object(desktop, "ADI_DIAGNOSTICS", False), \
                        mock.patch.object(desktop, "KEYCHAIN_APPROVE", channel.ask):
                    try:
                        portal.run(self.engine)
                    except (ValueError, OSError) as raised:
                        error = raised
                        # As zag_loader.main reports a failure to the interface.
                        if isinstance(raised, ui_protocol.AppleFailure):
                            channel.apple_failure(raised)
                        else:
                            channel.failure(str(raised), error=raised)
            finally:
                channel.events.close()   # signal EOF to the app before joining
                app.join(5)
                self.assertFalse(app.is_alive(), "Synthetic UI responder did not stop")
        timeline = [e for e in app.seen if e.get("type") == "auth_timeline"]
        history = [json.loads(line) for line in Path(self.history).read_text().splitlines()] if Path(self.history).exists() else []
        return portal, error, app.seen, timeline, history

    def phases(self, timeline):
        return [e["phase"] for e in timeline]

    def assert_localised(self, event):
        catalogue = (Path(__file__).parent / "Localizations/en.lproj/Localizable.strings").read_text(encoding="utf-8")
        for part in event.get("parts", []):
            if isinstance(part, dict) and "template" in part:
                self.assertIn(json.dumps(part["template"], ensure_ascii=False)[1:-1], catalogue)

    # --- fresh provisioning, existing profile, saved session --------------------

    def test_fresh_profile_signs_in_with_the_provisioned_state_and_saves_the_session(self):
        broker = FakeBroker(protected={("item", desktop.scope("anisette", "clean-room-mac-legacy-v1", EMAIL))})
        portal, error, seen, timeline, history = self.sign_in(broker, "session")
        self.assertIsNone(error)
        calls = self.helper_calls()
        self.assertEqual([c["mode"] for c in calls], ["provision", "login", "code-reply"])
        item = desktop.scope("anisette", "clean-room-mac-legacy-v1", EMAIL)
        stored = broker.vault[("item", item)]
        self.assertEqual(calls[1]["state"], hashlib.sha256(stored).hexdigest())      # login used the provisioned profile
        self.assertEqual(calls[2]["reply"], ["code"])
        signed = [e for e in timeline if e["phase"] == "apple_signed_in"][0]
        self.assertEqual(signed["trace"], "lookup 200 > srp-init 200 > srp-complete 200 > code-submission 200")
        self.assertIn(("session", desktop.session_scope(EMAIL)), broker.vault)          # saved through the relay
        self.assertTrue(portal.session_finalized)
        self.assertEqual([{k: v for k, v in e.items() if k not in ("at", "run")} for e in history], timeline)
        self.assertNotIn("pw", json.dumps(seen))

    def test_existing_profile_is_used_without_provisioning(self):
        item = desktop.scope("anisette", "clean-room-mac-legacy-v1", EMAIL)
        broker = FakeBroker()
        broker.vault[("item", item)] = b"existing-profile"
        _, error, _, timeline, _ = self.sign_in(broker, "session")
        self.assertIsNone(error)
        calls = self.helper_calls()
        self.assertEqual([c["mode"] for c in calls], ["headers", "login", "code-reply"])
        self.assertEqual(calls[0]["state"], calls[1]["state"])
        self.assertEqual(calls[1]["state"], hashlib.sha256(b"existing-profile").hexdigest())
        self.assertNotIn("adi_provision_started", self.phases(timeline))

    def test_saved_session_is_reused_without_signing_in(self):
        item = desktop.scope("anisette", "clean-room-mac-legacy-v1", EMAIL)
        broker = FakeBroker()
        broker.vault[("item", item)] = b"existing-profile"
        session = {"account": EMAIL, "accountID": "000123", "token": "saved token", "expires": int(time.time()) + 86400}
        broker.vault[("session", desktop.session_scope(EMAIL))] = json.dumps(session).encode()
        _, error, _, timeline, _ = self.sign_in(broker, "rejected-init")
        self.assertIsNone(error)
        self.assertNotIn("login", [c["mode"] for c in self.helper_calls()])
        self.assertIn({"phase": "session_restore_requested", "state": "found"},
                      [{k: e.get(k) for k in ("phase", "state")} for e in timeline])

    def repair_fixture(self):
        item = desktop.scope("anisette", "clean-room-mac-legacy-v1", EMAIL)
        old = b"existing-profile"
        broker = FakeBroker()
        broker.vault[("item", item)] = old
        archive = desktop.scope("mac-adi-legacy-archive-v1", item, hashlib.sha256(old).hexdigest())
        return broker, item, old, archive

    def test_normal_sign_in_repairs_exact_previously_rejected_legacy_profile(self):
        broker, item, old, archive = self.repair_fixture()
        marker = desktop.scope("mac-adi-rejected-profile-v1", item, hashlib.sha256(old).hexdigest())
        _, failure, _, _, _ = self.sign_in(broker, "rejected-init")
        self.assertIsInstance(failure, ui_protocol.AppleFailure)
        self.assertEqual(broker.vault[("item", marker)], b"srp-init:-29004")
        self.assertEqual(broker.vault[("item", item)], old)
        self.assertEqual([x["mode"] for x in self.helper_calls()], ["headers", "login"])
        self.log.unlink()
        portal, error, seen, timeline, _ = self.sign_in(broker, "session")
        self.assertIsNone(error)
        self.assertTrue(portal.native.repair_promoted)
        self.assertNotIn("REPAIR-ADI", [e.get("confirmation") for e in seen])
        self.assertIn("adi_consent_automatic", self.phases(timeline))
        self.assertEqual([x["mode"] for x in self.helper_calls()], ["provision", "login", "code-reply"])
        self.assertEqual(broker.vault[("item", archive)], old)

    def test_automatic_recovery_rejection_does_not_retry_or_remove_original(self):
        broker, item, old, archive = self.repair_fixture()
        marker = desktop.scope("mac-adi-rejected-profile-v1", item, hashlib.sha256(old).hexdigest())
        broker.vault[("item", marker)] = b"srp-init:-29004"
        _, failure, _, _, _ = self.sign_in(broker, "rejected-init")
        self.assertIsInstance(failure, ui_protocol.AppleFailure)
        self.assertEqual([x["mode"] for x in self.helper_calls()], ["provision", "login"])
        self.assertEqual(broker.vault[("item", item)], old)
        self.assertNotIn(("item", archive), broker.vault)
        # Even after the account cooldown expires, automatic repair is not
        # attempted twice for the same rejected profile.
        broker.vault[("item", desktop.scope("mac-adi-repair-attempt-v1", item))] = str(int(time.time()) - 90000).encode()
        _, failure, _, _, _ = self.sign_in(broker, "session")
        self.assertIsInstance(failure, ValueError)
        self.assertIn("already attempted", str(failure))
        self.assertEqual([x["mode"] for x in self.helper_calls()], ["provision", "login"])

    def test_previous_rejection_does_not_apply_to_other_profile_or_valid_session(self):
        for saved in (False, True):
            with self.subTest(saved=saved):
                broker, item, old, archive = self.repair_fixture()
                marker = desktop.scope("mac-adi-rejected-profile-v1", item, hashlib.sha256(old).hexdigest())
                broker.vault[("item", marker)] = b"srp-init:-29004"
                self.log.unlink(missing_ok=True)
                if saved:
                    session = {"account": EMAIL, "accountID": "000123", "token": "saved token", "expires": int(time.time()) + 86400}
                    broker.vault[("session", desktop.session_scope(EMAIL))] = json.dumps(session).encode()
                else:
                    broker.vault[("item", item)] = b"different-profile"
                portal, error, _, _, _ = self.sign_in(broker, "session")
                self.assertIsNone(error)
                self.assertFalse(portal.native.repair_requested)
                self.assertNotIn("provision", [x["mode"] for x in self.helper_calls()])
                self.assertNotIn(("item", archive), broker.vault)

    def test_complete_rejection_and_genuine_rejection_do_not_mark_for_repair(self):
        for scenario, state in (("rejected-complete", b"existing-profile"), ("rejected-init", b"fresh-profile-existing")):
            with self.subTest(scenario=scenario, state=state):
                broker, item, _, _ = self.repair_fixture()
                broker.vault[("item", item)] = state
                _, error, _, _, _ = self.sign_in(broker, scenario)
                self.assertIsInstance(error, ui_protocol.AppleFailure)
                marker = desktop.scope("mac-adi-rejected-profile-v1", item, hashlib.sha256(state).hexdigest())
                self.assertNotIn(("item", marker), broker.vault)

    def test_repair_promotes_only_after_developer_validation(self):
        broker, item, old, archive = self.repair_fixture()
        portal, error, seen, timeline, _ = self.sign_in(broker, "session", repair=True)
        self.assertIsNone(error)
        self.assertTrue(portal.session_finalized)
        self.assertTrue(portal.native.repair_promoted)
        self.assertEqual(broker.vault[("item", archive)], old)
        self.assertTrue(broker.vault[("item", item)].startswith(b"fresh-profile-"))
        self.assertEqual([x["mode"] for x in self.helper_calls()], ["provision", "login", "code-reply"])
        self.assertEqual(sum(e.get("confirmation") == "REPAIR-ADI" for e in seen), 1)
        writes = [e["scope"] for e in broker.requests if e["op"] == "put"]
        self.assertLess(writes.index(archive), writes.index(item))

    def test_repair_rejection_keeps_original_no_retry(self):
        broker, item, old, archive = self.repair_fixture()
        _, error, _, _, _ = self.sign_in(broker, "rejected-init", repair=True)
        self.assertIsInstance(error, ui_protocol.AppleFailure)
        self.assertEqual(broker.vault[("item", item)], old)
        self.assertNotIn(("item", archive), broker.vault)
        self.assertEqual([x["mode"] for x in self.helper_calls()], ["provision", "login"])
        _, error, _, _, _ = self.sign_in(broker, "session", repair=True)
        self.assertIsInstance(error, ValueError)
        self.assertEqual([x["mode"] for x in self.helper_calls()], ["provision", "login"])

    def test_repair_cancellation_never_provisions(self):
        broker, item, old, archive = self.repair_fixture()
        _, error, _, _, _ = self.sign_in(broker, "session", repair=True, confirm_repair=False)
        self.assertIsInstance(error, ui_protocol.PromptCancelled)
        self.assertEqual(broker.vault, {("item", item): old})
        self.assertEqual(self.helper_calls(), [])

    def test_repair_developer_rejection_no_promotion(self):
        broker, item, old, archive = self.repair_fixture()
        _, error, _, _, _ = self.sign_in(broker, "developer-rejected", repair=True)
        self.assertIsInstance(error, ui_protocol.AppleFailure)
        self.assertEqual(broker.vault[("item", item)], old)
        self.assertNotIn(("item", archive), broker.vault)
        self.assertEqual([x["mode"] for x in self.helper_calls()], ["provision", "login", "code-reply"])

    def test_repair_archive_failure_preserves_active_profile(self):
        broker, item, old, archive = self.repair_fixture()
        call = broker.__call__
        class ArchiveFailure:
            def __call__(self, request):
                if request["op"] == "put" and request["scope"] == archive:
                    return {"status": 1}
                return call(request)
        # The existing app responder accepts a callable broker.
        failing = ArchiveFailure()
        _, error, _, _, _ = self.sign_in(failing, "session", repair=True)
        self.assertIsInstance(error, ValueError)
        self.assertEqual(broker.vault[("item", item)], old)

    def test_repair_with_saved_session_refuses_without_changing_it(self):
        broker, item, old, archive = self.repair_fixture()
        key = ("session", desktop.session_scope(EMAIL))
        session = {"account": EMAIL, "accountID": "000123", "token": "saved token", "expires": int(time.time()) + 86400}
        broker.vault[key] = json.dumps(session).encode()
        before = dict(broker.vault)
        _, error, _, _, _ = self.sign_in(broker, "session", repair=True)
        self.assertIsInstance(error, ValueError)
        self.assertEqual(broker.vault, before)
        self.assertEqual(self.helper_calls(), [])

    def test_repair_refuses_genuine_or_missing_without_provisioning(self):
        for state in (None, b"fresh-profile-existing"):
            with self.subTest(state=state):
                broker, item, old, archive = self.repair_fixture()
                if state is None:
                    del broker.vault[("item", item)]
                else:
                    broker.vault[("item", item)] = state
                before = dict(broker.vault)
                _, error, _, _, _ = self.sign_in(broker, "session", repair=True)
                self.assertIsInstance(error, ValueError)
                self.assertEqual(broker.vault, before)
                self.assertEqual(self.helper_calls(), [])

    # --- rejection, cancellation, network ---------------------------------------

    def test_rejection_at_srp_init_is_reported_with_stage_code_trace_and_guidance(self):
        item = desktop.scope("anisette", "clean-room-mac-legacy-v1", EMAIL)
        broker = FakeBroker()
        broker.vault[("item", item)] = b"existing-profile"
        _, error, seen, timeline, history = self.sign_in(broker, "rejected-init")
        self.assertIsInstance(error, ui_protocol.AppleFailure)
        self.assertEqual((error.stage, error.code, error.trace),
                         ("Apple sign-in or verification", -29004, "lookup 200 > srp-init 200"))
        rejected = [e for e in timeline if e["phase"] == "apple_rejected"][0]
        self.assertEqual((rejected["code"], rejected["stage"], rejected["trace"]),
                         (-29004, "Apple sign-in or verification", "lookup 200 > srp-init 200"))
        self.assertIn(rejected, [{k: v for k, v in e.items() if k not in ("at", "run")} for e in history])
        shown = [e for e in seen if e.get("type") == "error"][0]
        self.assertIn("first step, before checking the password", shown["message"])
        self.assertIn("-29004", shown["message"])
        self.assertNotIn("Unexpected Zag Loader engine failure", shown["message"])
        self.assert_localised(shown)
        self.assertNotIn(("session", desktop.session_scope(EMAIL)), broker.vault)
        self.assertEqual(broker.vault[("item", item)], b"existing-profile")                # profile kept as it was

    def test_rejection_after_srp_complete_does_not_claim_the_first_step(self):
        item = desktop.scope("anisette", "clean-room-mac-legacy-v1", EMAIL)
        broker = FakeBroker()
        broker.vault[("item", item)] = b"existing-profile"
        _, error, seen, _, _ = self.sign_in(broker, "rejected-complete")
        self.assertEqual(error.failed_request(), ("srp-complete", 200))
        shown = [e for e in seen if e.get("type") == "error"][0]
        self.assertNotIn("before checking the password", shown["message"])
        self.assertIn("-29004", shown["message"])
        self.assert_localised(shown)

    def test_cancelled_verification_is_a_cancellation_not_an_engine_failure(self):
        item = desktop.scope("anisette", "clean-room-mac-legacy-v1", EMAIL)
        broker = FakeBroker()
        broker.vault[("item", item)] = b"existing-profile"
        _, error, seen, _, _ = self.sign_in(broker, "session", code=None)
        self.assertIsInstance(error, ui_protocol.PromptCancelled)
        self.assertEqual(self.helper_calls()[-1]["reply"], ["cancel"])                    # the helper was told
        shown = [e for e in seen if e.get("type") == "error"][0]
        self.assertNotIn("Unexpected Zag Loader engine failure", shown["message"])
        self.assertNotIn(("session", desktop.session_scope(EMAIL)), broker.vault)

    def test_unreachable_apple_is_a_network_failure(self):
        item = desktop.scope("anisette", "clean-room-mac-legacy-v1", EMAIL)
        broker = FakeBroker()
        broker.vault[("item", item)] = b"existing-profile"
        _, error, seen, _, _ = self.sign_in(broker, "unreachable")
        self.assertIsInstance(error, ui_protocol.AppleFailure)
        self.assertIsNone(error.code)
        shown = [e for e in seen if e.get("type") == "error"][0]
        self.assertIn("could not be reached", shown["message"])
        self.assertNotIn("Unexpected Zag Loader engine failure", shown["message"])
        self.assert_localised(shown)

    def test_credential_storage_failure_is_reported_as_such(self):
        broker = FakeBroker(locked=True)
        _, error, seen, _, _ = self.sign_in(broker, "session")
        self.assertIsInstance(error, desktop.KeychainUnavailable)
        shown = [e for e in seen if e.get("type") == "error"][0]
        self.assertNotIn("Unexpected Zag Loader engine failure", shown["message"])
        self.assertEqual([c["mode"] for c in self.helper_calls()], [])                    # nothing sent to Apple


class TraceVocabularyTests(unittest.TestCase):
    def test_helper_labels_map_to_the_shared_vocabulary(self):
        self.assertEqual(desktop.apple_auth_trace("lookup 200 > init 200 > complete 409 > verify 200 > verify-code 400 > restart > gs 200"),
                         ("lookup 200 > srp-init 200 > srp-complete 409 > verification-request 200 > code-submission 400", False))
        self.assertEqual(desktop.apple_auth_trace("lookup 200 > init no-response"), ("lookup 200", True))
        self.assertEqual(desktop.apple_auth_trace(None), (None, False))
        self.assertEqual(desktop.apple_auth_trace("x" * 5000), (None, False))

    def test_every_mapped_name_survives_sanitising_and_both_helpers_use_the_same_labels(self):
        for name in desktop.APPLE_AUTH_TRACE_LABELS.values():
            self.assertIn(name, ui_protocol.TRACE_OPERATIONS)
        here = Path(__file__).parent
        swift = (here / "DesktopAppleAuthLogin.swift").read_text(encoding="utf-8")
        python = (here / "windows_anisette.py").read_text(encoding="utf-8")
        for label in ("lookup", "verify-code", "verify"):
            self.assertIn(f'"{label}"', swift)
            self.assertIn(f'"{label}"', python)


if __name__ == "__main__":
    unittest.main()
