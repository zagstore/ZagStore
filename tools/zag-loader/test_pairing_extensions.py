import copy
import hashlib
import json
from pathlib import Path
import tempfile
import time
import unittest
from unittest.mock import Mock, patch

import handoff


class PairingExtensionTests(unittest.TestCase):
    candidate = "a" * 64
    previous = "b" * 64
    other = "c" * 64

    def setUp(self):
        self.expires = time.time() + 120
        self.deadline = time.monotonic() + 120
        self.request = {
            "transaction": "6E577877-F309-4359-85A5-5677BB4573C2",
            "expires": self.expires,
            "accepts": ["lockdown-pair-record-v1", "pairing-disposition-v1"],
            "current": {"hostIDDigest": self.previous, "verified": True},
        }
        self.base = {"protocolVersion": 1, "transaction": None, "status": "declined",
                     "installationVerified": False}

    @staticmethod
    def encode(value):
        return json.dumps(value).encode()

    def evidence(self):
        return {**self.base, "transaction": self.request["transaction"], "status": "kept",
                "disposition": {"version": 1, "requestSHA256": hashlib.sha256(self.encode(self.request)).hexdigest(),
                                "candidate": {"hostIDDigest": self.candidate, "state": "discarded"},
                                "active": {"hostIDDigest": self.previous, "verifiedSession": True},
                                "staged": False, "rollbackPending": False}}

    def valid(self, ack, **overrides):
        args = {"raw": self.encode(ack), "request_raw": self.encode(self.request),
                "delivered_digest": self.candidate, "expires": self.expires, "deadline": self.deadline}
        return handoff.pairing_disposition_valid(**(args | overrides))

    def test_retained_and_legacy_outcomes(self):
        retained = {**self.base, "setupOutcome": "retained",
                    "retained": {"hostIDDigest": self.previous, "verified": True}}
        self.assertEqual(handoff.pairing_setup_outcome(self.encode(retained)), "retained")
        del retained["transaction"]
        self.assertEqual(handoff.pairing_setup_outcome(self.encode(retained)), "retained")
        for outcome in ("failed", "declined"):
            self.assertEqual(handoff.pairing_setup_outcome(self.encode({**self.base, "setupOutcome": outcome})), outcome)
        self.assertEqual(handoff.pairing_setup_outcome(self.encode(self.base)), "declined")

        for key in retained.keys() - {"transaction"}:
            with self.subTest(missing=key):
                self.assertEqual(handoff.pairing_setup_outcome(
                    self.encode({k: v for k, v in retained.items() if k != key})), "declined")
        for change in ({"transaction": ""}, {"transaction": 0}, {"status": "unsupported"},
                       {"status": "kept"}, {"protocolVersion": True}, {"protocolVersion": 1.0},
                       {"protocolVersion": "1"}, {"installationVerified": 0}, {"installationVerified": True},
                       {"setupOutcome": "unknown"}, {"setupOutcome": 0}, {"disposition": None},
                       {"extra": None}, {"reason": None}, {"hostIDDigest": None}, {"retained": None},
                       {"setupOutcome": "declined"}, {"setupOutcome": "failed"}):
            with self.subTest(change=change):
                self.assertEqual(handoff.pairing_setup_outcome(self.encode(retained | change)), "declined")
        for evidence in ({"hostIDDigest": self.previous}, {"verified": True},
                         {"hostIDDigest": self.previous, "verified": True, "extra": 0},
                         *({"hostIDDigest": self.previous, "verified": value} for value in (False, 1, "true", None)),
                         *({"hostIDDigest": value, "verified": True} for value in (self.previous.upper(), "b", 1, None))):
            with self.subTest(evidence=evidence):
                self.assertEqual(handoff.pairing_setup_outcome(self.encode(retained | {"retained": evidence})), "declined")
        self.assertEqual(handoff.pairing_setup_outcome(b'{"status":"kept",' + self.encode(retained)[1:]), "declined")

    def test_requestless_authenticated_outcomes_never_prepare_candidate(self):
        for outcome in ("retained", "failed", "declined"):
            with self.subTest(outcome=outcome), tempfile.TemporaryDirectory() as directory:
                secret, bootstrap = b"x" * 32, "current-bootstrap"
                device = Mock()
                ack = {**self.base, "setupOutcome": outcome}
                if outcome == "retained":
                    ack["retained"] = {"hostIDDigest": self.previous, "verified": True}
                raw = self.encode(ack)
                wires = iter([
                    handoff.wrap(secret, "old-bootstrap", "pairing-ack", raw),
                    handoff.wrap(secret, bootstrap, "pairing-request", raw),
                    handoff.wrap(secret, bootstrap, "pairing-ack", raw),
                ])

                def copy_from(_target, _bundle, remote, local):
                    if remote != handoff.PAIRING_ACK:
                        raise OSError("No request")
                    local.write_bytes(next(wires))

                device.copy_from_app.side_effect = copy_from
                with patch.object(time, "sleep"):
                    result = handoff.pairing_exchange(Path("."), Mock(), Path(directory), device,
                        "usb", "device", "bundle", secret, bootstrap, self.expires, self.deadline,
                        lambda: None, lambda _: None)
                self.assertEqual(result, {"pairing_transfer": outcome, "installation_verified": False})
                device.prepare_zag_pairing.assert_not_called()
                device.copy_to_app.assert_not_called()
                self.assertEqual(device.copy_from_app.call_count, 5)
                self.assertFalse(list(Path(directory).iterdir()))

    def test_disposition_mutations(self):
        good = self.evidence()
        self.assertTrue(self.valid(good))
        missing = object()
        mutations = {
            ("protocolVersion",): (missing, 2, True, 1.0, "1"),
            ("transaction",): (missing, None, 1, "different", self.request["transaction"].lower()),
            ("status",): (missing, 1, "rejected", "activated", "staged", "unchanged", "declined", "unsupported"),
            ("reason",): ("busy", 1, False, {}),
            ("hostIDDigest",): (self.previous, self.candidate.upper(), 1),
            ("installationVerified",): (missing, 0, "false", None),
            ("extra",): (True,),
            ("setupOutcome",): ("retained",),
            ("retained",): (None,),
            ("disposition",): (missing, None, []),
            ("disposition", "version"): (missing, 2, 1.5, 1.0, True, "1"),
            ("disposition", "requestSHA256"): (missing, self.other, good["disposition"]["requestSHA256"].upper(), 1),
            ("disposition", "staged"): (missing, True, 0, "false"),
            ("disposition", "rollbackPending"): (missing, True, 0, "false"),
            ("disposition", "note"): ("extra",),
            ("disposition", "candidate"): (missing, None, []),
            ("disposition", "candidate", "hostIDDigest"): (missing, self.other, self.candidate.upper(), 1),
            ("disposition", "candidate", "state"): (missing, 1, "removed"),
            ("disposition", "candidate", "extra"): (True,),
            ("disposition", "active"): (missing, None, []),
            ("disposition", "active", "hostIDDigest"): (missing, self.candidate, self.other, None, self.previous.upper(), 1),
            ("disposition", "active", "verifiedSession"): (missing, False, 1, "true", None),
            ("disposition", "active", "extra"): (True,),
        }
        for path, values in mutations.items():
            for value in values:
                with self.subTest(path=path, value=value):
                    changed = copy.deepcopy(good)
                    target = changed
                    for key in path[:-1]:
                        target = target[key]
                    if value is missing:
                        del target[path[-1]]
                    else:
                        target[path[-1]] = value
                    self.assertFalse(self.valid(changed))
        for reason in ("library-rejected", "storage", "busy"):
            self.assertTrue(self.valid(good | {"status": "rejected", "reason": reason, "hostIDDigest": self.candidate}))
        for reason in ("device-rejected-pairing", "device-mismatch", "invalid-record", "format", "expired", None, 1):
            self.assertFalse(self.valid(good | {"status": "rejected", "reason": reason}))
        self.assertTrue(self.valid(good | {"reason": None, "hostIDDigest": None}))

    def test_disposition_binding_and_freshness(self):
        ack = self.evidence()
        raw = self.encode(self.request)
        for overrides in ({"raw": b"not json"}, {"raw": b'{"status":"rejected",' + self.encode(ack)[1:]},
                          {"request_raw": raw + b" "}, {"request_raw": None}, {"delivered_digest": self.other},
                          {"delivered_digest": self.candidate.upper()}, {"expires": time.time() - 1},
                          {"deadline": time.monotonic() - 1}):
            with self.subTest(overrides=overrides):
                self.assertFalse(self.valid(ack, **overrides))
        self.request["expires"] = time.time() - 1
        self.assertFalse(self.valid(self.evidence()))
        self.request["expires"] = self.expires
        for accepts in (["lockdown-pair-record-v1"], ["pairing-disposition-v1", True], "pairing-disposition-v1"):
            self.request["accepts"] = accepts
            self.assertFalse(self.valid(self.evidence()))

    def test_previous_pairing_cases(self):
        self.request["current"]["verified"] = False
        ack = self.evidence()
        self.assertTrue(self.valid(ack))
        ack["disposition"]["active"]["verifiedSession"] = False
        self.assertTrue(self.valid(ack))
        del self.request["current"]
        ack = self.evidence()
        ack["disposition"]["active"] = {"hostIDDigest": None, "verifiedSession": False}
        self.assertTrue(self.valid(ack | {"status": "rejected", "reason": "storage"}))
        ack["disposition"]["active"]["verifiedSession"] = True
        self.assertFalse(self.valid(ack))
        for current in (None, {"hostIDDigest": self.previous, "verified": 0},
                        {"hostIDDigest": self.previous.upper(), "verified": False},
                        {"hostIDDigest": self.previous, "verified": False, "extra": True}):
            self.request["current"] = current
            self.assertFalse(self.valid(self.evidence()))


