"""Local receipt and key recovery; no real credentials, device or Apple traffic."""
import base64
import hashlib
import io
import json
from pathlib import Path
import subprocess
import unittest
from unittest.mock import Mock, patch

import desktop
import handoff
import ui_protocol
from test_credential_relay import FakeBroker
from test_r9_signing_recovery import ExactSigningTests, TEAM, UDID, ACCOUNT, ITEM, PRIMARY

BUNDLE = "app.zagstore.ios." + TEAM
RENEWAL = desktop.renewal_receipt_scope(UDID, BUNDLE)
SETUP = handoff.receipt_scope(UDID, TEAM)
INSTALLED = {"bundleIdentifier": BUNDLE, "version": "1.1.0", "bundleVersion": "4"}
LEAF = b"synthetic DER"
DIGEST = hashlib.sha256(LEAF).hexdigest()

def renewal(**changes):
    return json.dumps(dict(schema=1, device=UDID.casefold(), bundle=BUNDLE, team=TEAM,
        account_id=ACCOUNT, version="1.1.0", build="4", signer_sha256=DIGEST, **{}) | changes).encode()

def setup(**changes):
    return json.dumps(dict(scope=PRIMARY, certificate=base64.b64encode(LEAF).decode(),
                           version="1.1.0", build="4") | changes).encode()

class LocalReceiptTests(unittest.TestCase):
    def recover(self, broker, quiet=None, interactive=None, current=None):
        return handoff.local_installed_signer_receipt(desktop.BrokerStore(broker), UDID, TEAM,
                ACCOUNT, current or INSTALLED, quiet_read=quiet, confirm_read=interactive)

    def test_vault_receipt_never_calls_helper(self):
        broker = FakeBroker()
        broker.vault[("item", ITEM)] = DIGEST.encode()
        quiet, interactive = Mock(), Mock()
        self.assertEqual(self.recover(broker, quiet, interactive), DIGEST)
        quiet.assert_not_called(); interactive.assert_not_called()

    def test_old_packaged_signer_can_read_silently(self):
        broker = FakeBroker(protected=(("item", ITEM),))
        quiet, interactive = Mock(return_value=DIGEST.encode()), Mock()
        self.assertEqual(self.recover(broker, quiet, interactive), DIGEST)
        quiet.assert_called_once_with(ITEM); interactive.assert_not_called()
        self.assertFalse(broker.vault)

    def test_matching_local_backups_avoid_confirmation(self):
        for item, data in ((RENEWAL, renewal()), (SETUP, setup())):
            broker = FakeBroker(protected=(("item", ITEM),))
            broker.vault[("item", item)] = data
            quiet, interactive = Mock(return_value=None), Mock()
            self.assertEqual(self.recover(broker, quiet, interactive), DIGEST)
            interactive.assert_not_called()
            self.assertNotIn(("item", ITEM), broker.vault)

    def test_protected_receipt_only_one_scoped_read(self):
        broker = FakeBroker(protected=(("item", ITEM), ("item", RENEWAL), ("item", SETUP)))
        quiet, interactive = Mock(return_value=None), Mock(return_value=DIGEST.encode())
        self.assertEqual(self.recover(broker, quiet, interactive), DIGEST)
        interactive.assert_called_once_with(ITEM)
        self.assertFalse(broker.vault)

    def test_missing_receipt_does_not_prompt_or_guess(self):
        quiet, interactive = Mock(), Mock()
        with self.assertRaisesRegex(ValueError, "Original signing receipt unavailable"):
            self.recover(FakeBroker(), quiet, interactive)
        quiet.assert_not_called(); interactive.assert_not_called()

    def test_wrong_owner_device_team_and_conflicting_receipts_stop(self):
        for data in (renewal(account_id="other"), renewal(device="other"), renewal(team="other"),
                     renewal(bundle="other")):
            broker = FakeBroker()
            broker.vault[("item", RENEWAL)] = data
            with self.assertRaises(ValueError):
                self.recover(broker)
        broker = FakeBroker()
        broker.vault[("item", RENEWAL)] = renewal(signer_sha256="1"*64)
        broker.vault[("item", SETUP)] = setup()
        with self.assertRaisesRegex(ValueError, "Signing receipt changed"):
            self.recover(broker)
        broker.vault.clear()
        broker.vault[("item", SETUP)] = setup(scope="0"*64)
        with self.assertRaises(ValueError):
            self.recover(broker)

    def test_stale_backup_cannot_authorize_and_corrupt_primary_fails(self):
        broker = FakeBroker()
        broker.vault[("item", RENEWAL)] = renewal(build="3")
        broker.vault[("item", SETUP)] = setup(version="old")
        with self.assertRaisesRegex(ValueError, "Original signing receipt unavailable"):
            self.recover(broker)
        broker.vault[("item", ITEM)] = b"corrupt"
        broker.vault[("item", RENEWAL)] = renewal()
        with self.assertRaisesRegex(ValueError, "unreadable"):
            self.recover(broker)

    def test_generic_refusal_never_falls_back(self):
        quiet, interactive = Mock(), Mock()
        for broker in (FakeBroker(locked=True), lambda r: {"status": 4}):
            with self.assertRaises(desktop.KeychainUnavailable):
                self.recover(broker, quiet, interactive)
        quiet.assert_not_called(); interactive.assert_not_called()

    def test_current_signer_quiet_and_explicit_receipt(self):
        with patch.object(desktop.subprocess, "run", return_value=subprocess.CompletedProcess([], 4, b"", b"")) as run:
            self.assertIsNone(desktop.read_legacy_local_quiet("/packaged/signer", ITEM, 65536))
            run.assert_called_once()
            self.assertEqual(run.call_args.args[0], ["/packaged/signer", "read", ITEM])
        for answer, allowed in ((b'{"cancel":true}\n', False), (b'{"value":"MIGRATE-RECEIPT"}\n', True)):
            channel = ui_protocol.Channel(input_stream=io.BytesIO(answer), event_stream=io.BytesIO(), isolate_output=False)
            with patch.object(desktop.subprocess, "run", return_value=subprocess.CompletedProcess([], 0, DIGEST.encode(), b"")) as run:
                if allowed:
                    self.assertEqual(desktop.read_legacy_install_receipt_once("/packaged/signer", ITEM, channel.ask), DIGEST.encode())
                    run.assert_called_once()
                    self.assertEqual(run.call_args.args[0], ["/packaged/signer", "read", ITEM, "--interactive"])
                else:
                    with self.assertRaises(ui_protocol.PromptCancelled):
                        desktop.read_legacy_install_receipt_once("/packaged/signer", ITEM, channel.ask)
                    run.assert_not_called()

    def test_mac_production_branch_never_asks_for_transfer_code(self):
        source = Path(__file__).with_name("zag_loader.py").read_text()
        start = source.index("    def verify_installed_signer(team, current):")
        end = source.index("    def choose_team(teams):", start)
        body = source[start:end]
        self.assertIn("handoff.local_installed_signer_receipt", body)
        self.assertIn('ask_code if wired_gui and sys.platform == "win32" else None', body)
        self.assertIn("return\n        def ask_code()", body)

