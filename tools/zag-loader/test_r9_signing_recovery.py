"""R9 recovery contracts: synthetic certificates, simulated broker and wired device."""
import base64
import hashlib
import io
import json
from pathlib import Path
import shutil
import subprocess
import tempfile
import time
import unittest
import uuid
from unittest.mock import Mock, patch

import desktop
import handoff
import ui_protocol
from test_credential_relay import FakeBroker

TEAM = "FTB8PRW638"
UDID = "00008020-0123456789ABCDEF"
ACCOUNT = "12345"
ITEM = desktop.scope("installed-leaf", UDID.casefold(), TEAM)
PRIMARY = desktop.scope("signing-key", ACCOUNT, TEAM)
PENDING = desktop.scope("pending-csr", ACCOUNT, TEAM)

class ReceiptTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.scratch = Path(temp.name)
        self.device = Mock()
        self.device.target_transport = "usb"
        self.device.usb_device.return_value = ("target", UDID)
        self.leaf = b"synthetic certificate"
        self.digest = hashlib.sha256(self.leaf).hexdigest()

    def request(self, **changes):
        raw = json.dumps({"protocolVersion": 1, "bundle": "app.zagstore.ios." + TEAM,
            "team": TEAM, "udid": UDID, "keyScope": PRIMARY, "expires": time.time() + 240,
            "certificate": base64.b64encode(self.leaf).decode(),
            "recipient": base64.b64encode(b"x" * 32).decode(), "nonce": str(uuid.uuid4()),
            **changes}).encode()
        self.device.copy_from_app.side_effect = lambda *args: args[-1].write_bytes(raw)
        return hashlib.sha256(raw).hexdigest()[:24]

    def select(self, broker, ask=None):
        return handoff.installed_signer_receipt(desktop.BrokerStore(broker), self.device,
            "target", UDID, TEAM, ACCOUNT, self.scratch, ask)

    def test_saved_receipt_is_silent(self):
        broker = FakeBroker()
        broker.vault[("item", ITEM)] = self.digest.encode()
        ask = Mock()
        self.assertEqual(self.select(broker, ask), (self.digest, None))
        ask.assert_not_called()
        self.device.copy_from_app.assert_not_called()

    def test_missing_or_protected_requires_exact_device_proof(self):
        for protected in ((), (("item", ITEM),)):
            with self.subTest(protected=protected):
                broker = FakeBroker(protected=protected)
                code = self.request()
                ask = Mock(return_value=code)
                self.assertEqual(self.select(broker, ask), (self.digest, code))
                ask.assert_called_once()
                self.assertEqual(broker.vault, {})
                self.assertFalse(list(self.scratch.iterdir()))

    def test_wrong_code_scope_expired_and_invalid_nonce_refused(self):
        broker = FakeBroker(protected=(("item", ITEM),))
        invalid = ({"keyScope": "a"*64}, {"expires": time.time()-1}, {"nonce": "bad"},
                   {"recipient": "invalid"}, {"udid": "other"}, {"protocolVersion": True})
        for change in invalid:
            with self.subTest(change=change), self.assertRaises(ValueError):
                self.select(broker, lambda: self.request(**change))
        self.request()
        with self.assertRaises(ValueError):
            self.select(broker, lambda: "0"*24)
        self.assertFalse(broker.vault)
        self.assertFalse(list(self.scratch.iterdir()))

    def test_no_prompt_for_locked_generic_refusal_corrupt_or_network(self):
        ask = Mock()
        for broker in (FakeBroker(locked=True), lambda r: {"status": 4}):
            with self.assertRaises(desktop.KeychainUnavailable):
                self.select(broker, ask)
        broker = FakeBroker()
        broker.vault[("item", ITEM)] = b"corrupt"
        with self.assertRaises(ValueError):
            self.select(broker, ask)
        self.device.target_transport = "network"
        with self.assertRaises(ValueError):
            self.select(FakeBroker(protected=(("item", ITEM),)), ask)
        ask.assert_not_called()

class ExplicitLegacyReadTests(unittest.TestCase):
    def test_cancel_does_not_start_the_signer(self):
        channel = ui_protocol.Channel(input_stream=io.BytesIO(b'{"cancel":true}\n'),
                                      event_stream=io.BytesIO(), isolate_output=False)
        with patch.object(desktop.subprocess, "run") as run:
            with self.assertRaises(ui_protocol.PromptCancelled):
                desktop.read_legacy_signing_key_once("/packaged/signer", PRIMARY, channel.ask)
            run.assert_not_called()

    def test_one_scope_one_interactive_call_and_no_secret_in_ui(self):
        stream = io.BytesIO()
        channel = ui_protocol.Channel(input_stream=io.BytesIO(b'{"value":"MIGRATE-KEY"}\n'),
                                      event_stream=stream, isolate_output=False)
        result = subprocess.CompletedProcess([], 0, b"synthetic-key-bytes", b"")
        with patch.object(desktop.subprocess, "run", return_value=result) as run:
            self.assertEqual(desktop.read_legacy_signing_key_once("/packaged/signer", PRIMARY, channel.ask),
                             b"synthetic-key-bytes")
            run.assert_called_once()
            self.assertEqual(run.call_args.args[0], ["/packaged/signer", "read", PRIMARY, "--interactive"])
        self.assertNotIn(b"synthetic-key-bytes", stream.getvalue())
        self.assertIn(b"MIGRATE-KEY", stream.getvalue())
        self.assertIn(b"finished", stream.getvalue())