class MacTrustSettlementTests(unittest.TestCase):
    """Dedicated Zag Store pairing never starts while a Mac trust change is unresolved."""
    UDID = "00008030-001A2B3C4D5E6F70"

    def adapter(self):
        import zag_loader
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        helper = Path(directory.name) / "zag-usb"
        helper.write_bytes(b"offline mock")
        helper.chmod(0o700)
        return zag_loader, zag_loader.StandaloneUSB(Path(directory.name), helper, native_install_dev=True,
                                                    target_udid=self.UDID, target_transport="usb")

    @classmethod
    def completed(cls, status, returncode=0):
        return Mock(
            returncode=returncode,
            stdout=json.dumps({
                "status": status,
                "udid": cls.UDID
            }).encode()
        )

    def test_modern_creator_is_discovered_on_windows_and_posix(self):
        # Windows packages zag-modern-pairing-create.exe beside zag-usb.exe and
        # has no POSIX owner or mode bits. Without it, iOS 17.4+ devices were
        # never offered Loader-assisted pairing from Windows.
        loader, device = self.adapter()
        self.assertFalse(device.modern_pairing_available())
        if loader.sys.platform != "win32":
            # POSIX ownership and mode checks; Windows relies on the install ACL.
            posix = device.executable.with_name("zag-modern-pairing-create")
            posix.write_bytes(b"offline mock")
            posix.chmod(0o700)
            self.assertTrue(device.modern_pairing_available())
            posix.chmod(0o722)
            self.assertFalse(device.modern_pairing_available())
            posix.unlink()
        with patch.object(loader.sys, "platform", "win32"):
            self.assertEqual(device.modern_pairing_helper().name, "zag-modern-pairing-create.exe")
            self.assertFalse(device.modern_pairing_available())
            windows = device.executable.with_name("zag-modern-pairing-create.exe")
            windows.write_bytes(b"offline mock")
            windows.chmod(0o755)
            self.assertTrue(device.modern_pairing_available())
            windows.unlink()
            windows.mkdir()
            self.assertFalse(device.modern_pairing_available())

    def test_bootstrap_offers_modern_pairing_to_ipados_26_when_creator_is_packaged(self):
        # Windows enables the same gate by platform; the environment opt-in is equivalent here.
        import handoff
        device = Mock()
        device.device_info = {"ProductType": "iPad11,6", "ProductVersion": "26.7.3"}
        device.native_install_dev = True
        device.target_transport = "usb"
        device.modern_pairing_available = lambda: True
        captured = {}
        def copy_to(target, bundle, local, remote):
            if remote == handoff.BOOTSTRAP:
                captured.update(json.loads(local.read_bytes()))
                raise OSError("stop after bootstrap")
        device.copy_to_app.side_effect = copy_to
        device.usb_device.return_value = ("target", self.UDID)
        with tempfile.TemporaryDirectory() as folder, \
             patch.dict(handoff.os.environ, {"ZAG_PAIRING_HANDOFF_DEV": "1"}), \
             patch.object(handoff, "exact_destination", return_value=[{"bundleIdentifier": "app.zagstore.ios.ABCDE12345"}]):
            with self.assertRaises(OSError):
                handoff.automatic(Path("."), Mock(), Path(folder), device, "target", self.UDID, "ABCDE12345",
                                  "scope", b"leaf", b"key", "openssl",
                                  {"bundleIdentifier": "app.zagstore.ios.ABCDE12345"}, notify=Mock())
        self.assertEqual(captured.get("pairingTransfer"), 1)
        self.assertIn(handoff.MODERN_PAIRING_FORMAT, captured["pairingCapabilities"])
        self.assertIn(handoff.PAIRING_WITHOUT_IDENTITY, captured["pairingCapabilities"])
        # Without the creator, the device is honestly offered no assisted pairing.
        device.modern_pairing_available = lambda: False
        captured.clear()
        with tempfile.TemporaryDirectory() as folder, \
             patch.dict(handoff.os.environ, {"ZAG_PAIRING_HANDOFF_DEV": "1"}), \
             patch.object(handoff, "exact_destination", return_value=[{"bundleIdentifier": "app.zagstore.ios.ABCDE12345"}]):
            with self.assertRaises(OSError):
                handoff.automatic(Path("."), Mock(), Path(folder), device, "target", self.UDID, "ABCDE12345",
                                  "scope", b"leaf", b"key", "openssl",
                                  {"bundleIdentifier": "app.zagstore.ios.ABCDE12345"}, notify=Mock())
        self.assertNotIn("pairingTransfer", captured)

    def test_only_resolved_states_allow_dedicated_pairing(self):
        loader, device = self.adapter()

        for status in (
            "none", "committed",
            "rolled_back", "previous_untrusted", "not_paired",
            "not_confirmed", "externally_replaced",
            "recovered_incomplete"
        ):
            with self.subTest(status=status), patch.object(
                loader.subprocess, "run",
                side_effect=[
                    self.completed(status),
                    self.completed("already_trusted")
                ]
            ) as run:
                self.assertEqual(device.settle_mac_trust(), status)
                self.assertEqual(run.call_count, 2)

                calls = run.call_args_list

                self.assertEqual(
                    calls[0].args[0][-2:],
                    ["recover-pairing", "RECOVER-PAIRING"]
                )

                self.assertEqual(
                    calls[1].args[0][-2:],
                    ["pairing-check", "CHECK-PAIRING"]
                )

                for call in calls:
                    self.assertEqual(
                        call.args[0][1:4],
                        ["--target", self.UDID, "usb"]
                    )

        for reply in (
            self.completed("completed"),
            self.completed("kept_working"),
            self.completed("recovery_pending"),
            self.completed("busy"),
            self.completed("none", 1),
            Mock(returncode=0, stdout=b""),
            Mock(returncode=0, stdout=b"not json"),
            Mock(returncode=0, stdout=b"[]")
        ):
            with self.subTest(reply=reply.stdout), patch.object(
                loader.subprocess, "run", return_value=reply
            ):
                with self.assertRaisesRegex(
                    ValueError,
                    "interrupted Mac trust change is unresolved"
                ):
                    device.settle_mac_trust()

        with patch.object(
            loader.subprocess, "run",
            side_effect=loader.subprocess.TimeoutExpired(
                "zag-usb", 70
            )
        ):
            with self.assertRaisesRegex(ValueError, "unresolved"):
                device.settle_mac_trust()

    def test_settled_journal_does_not_bypass_live_trust(self):
        loader, device = self.adapter()

        for recovery in (
            "none", "externally_replaced", "recovered_incomplete"
        ):
            for live in (
                "incomplete", "replacement_required",
                "unavailable", "recovery_pending", "busy"
            ):
                with self.subTest(recovery=recovery, live=live):
                    with patch.object(
                        loader.subprocess, "run",
                        side_effect=[
                            self.completed(recovery),
                            self.completed(live)
                        ]
                    ):
                        with self.assertRaisesRegex(
                            ValueError, "Mac trust requires verification"
                        ):
                            device.settle_mac_trust()

    def test_wrong_device_cannot_authorize_handoff(self):
        loader, device = self.adapter()

        wrong = Mock(
            returncode=0,
            stdout=json.dumps({
                "status": "already_trusted",
                "udid": "wrong-device"
            }).encode()
        )

        with patch.object(
            loader.subprocess, "run",
            side_effect=[self.completed("none"), wrong]
        ):
            with self.assertRaisesRegex(
                ValueError, "Mac trust requires verification"
            ):
                device.settle_mac_trust()

    def test_unresolved_change_stops_modern_and_legacy_preparation_before_any_device_write(self):
        loader, device = self.adapter()
        device.modern_pairing_available = lambda: True
        for prepare in (device.prepare_modern_zag_pairing, device.prepare_zag_pairing):
            with self.subTest(prepare=prepare.__name__), \
                    patch.object(loader.subprocess, "run", return_value=self.completed("recovery_pending")) as run, \
                    patch.object(device, "_run") as status:
                with self.assertRaisesRegex(ValueError, "unresolved"):
                    prepare(self.UDID, device.scratch / "record.plist")
                run.assert_called_once()
                status.assert_not_called()