class LocalKeyTests(ExactSigningTests):
    def test_quiet_current_signer_recovery_no_prompt_and_next_run_uses_vault(self):
        broker, identity, approve, reader = self.fixture()
        quiet = Mock(return_value=self.key)
        identity.quiet_legacy_key_reader = quiet
        self.assertEqual(identity.select([self.other, self.encoded]), {"index": 1})
        quiet.assert_called_once_with(PRIMARY)
        approve.assert_not_called(); reader.assert_not_called()
        self.assertTrue(identity.bind(self.encoded))
        self.assertEqual(broker.vault[("item", identity.imported_item(self.leaf))], self.key)
        self.assertEqual(broker.legacy[("item", PRIMARY)], self.key)

    def test_quiet_wrong_key_never_written(self):
        broker, identity, approve, reader = self.fixture()
        identity.quiet_legacy_key_reader = Mock(return_value=self.wrong)
        with self.assertRaises(ValueError):
            identity.select([self.encoded])
        self.assertFalse(broker.vault)
        approve.assert_not_called(); reader.assert_not_called()

    def test_local_proof_flows_into_production_identity(self):
        broker, _, approve, reader = self.fixture()
        broker.protected.add(("item", ITEM))
        quiet = Mock(side_effect=lambda item: self.digest.encode() if item == ITEM else self.key)
        portal = desktop.Provisioning(None, UDID, desktop.BrokerStore(broker), self.openssl,
            lambda teams: TEAM, approve, native_helper="unused", upgrade=True,
            components={"": "", "PlugIns/LiveProcess.appex": ".LiveProcess"}, runtime_group=True)
        def choose(teams):
            portal.verified_local_leaf = handoff.local_installed_signer_receipt(
                portal.store, UDID, TEAM, ACCOUNT, INSTALLED, quiet_read=quiet)
            return TEAM
        portal.choose_team = choose
        portal.legacy_signing_key_reader = reader
        portal.quiet_legacy_signing_key_reader = quiet
        self.assertEqual(portal.handle({"event": "team", "account": ACCOUNT, "teams": [{"id": TEAM,"name": "Synthetic"}]}), TEAM)
        self.assertEqual(portal.handle({"event":"certificate","certificates":[self.encoded]}), {"index": 0})
        self.assertTrue(portal.handle({"event":"certificate_selected","der":self.encoded}))
        approve.assert_not_called(); reader.assert_not_called()
        self.assertNotIn(("item", ITEM), broker.vault)
        self.assertEqual(broker.legacy[("item", PRIMARY)], self.key)

if __name__ == "__main__":
    unittest.main()
