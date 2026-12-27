"""desktop.py's macOS credential store through the app's private relay to the
credential broker (credential-broker/), with a simulated broker. No Keychain."""
import base64
import io
import json
import os
import re
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import desktop
import ui_protocol

ITEM = "a" * 64
SESSION = "b" * 64


class FakeBroker:
    """Answers like zag-credential-broker serve; 'legacy' entries are earlier items."""

    def __init__(self, legacy=None, protected=(), locked=False):
        self.vault = {}
        self.legacy = dict(legacy or {})
        self.protected = set(protected)
        self.locked = locked
        self.requests = []

    def __call__(self, request):
        self.requests.append(dict(request))
        if self.locked:
            return {"status": 5}
        op = request["op"]
        if op == "recover-key":
            return {"status": 3}
        key = (request["kind"], request["scope"])
        if op == "put":
            self.vault[key] = base64.b64decode(request["data"])
            return {"status": 0}
        if op in ("get", "exists"):
            if key in self.vault:
                return {"status": 0, **({"data": base64.b64encode(self.vault[key]).decode()} if op == "get" else {})}
            if key in self.protected:
                return {"status": 12}
            if key in self.legacy:
                if op == "exists":
                    return {"status": 0, "legacy": True}
                self.vault[key] = self.legacy[key]          # migrated; the earlier item stays as it is
                return {"status": 0, "data": base64.b64encode(self.legacy[key]).decode(), "migrated": True}
            return {"status": 3}
        if op == "delete":
            self.vault.pop(key, None)
            return {"status": 0, **({"legacy": "inaccessible"} if key in self.protected else {})}
        return {"status": 2}