@unittest.skipUnless(shutil.which("openssl"), "OpenSSL required")
class ExactSigningTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        temp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(temp.cleanup)
        p = Path(temp.name)
        cls.openssl = shutil.which("openssl")
        for name in ("original", "wrong"):
            subprocess.run([cls.openssl, "req", "-x509", "-newkey", "rsa:2048", "-nodes",
                "-keyout", str(p/(name+".pem")), "-out", str(p/(name+".der")),
                "-outform", "DER", "-days", "1", "-subj", "/CN=Synthetic R9"], check=True, capture_output=True)
        cls.key = (p/"original.pem").read_bytes()
        cls.wrong = (p/"wrong.pem").read_bytes()
        cls.leaf = (p/"original.der").read_bytes()
        cls.encoded = base64.b64encode(cls.leaf).decode()
        cls.other = base64.b64encode((p/"wrong.der").read_bytes()).decode()
        cls.digest = hashlib.sha256(cls.leaf).hexdigest()

    def fixture(self, choice="legacy", key=None):
        broker = FakeBroker(protected=(("item", PRIMARY), ("item", PENDING)),
                            legacy={("item", PRIMARY): self.key, ("item", PENDING): b"pending"})
        approve = Mock(return_value=choice)
        reader = Mock(return_value=self.key if key is None else key)
        identity = desktop.Identity(desktop.BrokerStore(broker), ACCOUNT, TEAM, self.openssl,
                                    approve, True, self.digest, legacy_key_reader=reader)
        return broker, identity, approve, reader

    def test_exact_key_migrates_once_then_reuses_without_prompt(self):
        broker, identity, approve, reader = self.fixture()
        self.assertEqual(identity.select([self.other, self.encoded]), {"index": 1})
        reader.assert_called_once_with(PRIMARY)
        self.assertEqual(approve.call_args.args[0], "Apple development certificate recovery: protected legacy key")
        self.assertTrue(identity.bind(self.encoded))
        imported = identity.imported_item(self.leaf)
        self.assertEqual(broker.vault, {("item", imported): self.key})
        self.assertEqual(broker.legacy[("item", PRIMARY)], self.key)
        self.assertEqual(broker.legacy[("item", PENDING)], b"pending")
        approve.reset_mock(); reader.reset_mock()
        new = desktop.Identity(desktop.BrokerStore(broker), ACCOUNT, TEAM, self.openssl, approve,
                              True, self.digest, legacy_key_reader=reader)
        self.assertEqual(new.select([self.encoded]), {"index": 0})
        approve.assert_not_called(); reader.assert_not_called()
        self.assertTrue(new.bind(self.encoded))

    def test_wrong_key_never_written_and_no_second_read(self):
        broker, identity, _, reader = self.fixture(key=self.wrong)
        with self.assertRaises(ValueError):
            identity.select([self.encoded])
        with self.assertRaises(ValueError):
            identity.recover_protected_key([self.encoded])
        reader.assert_called_once_with(PRIMARY)
        self.assertFalse(broker.vault)

    def test_cancel_missing_or_duplicate_original_and_recovery_never_read(self):
        for choice, inventory, recovery in (("stop", [self.encoded], False),
            ("legacy", [self.other], False), ("legacy", [self.encoded]*2, False),
            ("legacy", [self.encoded], True)):
            broker, identity, _, reader = self.fixture(choice=choice)
            with self.assertRaises(ValueError):
                identity.select(inventory, recovery=recovery)
            reader.assert_not_called()
            self.assertFalse(broker.vault)

    def test_production_team_handler_uses_verified_receipt_then_exact_signer(self):
        broker, _, approve, reader = self.fixture()
        broker.protected.add(("item", ITEM))
        portal = desktop.Provisioning(None, UDID, desktop.BrokerStore(broker), self.openssl,
                                      lambda teams: TEAM, approve, native_helper="unused", upgrade=True,
                                      components={"": "", "PlugIns/LiveProcess.appex": ".LiveProcess"},
                                      runtime_group=True)
        portal.legacy_signing_key_reader = reader
        inventory = {"event": "team", "account": ACCOUNT, "teams": [{"id": TEAM, "name": "Synthetic"}]}
        with self.assertRaises(ValueError):
            portal.handle(inventory)  # inaccessible receipt alone is not authorisation
        reader.assert_not_called()
        portal.verified_transfer_leaf = self.digest
        self.assertEqual(portal.handle(inventory), TEAM)
        self.assertEqual(portal.handle({"event": "certificate", "certificates": [self.encoded]}), {"index": 0})
        self.assertTrue(portal.handle({"event": "certificate_selected", "der": self.encoded}))
        self.assertEqual(portal.identity.certificate, self.leaf)
        reader.assert_called_once_with(PRIMARY)
        self.assertEqual(broker.legacy[("item", PENDING)], b"pending")
        self.assertNotIn(("item", ITEM), broker.vault)  # not until install is verified

    def test_generic_refusal_remains_fatal(self):
        with self.assertRaises(desktop.KeychainUnavailable):
            desktop.Identity(desktop.BrokerStore(lambda r: {"status": 4}), ACCOUNT, TEAM,
                             self.openssl, Mock(), True, self.digest, legacy_key_reader=Mock())

if __name__ == "__main__":
    unittest.main()
