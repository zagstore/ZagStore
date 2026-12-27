"""Receiver-compatible account scope with certificate-specific local key storage."""
import hashlib
import base64
import json
import time
import unittest
from pathlib import Path
from unittest.mock import Mock, patch

import desktop
import handoff
import test_handoff as fixtures
from test_credential_relay import FakeBroker

TEAM, UDID, BUNDLE = fixtures.TEAM, fixtures.UDID, fixtures.BUNDLE
ACCOUNT = "12345"

class TransferScopeTests(unittest.TestCase):
    def setUp(self):
        fixtures.HandoffTests.setUp(self)
        self.imported = desktop.scope("imported-signing-key", ACCOUNT, TEAM, hashlib.sha256(self.leaf).hexdigest())
        self.credential = json.dumps({"token": {"accountID": ACCOUNT, "token": "synthetic",
            "expiresAtMs": int((time.time()+300)*1000)}, "email": "test@example.invalid"}).encode()

    request_bytes = fixtures.HandoffTests.request_bytes

    def test_imported_key_account_transfer_uses_receiver_canonical_scope(self):
        state = {"phase":"account-request"}
        def copy_to(target,bundle,local,remote):
            if remote == handoff.BOOTSTRAP:
                boot = json.loads(local.read_bytes())
                self.assertEqual(boot["keyScope"], self.scope)
                self.assertNotEqual(boot["keyScope"], self.imported)
                state["id"], state["secret"] = boot["id"], base64.b64decode(boot["secret"])
                state["account"] = self.request_bytes(expires=boot["expires"]-10)
                state["signing"] = self.request_bytes(expires=boot["expires"]-10, nonce="new")
            elif state["phase"] == "account-request":
                self.assertEqual(handoff.unwrap(state["secret"],state["id"],"account-response",
                                                local.read_bytes()),b"encrypted-account")
                state["phase"]="request"
            else:
                self.assertEqual(handoff.unwrap(state["secret"],state["id"],"response",
                                                local.read_bytes()),b"encrypted-key")
                state["phase"]="verified"
        def copy_from(target,bundle,remote,local):
            phase=state["phase"]
            if phase=="verified":
                self.assertEqual(remote,handoff.ACKNOWLEDGEMENT)
                payload=hashlib.sha256(state["signing"]).digest()
            else:
                self.assertEqual(remote,handoff.SETUP_REQUEST)
                payload=state["account"] if phase=="account-request" else state["signing"]
            local.write_bytes(handoff.wrap(state["secret"],state["id"],phase,payload))
        self.device.copy_to_app.side_effect=copy_to
        self.device.copy_from_app.side_effect=copy_from
        with patch.object(handoff,"encrypt_payload",return_value=b"encrypted-account") as seal,              patch.object(handoff,"encrypt",return_value=b"encrypted-key") as key:
            result=handoff.automatic(Path("."),self.cache,self.scratch,self.device,"target",UDID,TEAM,
                self.imported,self.leaf,b"existing-key","openssl",{"bundleIdentifier":BUNDLE},
                notify=Mock(),account_id=ACCOUNT,account_credential=self.credential)
        self.assertEqual(result["signing_identity"],"verified")
        self.assertEqual(seal.call_args.args[-1],self.credential)
        self.assertEqual(key.call_args.args[-1],b"existing-key")

    def test_wrong_account_team_or_certificate_rejected_before_delivery(self):
        for item, account in ((self.imported,"99999"),
            (desktop.scope("imported-signing-key",ACCOUNT,TEAM,"0"*64),ACCOUNT),
            (desktop.scope("signing-key",ACCOUNT,"AAAAAAAAAA"),ACCOUNT)):
            with self.subTest(account=account), self.assertRaises(ValueError):
                handoff.automatic(Path("."),self.cache,self.scratch,self.device,"target",UDID,TEAM,
                  item,self.leaf,b"existing-key","openssl",{"bundleIdentifier":BUNDLE},
                  notify=Mock(),account_id=account,account_credential=self.credential)
        self.device.copy_to_app.assert_not_called()

    def test_token_account_or_expiry_mismatch_refused(self):
        for change in ({"accountID":"99999"},{"expiresAtMs":int(time.time()*1000)-1}):
            credential=json.loads(self.credential)
            credential["token"].update(change)
            with self.assertRaises(ValueError):
                handoff.automatic(Path("."),self.cache,self.scratch,self.device,"target",UDID,TEAM,
                    self.imported,self.leaf,b"existing-key","openssl",{"bundleIdentifier":BUNDLE},
                    notify=Mock(),account_id=ACCOUNT,account_credential=json.dumps(credential).encode())
        self.device.copy_to_app.assert_not_called()

    def test_resume_keeps_local_key_slot_and_account_binding(self):
        broker=FakeBroker()
        store=desktop.BrokerStore(broker)
        installed={"bundleIdentifier":BUNDLE,"version":"1.1.0","bundleVersion":"17"}
        self.device.apps.return_value=[installed]
        store.write(self.imported,b"existing-key")
        store.write(desktop.scope("installed-leaf",UDID.casefold(),TEAM),hashlib.sha256(self.leaf).hexdigest().encode())
        handoff.save_receipt(store,UDID,TEAM,self.imported,self.leaf,{"version":"1.1.0","build":"17"},account_id=ACCOUNT)
        row=json.loads(store.read(handoff.receipt_scope(UDID,TEAM)))
        self.assertEqual(row["scope"],self.imported)
        self.assertEqual(handoff.account_wire_scope(row["scope"],row["accountID"],TEAM,self.leaf),self.scope)
        with patch.object(desktop,"credential_store",return_value=store),              patch.object(handoff,"verify_key"), patch.object(handoff,"automatic",return_value={}) as automatic:
            handoff.retry(Path("."),self.cache,self.scratch,self.device,TEAM)
            self.assertEqual(automatic.call_args.args[7],self.imported)
            self.assertEqual(automatic.call_args.kwargs["account_id"],ACCOUNT)
        self.assertIsNone(store.read(self.scope))

    def test_resume_receipt_rejects_unbound_account(self):
        store=desktop.BrokerStore(FakeBroker())
        with self.assertRaises(ValueError):
            handoff.save_receipt(store,UDID,TEAM,self.imported,self.leaf,{"version":"1.1.0","build":"17"},account_id="99999")
        self.assertIsNone(store.read(handoff.receipt_scope(UDID,TEAM)))

if __name__=="__main__":
    unittest.main()