class BrokerStoreTests(unittest.TestCase):
    def test_round_trip_kinds_and_isolation(self):
        broker = FakeBroker()
        store = desktop.BrokerStore(broker)
        self.assertIsNone(store.read(ITEM))
        store.write(ITEM, b"adi-state")
        store.write_session(SESSION, b'{"token":"synthetic"}')
        self.assertEqual(store.read(ITEM), b"adi-state")
        self.assertIsNone(store.read_session(ITEM))                    # kinds are separate
        self.assertEqual(store.read_session(SESSION), b'{"token":"synthetic"}')
        self.assertTrue(store.session_exists(SESSION))
        store.delete_session(SESSION)
        self.assertFalse(store.session_exists(SESSION))
        self.assertIsNone(store.recover_key(b"\x30\x00"))
        self.assertTrue(all("data" not in r or r["op"] == "put" or r["op"] == "recover-key" for r in broker.requests))

    def test_accessible_earlier_credentials_migrate_transparently(self):
        broker = FakeBroker(legacy={("item", ITEM): b"earlier-adi", ("session", SESSION): b"earlier-session"})
        store = desktop.BrokerStore(broker)
        self.assertEqual(store.read(ITEM), b"earlier-adi")
        self.assertEqual(store.read_session(SESSION), b"earlier-session")
        self.assertEqual(broker.vault[("item", ITEM)], b"earlier-adi")
        self.assertEqual(store.read(ITEM), b"earlier-adi")              # now from the vault

    def test_protected_earlier_credentials_are_reported_never_replaced(self):
        broker = FakeBroker(protected={("item", ITEM), ("session", SESSION)})
        store = desktop.BrokerStore(broker)
        with self.assertRaises(desktop.KeychainUnavailable) as raised:
            store.read(ITEM)
        self.assertEqual(str(raised.exception), ui_protocol.KEYCHAIN_DENIED)
        self.assertFalse(store.session_exists(SESSION))                 # unusable, not "missing"
        self.assertIsNone(store.read_session(SESSION))                  # signs in again instead
        store.delete_session(SESSION)                                   # vault copy gone; earlier one untouched
        self.assertNotIn("put", [r["op"] for r in broker.requests])

    def test_locked_keychain_is_reported(self):
        store = desktop.BrokerStore(FakeBroker(locked=True))
        for call in (lambda: store.read(ITEM), lambda: store.write(ITEM, b"x"), lambda: store.session_exists(SESSION)):
            with self.assertRaises(desktop.KeychainUnavailable) as raised:
                call()
            self.assertEqual(raised.exception.outcome, "locked")

    def test_invalid_requests_and_replies_are_refused(self):
        store = desktop.BrokerStore(lambda request: {"status": "0"})
        with self.assertRaises(ValueError):
            store.read(ITEM)
        with self.assertRaises(ValueError):
            desktop.BrokerStore(FakeBroker()).read("not-a-scope")
        with self.assertRaises(ValueError):
            desktop.BrokerStore(lambda request: {"status": 0, "data": "%%%"}).read(ITEM)

    def test_inaccessible_earlier_adi_profile_is_replaced_once_in_the_vault(self):
        broker = FakeBroker(protected={("item", ITEM)})
        store = desktop.BrokerStore(broker)
        native = desktop.NativeAnisette("/nonexistent-helper", store, lambda *a: "")
        native.item = ITEM
        fresh_state = base64.b64encode(b"new-adi-profile").decode()
        with mock.patch.object(desktop, "automatic_provisioning_consent", return_value=True), \
                mock.patch.object(native, "_execute", return_value={"state": fresh_state, "headers": {}}) as execute:
            try:
                native.headers(prepare=True)
            except Exception:
                pass                                    # header shape is irrelevant here
            self.assertEqual(execute.call_args.args[0], "provision")
            self.assertEqual(broker.vault[("item", ITEM)], b"new-adi-profile")
            self.assertIn(("item", ITEM), broker.protected)     # the earlier profile is untouched
            self.assertNotIn("delete", [r["op"] for r in broker.requests])
            execute.reset_mock()
            native.state = None
            try:
                native.headers(prepare=True)
            except Exception:
                pass
            self.assertEqual(execute.call_args.args[0], "headers")   # reused: never provisions again
            self.assertEqual(execute.call_args.args[1], b"new-adi-profile")

    def test_inaccessible_earlier_session_means_sign_in_again(self):
        store = desktop.BrokerStore(FakeBroker(protected={("session", SESSION)}))
        self.assertIsNone(store.read_session(SESSION))
        store.write_session(SESSION, b"new")
        self.assertEqual(store.read_session(SESSION), b"new")

    def test_other_permission_refusals_still_stop(self):
        store = desktop.BrokerStore(lambda request: {"status": 4})
        with self.assertRaises(desktop.KeychainUnavailable) as raised:
            store.read(ITEM)
        self.assertNotIsInstance(raised.exception, desktop.LegacyCredentialInaccessible)


