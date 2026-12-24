import base64
import contextlib
import hashlib
import json
from pathlib import Path
import tempfile
import time
import unittest
from unittest.mock import Mock, patch

import desktop
import handoff

TEAM = "FTB8PRW638"
UDID = "00008020-0123456789ABCDEF"
BUNDLE = f"app.zagstore.ios.{TEAM}"


class HandoffTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.scratch = Path(temporary.name)
        self.request = self.scratch / "request.json"
        self.leaf = b"running-certificate"
        self.scope = desktop.scope("signing-key", "12345", TEAM)
        self.device = Mock()
        self.device.usb_device.return_value = ("target", UDID)
        self.device.apps.return_value = [{"bundleIdentifier": "com.cwd43.gu29"}, {"bundleIdentifier": BUNDLE}]
        self.cache = Mock()
        self.cache.signer_tools.return_value = ("signer", "openssl")
        self.cache.build_swift.return_value = "crypto"
        self.store = Mock()
        self.store.read.side_effect = lambda key: (
            b"desktop-key" if key == self.scope else hashlib.sha256(self.leaf).hexdigest().encode()
        )

    def request_bytes(self, **changes):
        return json.dumps({
            "protocolVersion": 1, "bundle": BUNDLE, "team": TEAM, "udid": UDID,
            "keyScope": self.scope, "expires": time.time() + 300,
            "certificate": base64.b64encode(self.leaf).decode(), **changes,
        }).encode()

    def send(self, raw, replies=None, commands=None):
        self.device.copy_from_app.side_effect = lambda *args: args[-1].write_bytes(raw)
        answers = iter(replies or [hashlib.sha256(raw).hexdigest()[:24], "HANDOFF"])
        with patch.object(desktop, "Keychain", return_value=self.store), \
             patch.object(desktop, "command", side_effect=commands or [b"same-public", b"same-public", b"DER", b"ciphertext"]):
            return handoff.send(Path("."), self.cache, self.scratch, self.device, TEAM, lambda _: next(answers))


    def test_pairing_request_binds_bootstrap_device_bundle_and_expiry(self):
        import uuid
        bootstrap = str(uuid.uuid4())
        transaction = str(uuid.uuid4())
        expiry = time.time() + 120
        data = {"protocolVersion": 1, "bootstrap": bootstrap, "transaction": transaction,
                "bundle": BUNDLE, "udid": UDID, "transport": "lockdown",
                "accepts": ["lockdown-pair-record-v1"], "expires": expiry,
                "recipient": base64.b64encode(b"x" * 32).decode()}
        self.assertEqual(handoff.pairing_request(json.dumps(data).encode(), bootstrap, UDID, BUNDLE, expiry), data)
        for changes in ({"bootstrap": "wrong"}, {"udid": "wrong"}, {"bundle": "wrong"},
                        {"protocolVersion": True}, {"transport": "network"}, {"expires": time.time() - 1},
                        {"expires": time.time() + 601}, {"recipient": "bad"}, {"transaction": "bad"}):
            with self.subTest(changes=changes), self.assertRaises(ValueError):
                handoff.pairing_request(json.dumps({**data, **changes}).encode(), bootstrap, UDID, BUNDLE, expiry)

    def test_modern_request_is_transport_bound_and_initial_only(self):
        import uuid
        bootstrap = str(uuid.uuid4())
        expires = time.time() + 120
        data = {"protocolVersion": 1, "bootstrap": bootstrap,
                "transaction": str(uuid.uuid4()), "bundle": BUNDLE, "udid": UDID,
                "transport": "rppairing", "accepts": ["remote-pair-record-v1", "pairing-failure-v1"],
                "expires": expires, "recipient": base64.b64encode(b"x" * 32).decode()}
        raw = json.dumps(data).encode()
        self.assertEqual(handoff.pairing_request(raw, bootstrap, UDID, BUNDLE, expires, modern=True), data)
        with self.assertRaises(ValueError):
            handoff.pairing_request(raw, bootstrap, UDID, BUNDLE, expires)
        for changes in ({"transport": "lockdown"}, {"accepts": ["lockdown-pair-record-v1"]},
                        {"current": {"hostIDDigest": "a" * 64, "verified": True}},
                        {"udid": "00008020-0000000000000000"}, {"expires": time.time() - 1}):
            with self.subTest(changes=changes), self.assertRaises(ValueError):
                handoff.pairing_request(json.dumps({**data, **changes}).encode(),
                                        bootstrap, UDID, BUNDLE, expires, modern=True)

    def test_modern_record_digest_requires_exact_shape(self):
        import plistlib
        import uuid
        host = str(uuid.uuid4())
        record = {"identifier": host, "public_key": b"p" * 32,
                  "private_key": b"k" * 32, "alt_irk": b"i" * 16}
        self.assertEqual(handoff.modern_record_host_digest(plistlib.dumps(record)),
                         hashlib.sha256(host.encode()).hexdigest())
        for change in ({"identifier": "invalid"}, {"private_key": b"short"},
                       {"alt_irk": b""}, {"HostID": "legacy"}):
            with self.subTest(change=change), self.assertRaises(ValueError):
                handoff.modern_record_host_digest(plistlib.dumps({**record, **change}))

    def test_pairing_ack_does_not_confuse_staged_and_verified(self):
        transaction = "transaction"
        digest = "a" * 64
        ack = {"protocolVersion": 1, "transaction": transaction, "status": "staged",
               "reason": None, "hostIDDigest": digest, "installationVerified": False}
        self.assertEqual(handoff.pairing_ack(json.dumps(ack).encode(), transaction, digest),
                         {"pairing_transfer": "staged", "installation_verified": False})
        for changes in ({"transaction": "wrong"}, {"hostIDDigest": "b" * 64},
                        {"installationVerified": "true"}, {"status": "invented"}):
            with self.assertRaises(ValueError):
                handoff.pairing_ack(json.dumps({**ack, **changes}).encode(), transaction, digest)
        declined = {**ack, "transaction": None, "status": "declined", "hostIDDigest": None}
        self.assertEqual(handoff.pairing_ack(json.dumps(declined).encode(), None, None)["pairing_transfer"], "declined")
        # Swift's synthesized Codable omits nil optional properties.
        del declined["transaction"]
        self.assertEqual(handoff.pairing_ack(json.dumps(declined).encode(), None, None)["pairing_transfer"], "declined")
        with self.assertRaises(ValueError):
            handoff.pairing_ack(json.dumps(declined).encode(), transaction, digest)

    def test_pairing_failure_is_negotiated_and_bound_to_exact_request(self):
        secret = b"s" * 32
        bootstrap = "bootstrap"
        request = {"transaction": "transaction", "accepts": ["lockdown-pair-record-v1"]}
        raw = b"exact authenticated request"
        with self.assertRaises(ValueError):
            handoff.pairing_failure_wire(secret, bootstrap, request, raw)
        request["accepts"].append(handoff.PAIRING_FAILURE_CAPABILITY)
        wire = handoff.pairing_failure_wire(secret, bootstrap, request, raw)
        payload = json.loads(handoff.unwrap(secret, bootstrap, "pairing-failure", wire,
            wire_limit=handoff.PAIRING_WIRE, payload_limit=handoff.PAIRING_PAYLOAD))
        self.assertEqual(payload, {"protocolVersion": 1, "transaction": "transaction",
            "requestSHA256": hashlib.sha256(raw).hexdigest(), "reason": "preparation-failed"})
        with self.assertRaises(ValueError):
            handoff.unwrap(secret, bootstrap, "pairing-response", wire,
                wire_limit=handoff.PAIRING_WIRE, payload_limit=handoff.PAIRING_PAYLOAD)

    def test_negotiated_preparation_failure_retries_same_wire_without_second_host(self):
        import uuid
        secret = b"s" * 32
        bootstrap, transaction = str(uuid.uuid4()), str(uuid.uuid4())
        expiry = time.time() + 120
        for negotiated in (False, True):
            with self.subTest(negotiated=negotiated):
                self.device.reset_mock()
                accepts = ["lockdown-pair-record-v1"]
                if negotiated:
                    accepts.append(handoff.PAIRING_FAILURE_CAPABILITY)
                raw = json.dumps({"protocolVersion": 1, "bootstrap": bootstrap,
                    "transaction": transaction, "bundle": BUNDLE, "udid": UDID,
                    "transport": "lockdown", "accepts": accepts, "expires": expiry,
                    "recipient": base64.b64encode(b"x" * 32).decode()}).encode()
                writes = []
                def read(target, bundle, remote, local):
                    if remote != handoff.PAIRING_REQUEST:
                        raise ValueError("no acknowledgement")
                    local.write_bytes(handoff.wrap(secret, bootstrap, "pairing-request", raw))
                def write(target, bundle, local, remote):
                    self.assertEqual(remote, handoff.PAIRING_RESPONSE)
                    writes.append(local.read_bytes())
                    if len(writes) == 1:
                        raise ValueError("USB interrupted")
                self.device.copy_from_app.side_effect = read
                self.device.copy_to_app.side_effect = write
                self.device.prepare_zag_pairing.side_effect = ValueError("private native error")
                args = (Path("."), self.cache, self.scratch, self.device, "target",
                        UDID, BUNDLE, secret, bootstrap, expiry, time.monotonic() + 120,
                        lambda: None, lambda _: None)
                with patch.object(time, "sleep"):
                    if negotiated:
                        self.assertEqual(handoff.pairing_exchange(*args),
                            {"pairing_transfer": "unconfirmed", "installation_verified": False})
                        self.assertEqual(len(writes), 2)
                        self.assertEqual(writes[0], writes[1])
                        payload = handoff.unwrap(secret, bootstrap, "pairing-failure", writes[0])
                        self.assertNotIn(b"private native error", payload)
                        self.assertEqual(json.loads(payload)["requestSHA256"], hashlib.sha256(raw).hexdigest())
                    else:
                        with self.assertRaises(ValueError):
                            handoff.pairing_exchange(*args)
                        self.assertEqual(writes, [])
                self.device.prepare_zag_pairing.assert_called_once()
                self.assertFalse(list(self.scratch.iterdir()))

    def test_dedicated_record_requires_complete_native_shape(self):
        import plistlib
        record = {"HostID": "dedicated", "SystemBUID": "system", "UDID": UDID,
                  "HostCertificate": b"host", "HostPrivateKey": b"private",
                  "RootCertificate": b"root", "RootPrivateKey": b"root-private",
                  "DeviceCertificate": b"device", "WiFiMACAddress": "00:11:22:33:44:55"}
        self.assertEqual(handoff.dedicated_record_host_digest(plistlib.dumps(record), UDID),
                         hashlib.sha256(b"dedicated").hexdigest())
        for field in record:
            with self.subTest(field=field), self.assertRaises(ValueError):
                handoff.dedicated_record_host_digest(
                    plistlib.dumps({k: v for k, v in record.items() if k != field}), UDID)
        for changes in ({"RootPrivateKey": "not data"}, {"WiFiMACAddress": b"not text"},
                        {"UDID": "different"}, {"EscrowBag": "not data"}):
            with self.subTest(changes=changes), self.assertRaises(ValueError):
                handoff.dedicated_record_host_digest(plistlib.dumps({**record, **changes}), UDID)

    def test_pairing_exchange_retries_identical_ciphertext_and_waits_for_activation(self):
        import plistlib
        import uuid
        secret = b"s" * 32
        bootstrap = str(uuid.uuid4())
        transaction = str(uuid.uuid4())
        expiry = time.time() + 120
        request = json.dumps({"protocolVersion": 1, "bootstrap": bootstrap,
            "transaction": transaction, "bundle": BUNDLE, "udid": UDID,
            "transport": "lockdown", "accepts": ["lockdown-pair-record-v1"],
            "expires": expiry, "recipient": base64.b64encode(b"x" * 32).decode()}).encode()
        host = str(uuid.uuid4())
        record = plistlib.dumps({"HostID": host, "SystemBUID": str(uuid.uuid4()),
            "HostCertificate": b"host", "HostPrivateKey": b"private",
            "RootCertificate": b"root", "RootPrivateKey": b"root-private",
            "WiFiMACAddress": "00:11:22:33:44:55", "DeviceCertificate": b"device", "UDID": UDID})
        digest = hashlib.sha256(host.encode()).hexdigest()
        writes, phases = [], []
        reads = 0
        def copy_from(target, bundle, remote, local):
            nonlocal reads
            self.assertEqual((target, bundle), ("target", BUNDLE))
            if remote == handoff.PAIRING_REQUEST:
                payload = handoff.wrap(secret, bootstrap, "pairing-request", request)
            elif len(writes) >= 2:
                reads += 1
                ack = {"protocolVersion": 1, "transaction": transaction,
                       "status": "staged" if reads == 1 else "activated",
                       "hostIDDigest": digest, "installationVerified": reads > 1}
                payload = handoff.wrap(secret, bootstrap, "pairing-ack", json.dumps(ack).encode())
            else:
                raise ValueError("no acknowledgement yet")
            local.write_bytes(payload)
        def copy_to(target, bundle, local, remote):
            self.assertEqual((target, bundle, remote), ("target", BUNDLE, handoff.PAIRING_RESPONSE))
            writes.append(local.read_bytes())
            if len(writes) == 1:
                raise ValueError("USB disconnected")
        self.device.copy_from_app.side_effect = copy_from
        self.device.copy_to_app.side_effect = copy_to
        self.device.prepare_zag_pairing.side_effect = lambda target, path: path.write_bytes(record)
        with patch.object(desktop, "command", return_value=b'{"sender":"test","box":"sealed"}') as seal, \
             patch.object(time, "sleep"):
            result = handoff.pairing_exchange(Path("."), self.cache, self.scratch, self.device,
                "target", UDID, BUNDLE, secret, bootstrap, expiry, time.monotonic() + 120,
                lambda: None, lambda _: None, phases.append)
        self.assertEqual(result, {"pairing_transfer": "activated", "installation_verified": True})
        self.assertEqual(len(writes), 2)
        self.assertEqual(writes[0], writes[1])
        self.device.prepare_zag_pairing.assert_called_once()
        seal.assert_called_once()
        self.assertIn("pairing_staged", phases)
        self.assertFalse(list(self.scratch.iterdir()))


    def test_private_handoff_files_are_exclusive_mode_0600(self):
        target = self.scratch / "private-bootstrap.json"
        handoff.private_write(target, b"transaction-secret")
        self.assertEqual(target.read_bytes(), b"transaction-secret")
        self.assertEqual(target.stat().st_mode & 0o777, 0o600)
        with self.assertRaises(FileExistsError):
            handoff.private_write(target, b"second")
        self.assertEqual(target.read_bytes(), b"transaction-secret")
        for invalid in (b"", b"x" * (handoff.MAX_WIRE_SIZE + 1)):
            with self.assertRaises(ValueError):
                handoff.private_write(self.scratch / "invalid.json", invalid)

    def test_private_handoff_refuses_symlinks(self):
        original = self.scratch / "original"
        original.write_bytes(b"keep")
        target = self.scratch / "link"
        target.symlink_to(original)
        with self.assertRaises(FileExistsError):
            handoff.private_write(target, b"secret")
        self.assertEqual(original.read_bytes(), b"keep")

    def test_same_scoped_identity_goes_only_to_the_experimental_app_as_ciphertext(self):
        result = self.send(self.request_bytes())
        self.assertEqual(result["handoff_delivered"], BUNDLE)
        sent = self.scratch / "handoff-response.json"
        self.assertEqual(sent.read_bytes(), b"ciphertext")
        self.device.copy_to_app.assert_called_once_with("target", BUNDLE, sent, handoff.RESPONSE)
        self.assertEqual(self.store.read.call_args.args, (self.scope,))
        self.store.write.assert_not_called()

    def test_refuses_wrong_device_team_bundle_and_expired_request(self):
        for fields in ({"udid": "0" * 40}, {"team": "WRONGTEAM1"}, {"bundle": "com.cwd43.gu29"},
                       {"expires": time.time() - 1}):
            with self.subTest(fields=fields):
                with self.assertRaises(ValueError):
                    self.send(self.request_bytes(**fields))
        self.cache.signer_tools.assert_not_called()
        self.device.copy_to_app.assert_not_called()

    def test_code_mismatch_never_reads_a_key(self):
        with self.assertRaisesRegex(ValueError, "does not match"):
            self.send(self.request_bytes(), replies=["0" * 24])
        self.store.read.assert_not_called()
        self.device.copy_to_app.assert_not_called()

    def test_mismatched_key_and_unavailable_scope_never_send(self):
        with self.assertRaisesRegex(ValueError, "private key does not match"):
            self.send(self.request_bytes(), commands=[b"key-public", b"wrong-public"])
        self.store.read.side_effect = lambda _: None
        with self.assertRaisesRegex(ValueError, "unavailable"):
            self.send(self.request_bytes(keyScope=desktop.scope("signing-key", "other-account", TEAM)))
        self.device.copy_to_app.assert_not_called()

    def test_cancel_or_interrupted_read_never_exports_key(self):
        raw = self.request_bytes()
        with self.assertRaisesRegex(ValueError, "cancelled"):
            self.send(raw, replies=[hashlib.sha256(raw).hexdigest()[:24], "cancel"])
        self.assertNotIn(self.scope, [call.args[0] for call in self.store.read.call_args_list])
        self.device.copy_to_app.assert_not_called()


    def test_automatic_setup_authenticates_request_response_and_completion(self):
        from types import SimpleNamespace
        state = SimpleNamespace(sent=False, delivery_attempts=0)

        def copy_to(target, bundle, local, remote):
            self.assertEqual((target, bundle), ("target", BUNDLE))
            if remote == handoff.BOOTSTRAP:
                state.bootstrap = json.loads(local.read_bytes())
                self.assertEqual(state.bootstrap["pairingCapabilities"], ["pairing-retained-v1"])
                state.secret = base64.b64decode(state.bootstrap["secret"])
                state.request = self.request_bytes(expires=state.bootstrap["expires"] - 10)
            elif remote == handoff.SETUP_RESPONSE:
                state.delivery_attempts += 1
                if state.delivery_attempts == 1:
                    raise ValueError("USB disconnected")
                self.assertEqual(handoff.unwrap(state.secret, state.bootstrap["id"], "response", local.read_bytes()),
                                 b"ciphertext")
                state.sent = True

        def copy_from(target, bundle, remote, local):
            self.assertEqual((target, bundle), ("target", BUNDLE))
            if remote == handoff.SETUP_REQUEST:
                local.write_bytes(handoff.wrap(state.secret, state.bootstrap["id"], "request", state.request))
            elif remote == handoff.ACKNOWLEDGEMENT:
                self.assertTrue(state.sent)
                digest = hashlib.sha256(state.request).digest()
                local.write_bytes(handoff.wrap(state.secret, state.bootstrap["id"], "verified", digest))

        self.device.copy_to_app.side_effect = copy_to
        self.device.copy_from_app.side_effect = copy_from
        with patch.object(handoff, "encrypt", return_value=b"ciphertext") as encrypt, \
             patch.object(handoff.time, "sleep") as wait:
            result = handoff.automatic(Path("."), self.cache, self.scratch, self.device, "target", UDID, TEAM,
                                       self.scope, self.leaf, b"existing-key", "openssl",
                                       {"bundleIdentifier": BUNDLE}, notify=Mock())
        self.assertEqual(result, {"signing_setup": "verified", "signing_identity": "verified",
                                  "identity_fingerprint": hashlib.sha256(self.leaf).hexdigest(),
                                  "handoff_transaction": state.bootstrap["id"]})
        self.assertEqual(state.bootstrap["identityCapabilities"],
                         [handoff.IDENTITY_REJECTION_CAPABILITY, handoff.IDENTITY_KEPT_CAPABILITY])
        self.assertEqual(state.bootstrap["hostPlatform"], handoff.host_platform())

        self.device.launch_app.assert_called_once_with("target", BUNDLE)
        self.assertFalse((self.scratch / "setup-bootstrap.json").exists())
        encrypt.assert_called_once()
        wait.assert_called_once_with(2)
        self.assertEqual(state.delivery_attempts, 2)

    def test_host_platform_names_the_sending_computer(self):
        with patch.object(handoff.os, "name", "nt"):
            self.assertEqual(handoff.host_platform(), "windows")
        with patch.object(handoff.os, "name", "posix"), patch.object(handoff.sys, "platform", "darwin"):
            self.assertEqual(handoff.host_platform(), "macos")
        with patch.object(handoff.os, "name", "posix"), patch.object(handoff.sys, "platform", "linux"):
            self.assertEqual(handoff.host_platform(), "other")

    def test_pairing_only_continuation_after_identity_conflict(self):
        # The device never acknowledges signing success; the separately
        # authenticated continuation must still reach the pairing exchange.
        self.device.device_info = {"ProductType": "iPhone10,1", "ProductVersion": "16.7.16"}
        self.device.native_install_dev = True
        self.device.target_transport = "usb"
        state = {}
        def copy_to(target, bundle, local, remote):
            if remote == handoff.BOOTSTRAP:
                boot = json.loads(local.read_bytes())
                self.assertIn(handoff.PAIRING_WITHOUT_IDENTITY, boot["pairingCapabilities"])
                state["id"] = boot["id"]
                state["secret"] = base64.b64decode(boot["secret"])
                state["request"] = self.request_bytes(expires=boot["expires"] - 10)
            else:
                self.assertEqual(remote, handoff.SETUP_RESPONSE)
        def copy_from(target, bundle, remote, local):
            if remote == handoff.SETUP_REQUEST:
                label, payload = "request", state["request"]
            else:
                self.assertEqual(remote, handoff.ACKNOWLEDGEMENT)
                label, payload = "pairing-only", b""
            local.write_bytes(handoff.wrap(state["secret"], state["id"], label, payload))
        self.device.copy_to_app.side_effect = copy_to
        self.device.copy_from_app.side_effect = copy_from
        with patch.dict(handoff.os.environ, {"ZAG_PAIRING_HANDOFF_DEV": "1"}), \
             patch.object(handoff, "encrypt", return_value=b"ciphertext"), \
             patch.object(handoff, "pairing_exchange", return_value={"pairing_transfer": "activated", "installation_verified": False}) as exchange:
            result = handoff.automatic(Path("."), self.cache, self.scratch, self.device,
                                       "target", UDID, TEAM, self.scope, self.leaf,
                                       b"existing-key", "openssl", {"bundleIdentifier": BUNDLE}, notify=Mock())
        self.assertEqual(result, {"signing_setup": "incomplete", "pairing_transfer": "activated", "installation_verified": False,
                                  "signing_identity": "not_adopted",
                                  "identity_fingerprint": hashlib.sha256(self.leaf).hexdigest(),
                                  "handoff_transaction": state["id"]})
        exchange.assert_called_once()

    def test_imported_identity_does_not_claim_renewal_verification(self):
        state = {}
        def copy_to(target, bundle, local, remote):
            self.assertEqual((target, bundle), ("target", BUNDLE))
            if remote == handoff.BOOTSTRAP:
                bootstrap = json.loads(local.read_bytes())
                state["id"] = bootstrap["id"]
                state["secret"] = base64.b64decode(bootstrap["secret"])
                state["request"] = self.request_bytes(expires=bootstrap["expires"] - 10)
            else:
                self.assertEqual(remote, handoff.SETUP_RESPONSE)
        def copy_from(target, bundle, remote, local):
            self.assertEqual((target, bundle), ("target", BUNDLE))
            if remote == handoff.SETUP_REQUEST:
                label, payload = "request", state["request"]
            else:
                self.assertEqual(remote, handoff.ACKNOWLEDGEMENT)
                label, payload = "imported", hashlib.sha256(state["request"]).digest()
            local.write_bytes(handoff.wrap(state["secret"], state["id"], label, payload))
        self.device.copy_to_app.side_effect = copy_to
        self.device.copy_from_app.side_effect = copy_from
        with patch.object(handoff, "encrypt", return_value=b"ciphertext"):
            result = handoff.automatic(Path("."), self.cache, self.scratch, self.device,
                                       "target", UDID, TEAM, self.scope, self.leaf,
                                       b"existing-key", "openssl", {"bundleIdentifier": BUNDLE}, notify=Mock())
        self.assertEqual(result, {"signing_setup": "incomplete", "signing_identity": "imported",
                                  "identity_fingerprint": hashlib.sha256(self.leaf).hexdigest(),
                                  "handoff_transaction": state["id"]})

    def run_completion(self, acknowledgements, *, pairing=False, clock=None):
        """Drive one automatic setup whose final acknowledgements are scripted.
        Each entry is (label, payload) or None for "nothing written yet"."""
        if pairing:
            self.device.device_info = {"ProductType": "iPad11,6", "ProductVersion": "16.7.16"}
            self.device.native_install_dev = True
            self.device.target_transport = "usb"
        state = {"acks": list(acknowledgements), "responses": 0}
        def copy_to(target, bundle, local, remote):
            if remote == handoff.BOOTSTRAP:
                boot = json.loads(local.read_bytes())
                state.update(id=boot["id"], secret=base64.b64decode(boot["secret"]), boot=boot,
                             request=self.request_bytes(expires=boot["expires"] - 10))
            else:
                self.assertEqual(remote, handoff.SETUP_RESPONSE)
                state["responses"] += 1
        def copy_from(target, bundle, remote, local):
            if remote == handoff.SETUP_REQUEST:
                local.write_bytes(handoff.wrap(state["secret"], state["id"], "request", state["request"]))
                return
            self.assertEqual(remote, handoff.ACKNOWLEDGEMENT)
            item = state["acks"].pop(0) if state["acks"] else None
            if item is None:
                raise OSError("No acknowledgement yet")
            label, payload = item
            if callable(payload):
                payload = payload(state["request"])
            local.write_bytes(handoff.wrap(state["secret"], state["id"], label, payload))
        self.device.copy_to_app.side_effect = copy_to
        self.device.copy_from_app.side_effect = copy_from
        notify = Mock()
        ticks = iter(range(0, 10 ** 7, 7))
        patches = [patch.object(handoff, "encrypt", return_value=b"ciphertext"), patch.object(handoff.time, "sleep"),
                   patch.object(handoff.time, "monotonic", side_effect=clock or (lambda: next(ticks)))]
        if pairing:
            patches.append(patch.dict(handoff.os.environ, {"ZAG_PAIRING_HANDOFF_DEV": "1"}))
            patches.append(patch.object(handoff, "pairing_exchange",
                                        return_value={"pairing_transfer": "activated", "installation_verified": False}))
        with contextlib.ExitStack() as stack:
            mocks = [stack.enter_context(item) for item in patches]
            result = handoff.automatic(Path("."), self.cache, self.scratch, self.device, "target", UDID, TEAM,
                                       self.scope, self.leaf, b"existing-key", "openssl",
                                       {"bundleIdentifier": BUNDLE}, notify=notify)
        return result, state, notify, mocks

    def test_receiver_rejection_reports_each_reason_without_claiming_adoption(self):
        stored = hashlib.sha256(b"other-certificate").hexdigest()
        for code in handoff.IDENTITY_REJECTIONS:
            with self.subTest(code=code):
                payload = lambda request: json.dumps({"code": code, "stored": stored, "storedActive": True,
                                                      "request": hashlib.sha256(request).hexdigest()}).encode()
                result, state, notify, _ = self.run_completion([("rejected", payload)])
                self.assertEqual(result, {"signing_setup": "incomplete", "signing_identity": "rejected",
                                          "identity_rejection": code, "device_identity_fingerprint": stored,
                                          "identity_guidance": handoff.IDENTITY_REJECTIONS[code],
                                          "device_identity_active": True,
                                          "identity_fingerprint": hashlib.sha256(self.leaf).hexdigest(),
                                          "handoff_transaction": state["id"]})
                self.assertIn(handoff.IDENTITY_REJECTIONS[code], [call.args[0] for call in notify.call_args_list])
                self.assertEqual(state["responses"], 1)

    def test_rejected_identity_still_allows_separate_pairing(self):
        payload = lambda request: json.dumps({"code": "existing-identity-active",
                                              "request": hashlib.sha256(request).hexdigest()}).encode()
        result, state, _, mocks = self.run_completion([("rejected", payload), None, ("pairing-only", b"")], pairing=True)
        self.assertEqual(result["signing_identity"], "rejected")
        self.assertEqual(result["identity_rejection"], "existing-identity-active")
        self.assertEqual(result["pairing_transfer"], "activated")
        self.assertEqual(result["signing_setup"], "incomplete")
        mocks[-1].assert_called_once()

    def test_malformed_or_unknown_rejection_is_refused(self):
        def bound(**fields):
            return lambda request: json.dumps({"request": hashlib.sha256(request).hexdigest(), **fields}).encode()
        for payload in (b"{}", bound(code="unknown"), bound(code="pending-request", stored="XYZ"),
                        bound(code="pending-request", extra=1), bound(code="pending-request", storedActive="yes"),
                        bound(code="pending-request", storedActive=1),
                        b'{"code":"pending-request"}',  # not bound to a request
                        b'{"code":"pending-request","request":"' + b"0" * 64 + b'"}'):
            with self.subTest(payload=payload), self.assertRaisesRegex(ValueError, "Invalid identity rejection"):
                self.run_completion([("rejected", payload)])

    def test_kept_device_identity_is_ready_without_a_new_certificate(self):
        stored = hashlib.sha256(b"device-created-certificate").hexdigest()
        payload = lambda request: json.dumps({"stored": stored, "request": hashlib.sha256(request).hexdigest()}).encode()
        result, state, notify, _ = self.run_completion([("kept", payload)])
        self.assertEqual(result["signing_setup"], "incomplete")
        self.assertEqual(result["signing_identity"], "kept_existing")
        self.assertEqual(result["device_identity_fingerprint"], stored)
        self.assertEqual(result["identity_fingerprint"], hashlib.sha256(self.leaf).hexdigest())
        self.assertIn(handoff.KEPT_GUIDANCE, [call.args[0] for call in notify.call_args_list])
        self.assertEqual(state["responses"], 1)

    def test_kept_answer_for_another_request_or_malformed_is_refused(self):
        earlier = hashlib.sha256(b"earlier request").hexdigest()
        stored = hashlib.sha256(b"x").hexdigest()
        for payload in (json.dumps({"stored": stored, "request": earlier}).encode(),
                        lambda r: json.dumps({"request": hashlib.sha256(r).hexdigest()}).encode(),
                        lambda r: json.dumps({"stored": "zz", "request": hashlib.sha256(r).hexdigest()}).encode(),
                        lambda r: json.dumps({"stored": stored, "request": hashlib.sha256(r).hexdigest(), "extra": 1}).encode()):
            with self.subTest(payload=payload), self.assertRaisesRegex(ValueError, "Invalid identity answer"):
                self.run_completion([("kept", payload)])

    def test_rejection_for_another_request_cannot_be_replayed(self):
        # Authentic for this transaction, but answering an earlier request.
        earlier = hashlib.sha256(b"earlier request").hexdigest()
        payload = json.dumps({"code": "existing-identity-inactive", "request": earlier}).encode()
        with self.assertRaisesRegex(ValueError, "Invalid identity rejection"):
            self.run_completion([("rejected", payload)])

    def test_unverified_identity_is_never_described_as_replaceable(self):
        guidance = handoff.IDENTITY_REJECTIONS["existing-identity-unverified"]
        self.assertIn("Nothing was changed", guidance)
        self.assertNotIn("replace", guidance.lower())
        for text in handoff.IDENTITY_REJECTIONS.values():
            self.assertNotRegex(text.lower(), r"download.*(key|identity)|recover.*key from apple")

    def test_delivery_without_acknowledgement_is_unconfirmed_not_failed_or_adopted(self):
        result, state, notify, _ = self.run_completion([])
        self.assertEqual(result, {"signing_setup": "incomplete", "signing_identity": "unconfirmed",
                                  "identity_guidance": handoff.UNCONFIRMED_GUIDANCE,
                                  "identity_fingerprint": hashlib.sha256(self.leaf).hexdigest(),
                                  "handoff_transaction": state["id"]})
        self.assertEqual(state["responses"], 1)
        self.assertTrue(any("has not confirmed" in call.args[0] for call in notify.call_args_list))

    def test_acknowledgement_for_a_different_request_is_rejected(self):
        with self.assertRaisesRegex(ValueError, "different request"):
            self.run_completion([("verified", hashlib.sha256(b"another request").digest())])

    def test_repeated_handoff_sends_the_same_certificate_binding(self):
        fingerprints = set()
        for _ in range(2):
            result, state, _, _ = self.run_completion([])
            fingerprints.add(result["identity_fingerprint"])
            self.assertEqual(base64.b64decode(state["boot"]["certificate"]), self.leaf)
        self.assertEqual(fingerprints, {hashlib.sha256(self.leaf).hexdigest()})

    def test_account_candidate_has_a_separate_authenticated_exchange(self):
        state = {"phase": "account-request"}
        credential = json.dumps({"token": {"accountID": "12345", "token": "synthetic",
                                            "expiresAtMs": int((time.time() + 300) * 1000)},
                                 "email": "test@example.invalid"}).encode()
        def copy_to(target, bundle, local, remote):
            self.assertEqual((target, bundle), ("target", BUNDLE))
            if remote == handoff.BOOTSTRAP:
                bootstrap = json.loads(local.read_bytes())
                self.assertTrue(bootstrap["accountTransfer"])
                self.assertNotIn(credential, local.read_bytes())
                state["id"] = bootstrap["id"]
                state["secret"] = base64.b64decode(bootstrap["secret"])
                state["account"] = self.request_bytes(expires=bootstrap["expires"] - 10)
                state["signing"] = self.request_bytes(expires=bootstrap["expires"] - 10, nonce="new")
            elif state["phase"] == "account-request":
                self.assertEqual(remote, handoff.SETUP_RESPONSE)
                self.assertEqual(handoff.unwrap(state["secret"], state["id"], "account-response",
                                                local.read_bytes()), b"encrypted-account")
                state["phase"] = "request"
            else:
                self.assertEqual(remote, handoff.SETUP_RESPONSE)
                self.assertEqual(handoff.unwrap(state["secret"], state["id"], "response",
                                                local.read_bytes()), b"encrypted-key")
                state["phase"] = "imported"
        def copy_from(target, bundle, remote, local):
            self.assertEqual((target, bundle), ("target", BUNDLE))
            phase = state["phase"]
            if phase == "imported":
                self.assertEqual(remote, handoff.ACKNOWLEDGEMENT)
                payload = hashlib.sha256(state["signing"]).digest()
            else:
                self.assertEqual(remote, handoff.SETUP_REQUEST)
                payload = state["account" if phase == "account-request" else "signing"]
            local.write_bytes(handoff.wrap(state["secret"], state["id"], phase, payload))
        self.device.copy_to_app.side_effect = copy_to
        self.device.copy_from_app.side_effect = copy_from
        with patch.object(handoff, "encrypt_payload", return_value=b"encrypted-account") as seal, \
             patch.object(handoff, "encrypt", return_value=b"encrypted-key"):
            result = handoff.automatic(Path("."), self.cache, self.scratch, self.device,
                                       "target", UDID, TEAM, self.scope, self.leaf, b"existing-key",
                                       "openssl", {"bundleIdentifier": BUNDLE}, notify=Mock(),
                                       account_credential=credential)
        self.assertEqual(result, {"signing_setup": "incomplete", "signing_identity": "imported",
                                  "identity_fingerprint": hashlib.sha256(self.leaf).hexdigest(),
                                  "handoff_transaction": state["id"]})
        seal.assert_called_once()
        self.assertEqual(seal.call_args.args[-1], credential)
        self.assertFalse((self.scratch / "account-setup-request.json").exists())
        self.assertFalse((self.scratch / "account-setup-response.json").exists())

    def test_account_v2_transfers_identity_only_when_requested(self):
        raw = json.dumps({"kind": "apple-auth-state", "version": 1,
                          "files": {"identity.json": "e30=", "adi.pb": "AQI="}}).encode()
        credential = {"token": {"accountID": "12345", "token": "synthetic",
                                "expiresAtMs": int((time.time() + 300) * 1000)},
                      "email": "test@example.invalid",
                      "identity": base64.b64encode(raw).decode()}
        for label in ("account-request-v2", "account-request"):
            with self.subTest(label=label):
                state = {"phase": label}
                def copy_to(target, bundle, local, remote):
                    if remote == handoff.BOOTSTRAP:
                        boot = json.loads(local.read_bytes())
                        self.assertEqual(boot["accountTransferVersion"], 2)
                        self.assertNotIn("identity", boot)
                        state["id"] = boot["id"]
                        state["secret"] = base64.b64decode(boot["secret"])
                        state["account"] = self.request_bytes(expires=boot["expires"] - 10)
                        state["signing"] = self.request_bytes(expires=boot["expires"] - 10, nonce="new")
                    elif state["phase"] == label:
                        state["phase"] = "request"
                    else:
                        state["phase"] = "imported"
                def copy_from(target, bundle, remote, local):
                    phase = state["phase"]
                    payload = (hashlib.sha256(state["signing"]).digest() if phase == "imported"
                               else state["account"] if phase == label else state["signing"])
                    local.write_bytes(handoff.wrap(state["secret"], state["id"], phase, payload))
                self.device.copy_to_app.side_effect = copy_to
                self.device.copy_from_app.side_effect = copy_from
                with patch.object(handoff, "encrypt_payload", return_value=b"ciphertext") as seal, \
                     patch.object(handoff, "encrypt", return_value=b"encrypted-key"):
                    result = handoff.automatic(Path("."), self.cache, self.scratch, self.device,
                                               "target", UDID, TEAM, self.scope, self.leaf, b"key",
                                               "openssl", {"bundleIdentifier": BUNDLE}, notify=Mock(),
                                               account_credential=json.dumps(credential).encode())
                self.assertEqual(result["signing_setup"], "incomplete")
                seal.assert_called_once()
                sent = json.loads(seal.call_args.args[-1])
                self.assertEqual(sent["token"], credential["token"])
                if label == "account-request-v2":
                    self.assertEqual(sent["identity"], credential["identity"])
                    self.assertTrue(seal.call_args.kwargs["account_v2"])
                else:
                    self.assertNotIn("identity", sent)
                    self.assertFalse(seal.call_args.kwargs.get("account_v2", False))
                self.assertFalse((self.scratch / "account-setup-response.json").exists())

    def test_wrong_account_candidate_is_never_delivered(self):
        credential = json.dumps({"token": {"accountID": "99999", "token": "synthetic",
                                            "expiresAtMs": int((time.time() + 300) * 1000)}}).encode()
        with self.assertRaisesRegex(ValueError, "portable developer credential"):
            handoff.automatic(Path("."), self.cache, self.scratch, self.device,
                              "target", UDID, TEAM, self.scope, self.leaf, b"key",
                              "openssl", {"bundleIdentifier": BUNDLE}, notify=Mock(),
                              account_credential=credential)
        self.device.copy_to_app.assert_not_called()

    def test_automatic_wire_rejects_tampering_replay_and_unrelated_phase(self):
        secret = b"1" * 32
        wire = handoff.wrap(secret, "original", "request", b"payload")
        changed = json.loads(wire)
        changed["payload"] = base64.b64encode(b"changed").decode()
        for transaction, phase, candidate in (
            ("original", "request", json.dumps(changed).encode()),
            ("different", "request", wire),
            ("original", "verified", wire),
        ):
            with self.subTest(transaction=transaction, phase=phase), self.assertRaisesRegex(ValueError, "authentication"):
                handoff.unwrap(secret, transaction, phase, candidate)

    def test_existing_and_cancelled_setup_skip_private_key_delivery(self):
        from types import SimpleNamespace
        for label in ("existing", "cancelled"):
            with self.subTest(label=label):
                state = SimpleNamespace()

                def copy_to(_target, _bundle, local, remote):
                    self.assertEqual(remote, handoff.BOOTSTRAP)
                    state.bootstrap = json.loads(local.read_bytes())
                    state.secret = base64.b64decode(state.bootstrap["secret"])

                def copy_from(_target, _bundle, remote, local):
                    if remote == handoff.SETUP_REQUEST:
                        raise ValueError("No new request")
                    self.assertEqual(remote, handoff.ACKNOWLEDGEMENT)
                    digest = hashlib.sha256(self.leaf).digest() if label == "existing" else b""
                    local.write_bytes(handoff.wrap(state.secret, state.bootstrap["id"], label, digest))

                self.device.copy_to_app.side_effect = copy_to
                self.device.copy_from_app.side_effect = copy_from

                phases = []
                def setup():
                    return handoff.automatic(Path("."), self.cache, self.scratch, self.device, "target", UDID, TEAM,
                                             self.scope, self.leaf, b"existing-key", "openssl",
                                             {"bundleIdentifier": BUNDLE}, notify=Mock(), phase_changed=phases.append)

                with patch.object(handoff, "encrypt") as encrypt:
                    if label == "existing":
                        self.assertEqual(setup(), {"signing_setup": "verified"})
                    else:
                        with self.assertRaisesRegex(ValueError, "cancelled on the iPhone"):
                            setup()
                    encrypt.assert_not_called()
                    self.assertEqual(phases, ["delivering", "awaiting_app"])
