"""Fresh official Store reinstall must reuse protected account/team keys safely."""
import base64
import shutil
import unittest
from unittest.mock import Mock, patch

import desktop
from test_credential_relay import FakeBroker
from test_r9_signing_recovery import ExactSigningTests, ACCOUNT, TEAM, UDID, PRIMARY, PENDING, ITEM

@unittest.skipUnless(shutil.which("openssl"), "OpenSSL required")
class FreshSigningTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        # Same synthetic RSA fixtures as the upgrade tests, no real credentials.
        ExactSigningTests.setUpClass.__func__(cls)

    def fixture(self, *, vault=False, key=None, choice="legacy", quiet=None, callbacks=True):
        broker = FakeBroker(protected=(("item", PRIMARY), ("item", PENDING), ("item", ITEM)),
                           legacy={("item", PRIMARY): self.key, ("item", PENDING): b"pending"})
        imported = desktop.scope("imported-signing-key", ACCOUNT, TEAM, self.digest)
        if vault:
            broker.vault[("item", imported)] = self.key
        approve = Mock(return_value=choice)
        reader = Mock(return_value=self.key if key is None else key)
        quiet = Mock(return_value=quiet)
        portal = desktop.Provisioning(None, UDID, desktop.BrokerStore(broker), self.openssl,
                                     lambda teams: TEAM, approve, native_helper="unused",
                                     components={"": "", "PlugIns/LiveProcess.appex": ".LiveProcess"},
                                     runtime_group=True)
        if callbacks:
            portal.legacy_signing_key_reader = reader
            portal.quiet_legacy_signing_key_reader = quiet
        return broker, portal, approve, reader, quiet, imported

    def team(self, portal):
        return portal.handle({"event":"team","account":ACCOUNT,"teams":[{"id":TEAM,"name":"Synthetic"}]})

    def select(self, portal, inventory=None, event="certificate"):
        return portal.handle({"event":event,"certificates":[self.encoded] if inventory is None else inventory})

    def test_reinstall_uses_migrated_vault_key_without_prompt(self):
        broker, portal, approve, reader, quiet, imported = self.fixture(vault=True)
        self.assertEqual(self.team(portal), TEAM)
        self.assertEqual(self.select(portal, [self.other, self.encoded]), {"index":1})
        self.assertTrue(portal.handle({"event":"certificate_selected","der":self.encoded}))
        approve.assert_not_called(); reader.assert_not_called(); quiet.assert_not_called()
        self.assertEqual(broker.vault, {("item", imported): self.key})
        self.assertFalse(any(r["op"] in ("put","delete") for r in broker.requests))
        self.assertFalse(any(r.get("scope")==ITEM for r in broker.requests))

    def test_one_scoped_migration_and_later_reuse(self):
        broker, portal, approve, reader, quiet, imported = self.fixture()
        self.team(portal)
        self.assertEqual(self.select(portal, [self.other, self.encoded]), {"index":1})
        self.assertTrue(portal.handle({"event":"certificate_selected","der":self.encoded}))
        reader.assert_called_once_with(PRIMARY)
        quiet.assert_called_once_with(PRIMARY)
        self.assertEqual(broker.vault, {("item", imported): self.key})
        self.assertEqual(broker.legacy[("item", PENDING)], b"pending")
        self.assertEqual(broker.legacy[("item", PRIMARY)], self.key)
        approve.assert_called_once()
        approve.reset_mock(); reader.reset_mock(); quiet.reset_mock()
        later = desktop.Identity(portal.store, ACCOUNT, TEAM, self.openssl, approve,
                                 legacy_key_reader=reader, quiet_legacy_key_reader=quiet)
        self.assertEqual(later.select([self.encoded]), {"index":0})
        self.assertTrue(later.bind(self.encoded))
        approve.assert_not_called(); reader.assert_not_called(); quiet.assert_not_called()

    def test_quiet_migration_no_prompt(self):
        broker, portal, approve, reader, quiet, imported = self.fixture(quiet=self.key)
        self.team(portal)
        self.assertEqual(self.select(portal), {"index":0})
        self.assertEqual(broker.vault, {("item", imported): self.key})
        approve.assert_not_called(); reader.assert_not_called()

    def test_wrong_key_empty_inventory_cancel_or_recovery_never_creates(self):
        for key, choice, inventory, event in ((self.wrong,"legacy",[self.encoded],"certificate"),
            (self.key,"stop",[self.encoded],"certificate"), (self.key,"legacy",[],"certificate"),
            (self.key,"legacy",[self.encoded],"certificate_recovery")):
            with self.subTest(choice=choice,event=event,inventory_size=len(inventory)):
                broker, portal, approve, reader, quiet, _ = self.fixture(key=key,choice=choice)
                self.team(portal)
                with self.assertRaises(ValueError):
                    self.select(portal, inventory, event)
                self.assertFalse(broker.vault)
                with self.assertRaises(ValueError):
                    portal.identity.prepare_csr()
                self.assertFalse(any(r["op"] in ("put","delete") for r in broker.requests))
                if choice=="stop" or not inventory or event=="certificate_recovery":
                    reader.assert_not_called()

    def test_without_scoped_readers_refusal_remains_fatal(self):
        broker, portal, approve, reader, quiet, _ = self.fixture(callbacks=False)
        with self.assertRaises(desktop.LegacyCredentialInaccessible):
            self.team(portal)
        approve.assert_not_called(); reader.assert_not_called(); quiet.assert_not_called()

    def test_primary_vault_key_reuses_with_protected_pending_marker(self):
        broker, portal, approve, reader, quiet, _ = self.fixture()
        broker.vault[("item", PRIMARY)] = self.key
        self.team(portal)
        self.assertEqual(self.select(portal), {"index":0})
        self.assertTrue(portal.handle({"event":"certificate_selected","der":self.encoded}))
        self.assertEqual(broker.legacy[("item", PENDING)], b"pending")
        self.assertFalse(any(r["op"] in ("put","delete") for r in broker.requests))
        approve.assert_not_called(); reader.assert_not_called(); quiet.assert_not_called()

if __name__ == "__main__":
    unittest.main()