class LegacyAdiEndToEndTests(unittest.TestCase):
    """Inaccessible earlier ADI profile -> adi_state timeline -> history file ->
    fresh provisioning -> vault -> reuse, through the real Channel, timeline
    validator, history persistence, BrokerStore and NativeAnisette. Only the
    native helper process and the broker's Keychain side are simulated."""

    def run_flow(self, diagnostics):
        import auth_history
        broker = FakeBroker(protected={("item", ITEM)})
        store = desktop.BrokerStore(broker)
        events = io.BytesIO()
        channel = ui_protocol.Channel(input_stream=io.BytesIO(), event_stream=events, isolate_output=False)
        channel.automatic_setup_consent = True
        native = desktop.NativeAnisette("/nonexistent-helper", store, channel.ask)
        native.item = ITEM
        fresh_state = base64.b64encode(b"new-adi-profile").decode()
        headers = {"X-Apple-I-MD": "synthetic", "X-Apple-I-MD-M": "synthetic"}
        calls = []

        def helper(mode, state, stage):
            calls.append((mode, state))
            return {"state": fresh_state, "headers": headers, "trace": ""} if mode == "provision" else {"headers": headers}
        with tempfile.TemporaryDirectory() as home:
            history = os.path.join(home, auth_history.FILE_NAME)
            with mock.patch.dict(os.environ, {"ZAG_AUTH_HISTORY": history}), \
                    mock.patch.object(desktop, "TIMELINE_ENABLED", True), \
                    mock.patch.object(desktop, "ADI_DIAGNOSTICS", diagnostics), \
                    mock.patch.object(desktop, "KEYCHAIN_APPROVE", channel.ask), \
                    mock.patch.object(native, "_execute", side_effect=helper):
                self.assertEqual(native.headers(prepare=True), headers)
                native.state = None
                self.assertEqual(native.headers(prepare=True), headers)
            with open(history, encoding="utf-8") as handle:
                stored = [json.loads(line) for line in handle]
        sent = [json.loads(line) for line in events.getvalue().splitlines()]
        timeline = [e for e in sent if e["type"] == "auth_timeline"]
        return broker, calls, timeline, stored

    def test_inaccessible_profile_is_reported_provisioned_once_and_reused(self):
        for diagnostics in (False, True):
            with self.subTest(diagnostics=diagnostics):
                broker, calls, timeline, stored = self.run_flow(diagnostics)
                states = [e for e in timeline if e["phase"] == "adi_state"]
                self.assertEqual(states[0]["state"], "missing")
                self.assertEqual(states[0]["legacy"], "inaccessible")
                self.assertEqual(states[1]["state"], "found")
                self.assertNotIn("legacy", states[1])
                self.assertIn("adi_provision_succeeded", [e["phase"] for e in timeline])
                self.assertIn({"phase": "keychain_access", "operation": "get", "keychain": "legacy_protected"},
                              [{k: e.get(k) for k in ("phase", "operation", "keychain")} for e in timeline])
                # The history file received exactly the validated events.
                self.assertEqual([{k: v for k, v in e.items() if k not in ("at", "run")} for e in stored], timeline)
                # One provisioning, then the vault profile is reused.
                self.assertEqual([mode for mode, _ in calls], ["provision", "headers"])
                self.assertEqual(calls[1][1], b"new-adi-profile")
                self.assertEqual(broker.vault[("item", ITEM)], b"new-adi-profile")
                self.assertIn(("item", ITEM), broker.protected)            # earlier profile untouched
                self.assertFalse({"delete"} & {r["op"] for r in broker.requests})

    def test_legacy_fact_is_accepted_only_where_it_is_emitted(self):
        channel = ui_protocol.Channel(input_stream=io.BytesIO(), event_stream=io.BytesIO(), isolate_output=False)
        with mock.patch.object(desktop, "TIMELINE_ENABLED", True), mock.patch.dict(os.environ, {"ZAG_AUTH_HISTORY": ""}):
            desktop.auth_timeline(channel.ask, "adi_state", state="missing", legacy="inaccessible")
            for phase, value in (("adi_state", "readable"), ("adi_state", True), ("adi_preflight", "inaccessible")):
                with self.assertRaises(ValueError):
                    desktop.auth_timeline(channel.ask, phase, legacy=value)
            with self.assertRaises(ValueError):
                desktop.auth_timeline(channel.ask, "adi_state", unknown_field="x")   # general validation unchanged


class TimelineConsumerParityTests(unittest.TestCase):
    """Every field and keychain outcome the engine may emit is accepted by the
    macOS and Windows history consumers (which drop unknown fields or events)."""

    def test_fields_and_outcomes_match_both_consumers(self):
        here = Path(__file__).parent
        source = (here / "desktop.py").read_text(encoding="utf-8")
        body = source[source.index("def auth_timeline("):source.index('raise ValueError("Invalid timeline field")')]
        engine = set(re.findall(r'"([a-z_]+)"', " ".join(re.findall(r"if key (?:==|in) ([^:]+):", body))))
        swift = (here / "DesktopAuthHistory.swift").read_text(encoding="utf-8")
        csharp = (here / "windows/app/AuthTimeline.cs").read_text(encoding="utf-8")
        swift_facts = set(re.findall(r'"([a-z_]+)"', swift[swift.index("static let facts"):swift.index("static let stages")]))
        cs_block = csharp[csharp.index("var facts = new[]"):]
        cs_facts = set(re.findall(r'"([a-z_]+)"', cs_block[:cs_block.index("};")]))
        self.assertIn("legacy", engine)
        self.assertEqual(engine, swift_facts)
        self.assertEqual(engine, cs_facts)
        swift_keychain = set(re.findall(r'"([a-z_]+)"', re.search(r'case "keychain": return \[([^\]]+)\]', swift).group(1)))
        cs_keychain = set(re.findall(r'"([a-z_]+)"', re.search(r'"keychain" when .*? is ([^=]+)=>', csharp).group(1)))
        self.assertEqual(set(desktop.KEYCHAIN_OUTCOMES), swift_keychain)
        self.assertEqual(set(desktop.KEYCHAIN_OUTCOMES), cs_keychain)
        self.assertIn('case "legacy": return text == "inaccessible" ? text : nil', swift)
        self.assertIn('"legacy" when value.ValueKind == JsonValueKind.String && value.GetString() is "inaccessible"', csharp)


class StoreSelectionTests(unittest.TestCase):
    def test_app_relay_is_the_only_store_inside_the_app(self):
        channel = ui_protocol.Channel(input_stream=io.BytesIO(), event_stream=io.BytesIO(), isolate_output=False)
        with mock.patch.dict(os.environ, {"ZAG_CREDENTIAL_RELAY": "channel"}), mock.patch.object(desktop.os, "name", "posix"):
            store = desktop.credential_store("/unused-signer")
            self.assertIsInstance(store, desktop.BrokerStore)
            self.assertEqual(store.transport, channel.credential)
        with mock.patch.dict(os.environ, {}, clear=True), mock.patch.object(desktop.os, "name", "posix"), \
                mock.patch.object(desktop, "bundled_engine", return_value=True):
            with self.assertRaises(ValueError):                         # never falls back to direct Keychain access
                desktop.credential_store("/unused-signer")
        with mock.patch.dict(os.environ, {}, clear=True), mock.patch.object(desktop.os, "name", "posix"), \
                mock.patch.object(desktop, "bundled_engine", return_value=False):
            self.assertIsInstance(desktop.credential_store("/dev-signer"), desktop.Keychain)

    def test_channel_relays_one_request_and_validates_the_reply(self):
        events = io.BytesIO()
        reply = json.dumps({"credential": {"status": 0, "data": "eA=="}}).encode() + b"\n"
        channel = ui_protocol.Channel(input_stream=io.BytesIO(reply), event_stream=events, isolate_output=False)
        self.assertEqual(channel.credential({"op": "get", "kind": "item", "scope": ITEM}), {"status": 0, "data": "eA=="})
        self.assertEqual(json.loads(events.getvalue()), {"type": "credential", "request": {"op": "get", "kind": "item", "scope": ITEM}})
        for bad in (b"", b'{"value":"x"}\n', b'{"credential":1}\n', b"not json\n"):
            channel = ui_protocol.Channel(input_stream=io.BytesIO(bad), event_stream=io.BytesIO(), isolate_output=False)
            with self.assertRaises(ValueError):
                channel.credential({"op": "get", "kind": "item", "scope": ITEM})

    def test_relay_contract_in_the_app_and_broker(self):
        app = Path(__file__).with_name("ZagLoaderApp.swift").read_text(encoding="utf-8")
        relay = Path(__file__).with_name("DesktopCredentialRelay.swift").read_text(encoding="utf-8")
        broker = (Path(__file__).parent / "credential-broker/Sources/main.swift").read_text(encoding="utf-8")
        self.assertIn('env["ZAG_CREDENTIAL_RELAY"] = "channel"', app)
        self.assertIn('case "credential":', app)
        self.assertIn('["get", "put", "delete", "exists", "recover-key"]', relay)
        self.assertIn("POSIX_SPAWN_CLOEXEC_DEFAULT", relay)
        for check in ("LOCAL_PEERTOKEN", "kSecGuestAttributeAudit", "SecKeychainSetUserInteractionAllowed(false)",
                      "zag-caller-v1", "kSecCSCheckNestedCode", "0x10000"):
            self.assertIn(check, broker)
        self.assertNotIn("SecKeychainItemSetAccess", broker)              # never changes an item's access control


if __name__ == "__main__":
    unittest.main()
