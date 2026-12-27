import contextlib
import base64
import io
import json
import os
import datetime as dt
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile
import unittest
from unittest.mock import Mock, patch
import zipfile

import desktop
from test_zag_loader import RELEASE
import zag_loader as installer

TEAM = "FTB8PRW638"


def product_openssl():
    """The OpenSSL the installer itself accepts: ZAG_OPENSSL_PREFIX or OpenSSL 3
    (never LibreSSL, whose `req` rejects the explicit `-config /dev/null`)."""
    configured = os.environ.get("ZAG_OPENSSL_PREFIX")
    if configured:
        candidates = [Path(configured) / "bin/openssl"]
    else:
        candidates = [shutil.which("openssl")] + [Path(p) / "bin/openssl" for p in (
            "/opt/homebrew/opt/openssl@3", "/usr/local/opt/openssl@3")]
    for candidate in filter(None, candidates):
        try:
            version = subprocess.run([str(candidate), "version"], capture_output=True, timeout=10).stdout
        except OSError:
            continue
        if version.startswith(b"OpenSSL 3"):
            return str(candidate)
    return None


OPENSSL = product_openssl()
BUNDLE = installer.artifact.mapped_bundle(TEAM)


class CertificateInventoryTests(unittest.TestCase):
    def test_display_metadata_and_matching_key_only(self):
        store = Mock()
        store.read.side_effect = lambda item: b"private-key" if item == desktop.scope("signing-key", "123", TEAM) else None
        row = {"serial": "00AB", "name": "Test Mac", "der": base64.b64encode(b"test-leaf").decode()}
        with patch.object(desktop, "command", side_effect=[
            b"public-key", b"serial=AB\nnotAfter=Dec  1 12:00:00 2027 GMT\n", b"public-key"
        ]):
            result = desktop.read_only_certificate_rows(store, "openssl", "123", TEAM, [row])
        self.assertEqual(set(result[0]), {"fingerprint", "serial", "name", "expires", "key_available"})
        self.assertTrue(result[0]["key_available"])
        self.assertNotIn("private-key", json.dumps(result))
        store.write.assert_not_called()

    def test_rejects_serial_mismatch_and_unexpected_fields(self):
        store = Mock()
        store.read.return_value = None
        row = {"serial": "AB", "name": "Test Mac", "der": base64.b64encode(b"test-leaf").decode()}
        with patch.object(desktop, "command", return_value=b"serial=CD\nnotAfter=Dec  1 12:00:00 2027 GMT\n"):
            with self.assertRaisesRegex(ValueError, "serial mismatch"):
                desktop.read_only_certificate_rows(store, "openssl", "123", TEAM, [row])
        with self.assertRaises(ValueError):
            desktop.read_only_certificate_rows(store, "openssl", "123", TEAM, [dict(row, key="unexpected")])
        store.write.assert_not_called()

    def test_revocation_requires_explicit_matching_scope_and_confirmation(self):
        store = Mock()
        portal = desktop.AppIDInventory(store, "openssl", lambda _: TEAM, lambda _: "",
            "native", certificates_only=True, certificate_import_scope=("test@example.com", TEAM),
            certificate_revoke="a" * 64)
        portal.team = TEAM
        portal.account_id = "123"
        portal.email = "other@example.com"
        rows = [{"fingerprint": "a" * 64, "serial": "AB"}]
        with patch.object(desktop, "read_only_certificate_rows", return_value=rows):
            with self.assertRaisesRegex(ValueError, "account or team"):
                portal.handle({"event": "read_only_certificates", "rows": [{}]})
        portal.inventory = None
        portal.email = "test@example.com"
        with patch.object(desktop, "read_only_certificate_rows", return_value=rows), \
                patch.object(desktop, "confirm_action", return_value="cancel"):
            with self.assertRaisesRegex(ValueError, "cancelled"):
                portal.handle({"event": "read_only_certificates", "rows": [{}]})
        self.assertFalse(portal.revocation_requested)
        portal.inventory = None
        with patch.object(desktop, "read_only_certificate_rows", return_value=rows), \
                patch.object(desktop, "confirm_action", return_value="REVOKE-CERTIFICATE"):
            self.assertEqual(portal.handle({"event": "read_only_certificates", "rows": [{}]}), {"revoke": 0})
            with self.assertRaisesRegex(ValueError, "not been confirmed"):
                portal.handle({"event": "certificate_revocation_result", "rows": [{}]})
        with patch.object(desktop, "read_only_certificate_rows", return_value=[]):
            self.assertTrue(portal.handle({"event": "certificate_revocation_result", "rows": []}))
        store.write.assert_not_called()

    def test_certificate_mode_rejects_other_inventory_and_provisioning_events(self):
        store = Mock()
        portal = desktop.AppIDInventory(store, "openssl", lambda _: TEAM, lambda _: "", "native", certificates_only=True)
        portal.team = TEAM
        portal.account_id = "123"
        for event in ("read_only_app_ids", "certificate", "certificate_replacement", "profile"):
            with self.assertRaises(ValueError):
                portal.handle({"event": event})
        store.write.assert_not_called()


class PersistentSessionTests(unittest.TestCase):
    # The engine's own (isideload) sign-in relay, now behind APPLE_AUTH_SIGN_IN;
    # the apple-auth path is covered by test_apple_auth_sign_in.py.
    def setUp(self):
        self._apple_auth = desktop.APPLE_AUTH_SIGN_IN
        desktop.APPLE_AUTH_SIGN_IN = False

    def tearDown(self):
        desktop.APPLE_AUTH_SIGN_IN = self._apple_auth

    def portal(self, keep=True, saved=None, email="test@example.com"):
        from ui_protocol import Channel
        wire = (json.dumps({"value": json.dumps({"email": email, "password": "", "keep": keep})}) + "\n").encode()
        channel = Channel(input_stream=io.BytesIO(wire), event_stream=io.BytesIO(), isolate_output=False)
        channel.persistent_sessions = True
        store = Mock()
        store.read_session.return_value = None if saved is None else json.dumps(saved).encode()
        def persist(item, value):
            store.read_session.return_value = value
        store.write_session.side_effect = persist
        portal = desktop.AppIDInventory(store, "openssl", lambda _: TEAM, channel.ask, "native")
        config = portal.handle({"event": "configuration"})
        self.assertTrue(config["persistent_session"])
        return portal, store

    def session(self, **changes):
        return dict({"account": "test@example.com", "accountID": "123456", "token": "test-token",
                     "expires": int(dt.datetime.now(dt.timezone.utc).timestamp()) + 3600}, **changes)

    def test_restore_and_save_only_under_exact_account(self):
        session = self.session()
        portal, store = self.portal(saved=session)
        self.assertEqual(portal.handle({"event": "saved_session"}), session)
        portal.handle({"event": "team", "account": "123456", "teams": []})
        self.assertTrue(portal.handle({"event": "session_validated", "session": session}))
        # An identical, Apple-validated session is read back under its exact
        # account scope and deliberately not rewritten (persist_validated_session).
        store.write_session.assert_not_called()
        scopes = {call.args[0] for call in store.read_session.call_args_list}
        self.assertEqual(scopes, {desktop.session_scope("TEST@example.com")})
        self.assertNotIn(desktop.session_scope("other@example.com"), scopes)
        store.write.assert_not_called()
        store.delete_session.assert_not_called()

    def test_opaque_developer_session_is_saved_restored_and_displayed(self):
        # The portable credential path already supports spaces and Unicode
        # in opaque Apple tokens; persistence must support the same format.
        session = self.session(accountID="opaque-account-123", token="test token · é")
        portal, store = self.portal()
        self.assertIsNone(portal.handle({"event": "saved_session"}))
        portal.handle({"event": "team", "account": session["accountID"],
                       "teams": [{"id": TEAM, "name": "Example Person"}]})
        self.assertTrue(portal.handle({"event": "session_validated", "session": session}))
        persisted = json.loads(store.write_session.call_args.args[1])
        self.assertEqual(persisted, dict(session, teamName="Example Person"))
        self.assertEqual(desktop.local_session_status(store, "TEST@example.com"),
                         {"account": "TEST@example.com", "expires": session["expires"], "name": "Example Person"})
        restored_portal, _ = self.portal(saved=persisted)
        self.assertEqual(restored_portal.handle({"event": "saved_session"}), session)
        restored_portal.handle({"event": "team", "account": session["accountID"],
                                "teams": [{"id": TEAM, "name": "Example Person"}]})
        self.assertTrue(restored_portal.handle({"event": "session_validated", "session": session}))

    def test_paid_team_only_account_is_explained_and_free_path_unchanged(self):
        # 1.2.3 signs with free Personal Teams only. The engine flags an Apple ID whose
        # only active team is a paid Program team; nothing is chosen or provisioned.
        portal, store = self.portal()
        portal.handle({"event": "saved_session"})
        with self.assertRaises(ValueError) as raised:
            portal.handle({"event": "team", "account": "123456", "paid_only": True, "teams": []})
        self.assertEqual(str(raised.exception), desktop.PAID_TEAM_ONLY)
        self.assertIsNone(portal.team)
        store.write_session.assert_not_called()
        # Free Personal Teams (and older engines without the flag) behave as before.
        for message in ({"event": "team", "account": "123456", "teams": [{"id": TEAM, "name": "Example Person"}]},
                        {"event": "team", "account": "123456", "paid_only": False, "teams": []},
                        {"event": "team", "account": "123456", "paid_only": True,
                         "teams": [{"id": TEAM, "name": "Example Person"}]}):
            with self.subTest(message=message):
                fresh, _ = self.portal()
                fresh.handle({"event": "saved_session"})
                self.assertEqual(fresh.handle(message), TEAM)

    def test_session_validation_keeps_identity_and_header_safety(self):
        for changes, reason in (
            ({"account": "other@example.com"}, "account mismatch"),
            ({"accountID": "bad\nheader"}, "identifier"),
            ({"token": "bad\r\nheader"}, "token format"),
            ({"token": "bad\x7fheader"}, "token format"),
            ({"token": "x" * 3501}, "token format"),
            ({"expires": 1}, "lifetime"),
        ):
            with self.subTest(reason=reason):
                with self.assertRaisesRegex(ValueError, reason):
                    desktop.validate_saved_session(self.session(**changes), "test@example.com")
        portal, store = self.portal()
        portal.handle({"event": "saved_session"})
        portal.handle({"event": "team", "account": "123456", "teams": []})
        with self.assertRaisesRegex(ValueError, "does not match authenticated account"):
            portal.handle({"event": "session_validated", "session": self.session(accountID="other-account")})
        store.write_session.assert_not_called()

    def test_session_display_metadata_is_local_and_never_exports_token(self):
        session = self.session(teamName="Example Person")
        portal, store = self.portal(saved=session)
        restored = portal.handle({"event": "saved_session"})
        self.assertNotIn("teamName", restored)
        portal.handle({"event": "team", "account": "123456",
                       "teams": [{"id": TEAM, "name": "Updated Person"}]})
        self.assertTrue(portal.handle({"event": "session_validated", "session": restored}))
        stored = json.loads(store.write_session.call_args.args[1])
        self.assertEqual(stored["teamName"], "Updated Person")
        events = [json.loads(line) for line in portal.approve.__self__.events.getvalue().splitlines()]
        saved = [event for event in events if event["type"] == "session_saved"]
        self.assertEqual(saved, [{"type": "session_saved", "session": {
            "account": "test@example.com", "expires": stored["expires"], "name": "Updated Person"
        }}])
        store.read_session.return_value = json.dumps(stored).encode()
        status = desktop.local_session_status(store, "TEST@example.com")
        self.assertEqual(status, {"account": "TEST@example.com",
                                  "expires": stored["expires"], "name": "Updated Person"})
        self.assertNotIn("token", status)
        self.assertNotIn("accountID", status)
        self.assertIsNone(desktop.local_session_status(store, "other@example.com")["expires"])
        store.read_session.return_value = json.dumps(dict(stored, expires=1)).encode()
        self.assertIsNone(desktop.local_session_status(store, "test@example.com")["expires"])
        store.delete_session.assert_not_called()

    def test_combined_password_is_used_once_and_not_saved(self):
        from ui_protocol import Channel
        wire = (json.dumps({"value": json.dumps({"email": "test@example.com", "password": "private-password", "keep": True})}) + "\n").encode()
        channel = Channel(input_stream=io.BytesIO(wire), event_stream=io.BytesIO(), isolate_output=False)
        channel.persistent_sessions = True
        portal = desktop.AppIDInventory(Mock(), "openssl", lambda _: TEAM, channel.ask, "native",
                                        authentication_only=True)
        portal.store.read_session.return_value = None
        config = portal.handle({"event": "configuration"})
        self.assertTrue(config["authentication_only"])
        self.assertTrue(config["persistent_session"])
        self.assertEqual(portal.handle({"event": "password"}), "private-password")
        self.assertIsNone(portal._pending_password)
        self.assertNotIn(b"private-password", channel.events.getvalue())
        with self.assertRaisesRegex(ValueError, "Unexpected App ID inventory"):
            portal.handle({"event": "read_only_app_ids", "inventory": {}})

    def test_session_saved_event_requires_successful_keychain_readback(self):
        portal, store = self.portal()
        store.write_session.side_effect = None
        self.assertIsNone(portal.handle({"event": "saved_session"}))
        portal.handle({"event": "team", "account": "123456", "teams": []})
        with self.assertRaisesRegex(ValueError, "could not be read back"):
            portal.handle({"event": "session_validated", "session": self.session()})
        events = [json.loads(line) for line in portal.approve.__self__.events.getvalue().splitlines()]
        self.assertFalse(any(event["type"] == "session_saved" for event in events))

    def test_expired_or_wrong_account_session_is_removed(self):
        for saved in (self.session(expires=1), self.session(account="other@example.com"),
                      self.session(token="bad\nheader")):
            with self.subTest(saved=saved["account"]):
                portal, store = self.portal(saved=saved)
                self.assertIsNone(portal.handle({"event": "saved_session"}))
                store.delete_session.assert_called_once_with(desktop.session_scope("test@example.com"))
                store.write_session.assert_not_called()

    def test_rejected_session_cannot_be_reused_and_opt_out_never_saves(self):
        portal, store = self.portal(saved=self.session())
        portal.handle({"event": "saved_session"})
        portal.handle({"event": "session_rejected"})
        store.delete_session.assert_called_once_with(desktop.session_scope("test@example.com"))
        with self.assertRaises(ValueError):
            portal.handle({"event": "saved_session"})
        portal, store = self.portal(keep=False, saved=self.session())
        self.assertIsNone(portal.handle({"event": "saved_session"}))
        portal.handle({"event": "team", "account": "123456", "teams": []})
        portal.handle({"event": "session_validated", "session": self.session()})
        store.write_session.assert_not_called()
        store.read_session.assert_not_called()
        store.delete_session.assert_called_once()

class ImportedAppIDLabelTests(unittest.TestCase):
    def test_readable_label_does_not_change_namespace(self):
        portal = desktop.Provisioning(None, "udid", Mock(), "openssl", Mock(),
                                      Mock(return_value="test@example.com"), native_helper="native",
                                      imported_bundle="com.magicv.AirBrush", imported_name="AirBrush ✨")
        config = portal.handle({"event": "configuration"})
        self.assertEqual(config["imported_name"], "AirBrush")
        import ipa_preview
        self.assertEqual(config["imported_prefix"] + "." + TEAM,
                         ipa_preview.mapped_import_bundle("com.magicv.AirBrush", TEAM))

class SignInTraceTests(unittest.TestCase):
    def make_portal(self):
        return desktop.Provisioning(None, "udid", Mock(), "openssl", Mock(),
                                    Mock(return_value="test@example.com"), native_helper="native")

    def test_failure_carries_sanitized_trace_and_retry_after(self):
        from ui_protocol import AppleFailure
        trace = "lookup 200 (text/x-xml-plist) > srp-complete 503 (text/html, retry-after 60, 190 B, http/1.1, 55 ms)"
        with contextlib.redirect_stderr(io.StringIO()) as err, self.assertRaises(AppleFailure) as raised:
            self.make_portal().handle({"event": "failure", "stage": "Apple sign-in or verification", "code": None,
                                       "network_hint": None, "trace": trace, "retry_after": "60"})
        self.assertEqual((raised.exception.trace, raised.exception.retry_after), (trace, "60"))
        self.assertIn("Apple sign-in failed. requests: lookup 200", err.getvalue())

    def test_success_trace_is_logged_and_unsafe_trace_refused(self):
        portal = self.make_portal()
        with contextlib.redirect_stderr(io.StringIO()) as err:
            self.assertTrue(portal.handle({"event": "sign_in_trace", "trace": "lookup 200 (text/x-xml-plist, http/1.1, 9 ms)"}))
        self.assertIn("Apple sign-in succeeded. requests: lookup 200", err.getvalue())
        with self.assertRaises(ValueError):
            portal.handle({"event": "sign_in_trace", "trace": "token=\"secret\""})

class ReadOnlyAppIDInventoryTests(unittest.TestCase):
    def make_portal(self):
        store = Mock()
        portal = desktop.AppIDInventory(store, "openssl", lambda _: TEAM,
                                        Mock(return_value="test@example.com"), "native")
        config = portal.handle({"event": "configuration"})
        self.assertTrue(config["inventory_only"])
        self.assertFalse(config["allow_certificate_replacement"])
        self.assertNotIn("account_bootstrap", config)
        portal.handle({"event": "team", "account": "test-account", "teams": []})
        self.assertIsNone(portal.identity)
        store.read.assert_not_called()
        store.write.assert_not_called()
        return portal

    def test_only_read_only_display_fields_are_accepted(self):
        portal = self.make_portal()
        row = {"identifier": "app.example.Share", "name": "Share", "expires": 1796000000}
        self.assertTrue(portal.handle({"event": "read_only_app_ids", "inventory": {
            "maximum": 10, "available": 0, "rows": [row]}}))
        self.assertEqual(portal.inventory, {"maximum": 10, "available": 0, "rows": [row]})
        with self.assertRaises(ValueError):
            portal.handle({"event": "read_only_app_ids", "inventory": portal.inventory})

    def test_mutation_events_are_rejected_before_signing_identity_access(self):
        portal = self.make_portal()
        for event in ("certificate", "certificate_selected", "certificate_reconcile",
                      "certificate_replacement", "profile", "account_bootstrap", "app_id_inventory"):
            with self.subTest(event=event), self.assertRaisesRegex(ValueError, "refused a provisioning event"):
                portal.handle({"event": event})
        portal.store.read.assert_not_called()
        portal.store.write.assert_not_called()

    def test_invalid_rows_and_unknown_quota(self):
        portal = self.make_portal()
        row = {"identifier": "com.example.app", "name": "Example", "expires": None}
        for rows in ([row, row], [dict(row, expires=True)], [dict(row, token="secret")]):
            with self.subTest(rows=rows), self.assertRaises(ValueError):
                portal.handle({"event": "read_only_app_ids", "inventory": {
                    "maximum": 10, "available": 1, "rows": rows}})
        self.assertTrue(portal.handle({"event": "read_only_app_ids", "inventory": {
            "maximum": 10, "available": -1, "rows": [row]}}))
        self.assertIsNone(portal.inventory["available"])
        self.assertIsNone(portal.inventory["rows"][0]["expires"])


class IdentityTests(unittest.TestCase):
    @unittest.skipUnless(OPENSSL, "OpenSSL 3 is required (set ZAG_OPENSSL_PREFIX)")
    def test_csr_without_installed_openssl_configuration(self):
        values = {}
        store = Mock()
        store.read.side_effect = values.get
        store.write.side_effect = values.__setitem__
        with tempfile.TemporaryDirectory() as directory:
            missing = str(Path(directory) / "missing-openssl.cnf")
            with patch.dict("os.environ", {"OPENSSL_CONF": missing}):
                identity = desktop.Identity(store, "test-account", TEAM, OPENSSL,
                                            Mock(return_value="CREATE"))
                request = identity.select([])
                subprocess.run([OPENSSL, "req", "-config", "/dev/null", "-verify", "-noout"],
                               input=request["csr"].encode("ascii"), capture_output=True, check=True)
        self.assertEqual(store.read(identity.pending_item), b"pending")

    @unittest.skipUnless(OPENSSL, "OpenSSL 3 is required (set ZAG_OPENSSL_PREFIX)")
    def test_only_matching_inventory_resolves_an_uncertain_request(self):
        def der(key):
            # macOS OpenSSL 3 cannot reliably reopen /dev/stdin while loading
            # an RSA private key. A private, owner-only fixture also works with
            # the system OpenSSL and does not depend on a shell pipe.
            with tempfile.NamedTemporaryFile(mode="wb", prefix="zag-test-rsa-", suffix=".pem") as key_file:
                key_file.write(key)
                key_file.flush()
                return subprocess.check_output(
                    [OPENSSL, "req", "-config", "/dev/null", "-new", "-x509", "-key", key_file.name,
                     "-subj", "/CN=Test", "-days", "1", "-outform", "DER"],
                    stderr=subprocess.DEVNULL)

        values = {}
        store = Mock()
        store.read.side_effect = values.get
        store.write.side_effect = values.__setitem__
        approve = Mock(return_value="CREATE")
        identity = desktop.Identity(store, "authenticated-account", TEAM, OPENSSL, approve)
        request = identity.select([])
        self.assertIn("BEGIN CERTIFICATE REQUEST", request["csr"])
        self.assertEqual(store.read(identity.pending_item), b"pending")
        other_key = subprocess.check_output(
            [OPENSSL, "genpkey", "-algorithm", "RSA", "-pkeyopt", "rsa_keygen_bits:2048"],
            stderr=subprocess.DEVNULL)
        other = base64.b64encode(der(other_key))
        own = base64.b64encode(der(identity.key))
        stop = Mock(return_value="stop")
        restarted = desktop.Identity(store, "authenticated-account", TEAM, OPENSSL, stop)
        self.assertIsNone(restarted.reconcile_issued([other]))
        self.assertEqual(restarted.reconcile_issued([other, own]), {"index": 1})
        self.assertEqual(restarted.reconcile_issued([own, own]), {"index": 1})
        self.assertEqual(store.read(identity.pending_item), b"pending")
        stop.assert_not_called()
        with self.assertRaisesRegex(ValueError, "unresolved"):
            restarted.select([other])
        with self.assertRaisesRegex(ValueError, "does not match"):
            restarted.bind(other)
        self.assertEqual(restarted.select([other, own]), {"index": 1})
        self.assertTrue(restarted.bind(own))
        self.assertEqual(store.read(identity.pending_item), b"")
        other_account = desktop.Identity(store, "different-account", TEAM, OPENSSL, approve)
        self.assertIsNone(other_account.key)
        approve.assert_called_once()
        stop.assert_called_once()


    @unittest.skipUnless(OPENSSL, "OpenSSL 3 is required (set ZAG_OPENSSL_PREFIX)")
    def test_recovery_imports_only_exact_inventory_leaf_and_preserves_primary_key(self):
        values = {}
        store = Mock()
        store.read.side_effect = values.get
        store.write.side_effect = values.__setitem__
        account = "authenticated-account"
        identity = desktop.Identity(store, account, TEAM, OPENSSL, Mock(return_value="CREATE"))
        identity.select([])
        primary = identity.key
        self.assertEqual(values[identity.pending_item], b"pending")
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory)
            key = path / "key.pem"
            cert = path / "cert.pem"
            p12 = path / "identity.p12"
            subprocess.run([OPENSSL, "req", "-config", "/dev/null", "-new", "-x509", "-newkey", "rsa:2048", "-nodes",
                            "-keyout", str(key), "-out", str(cert), "-subj", "/CN=Recovery",
                            "-days", "1"], check=True, capture_output=True)
            subprocess.run([OPENSSL, "pkcs12", "-export", "-inkey", str(key), "-in", str(cert),
                            "-out", str(p12), "-passout", "stdin"], input=b"test-export-password\n",
                           check=True, capture_output=True)
            leaf = subprocess.check_output([OPENSSL, "x509", "-in", str(cert), "-outform", "DER"])
            encoded = base64.b64encode(leaf)
            fresh = desktop.Identity(store, account, TEAM, OPENSSL,
                                     Mock(side_effect=["import", str(p12)]))
            with patch.object(desktop, "secret", return_value="test-export-password"):
                self.assertEqual(fresh.select([encoded]), {"index": 0})
            self.assertTrue(fresh.bind(encoded))
            self.assertEqual(values[identity.pending_item], b"pending")
            self.assertEqual(values[identity.key_item], primary)
            self.assertNotEqual(fresh.key_item, identity.key_item)
            self.assertEqual(values[fresh.key_item], fresh.key)
            again = desktop.Identity(store, account, TEAM, OPENSSL, Mock())
            self.assertEqual(again.select([encoded]), {"index": 0})
            self.assertEqual(again.key_item, fresh.key_item)
            upgrade = desktop.Identity(store, account, TEAM, OPENSSL, Mock(), upgrade=True,
                                       expected_leaf=__import__("hashlib").sha256(leaf).hexdigest())
            self.assertEqual(upgrade.select([encoded]), {"index": 0})
            other = desktop.Identity(store, "other-account", TEAM, OPENSSL, Mock())
            self.assertIsNone(other.existing([encoded]))
            self.assertIsNone(other.key)
            wrong_team = desktop.Identity(store, account, "OTHERTEAM1", OPENSSL, Mock())
            self.assertIsNone(wrong_team.existing([encoded]))
            rejected = desktop.Identity(store, account, TEAM, OPENSSL, Mock(return_value=str(p12)))
            writes = store.write.call_count
            with patch.object(desktop, "secret", return_value="wrong-password"):
                with self.assertRaisesRegex(ValueError, "Could not unlock"):
                    rejected.import_existing([encoded])
            self.assertEqual(store.write.call_count, writes)
            with patch.object(desktop, "secret", return_value="test-export-password"):
                with self.assertRaisesRegex(ValueError, "does not match"):
                    rejected.import_existing([])
            self.assertEqual(store.write.call_count, writes)

    @unittest.skipUnless(OPENSSL, "OpenSSL 3 is required (set ZAG_OPENSSL_PREFIX)")
    def test_pending_retry_requires_confirmation_and_reuses_original_key_and_machine(self):
        values = {}
        store = Mock()
        store.read.side_effect = values.get
        store.write.side_effect = values.__setitem__
        identity = desktop.Identity(store, "account", TEAM, OPENSSL, Mock(return_value="CREATE"))
        original = identity.select([])
        key = identity.key
        denied = desktop.Identity(store, "account", TEAM, OPENSSL, Mock(side_effect=["retry", "stop"]))
        with self.assertRaisesRegex(ValueError, "cancelled"):
            denied.select([])
        self.assertFalse(denied.retrying_pending)
        self.assertEqual(values[identity.pending_item], b"pending")
        self.assertIsNone(denied.select([], recovery=True))
        retry = desktop.Identity(store, "account", TEAM, OPENSSL, Mock(side_effect=["retry", "RETRY-CERTIFICATE"]))
        repeated = retry.select([])
        self.assertTrue(retry.retrying_pending)
        self.assertEqual(repeated["machine_id"], original["machine_id"])
        self.assertEqual(retry.key, key)
        self.assertEqual(values[identity.pending_item], b"pending")

    @unittest.skipUnless(OPENSSL, "OpenSSL 3 is required (set ZAG_OPENSSL_PREFIX)")
    def test_local_keychain_recovery_matches_exact_leaf_without_replacing_primary(self):
        values = {}
        store = Mock()
        store.read.side_effect = values.get
        store.write.side_effect = values.__setitem__
        identity = desktop.Identity(store, "account", TEAM, OPENSSL, Mock(return_value="CREATE"))
        identity.select([])
        primary = identity.key
        with tempfile.TemporaryDirectory() as directory:
            key = Path(directory) / "key.pem"
            cert = Path(directory) / "cert.der"
            subprocess.run([OPENSSL, "req", "-config", "/dev/null", "-new", "-x509", "-newkey", "rsa:2048",
                            "-nodes", "-keyout", str(key), "-subj", "/CN=Local Recovery",
                            "-days", "1", "-outform", "DER", "-out", str(cert)],
                           check=True, capture_output=True)
            leaf = cert.read_bytes()
            encoded = base64.b64encode(leaf)
            raw = subprocess.check_output([OPENSSL, "rsa", "-in", str(key), "-outform", "DER"])
            store.recover_key.return_value = raw
            recovered = desktop.Identity(store, "account", TEAM, OPENSSL, Mock())
            self.assertEqual(recovered.recover_local([encoded]), {"index": 0})
            store.recover_key.assert_called_once_with(leaf)
            self.assertTrue(recovered.bind(encoded))
            self.assertEqual(values[identity.key_item], primary)
            self.assertEqual(values[identity.pending_item], b"pending")
            self.assertNotEqual(recovered.key_item, identity.key_item)
            wrong = desktop.Identity(store, "account", TEAM, OPENSSL, Mock(), upgrade=True,
                                     expected_leaf="0" * 64)
            writes = store.write.call_count
            self.assertIsNone(wrong.recover_local([encoded]))
            store.recover_key.assert_called_once_with(leaf)
            self.assertEqual(store.write.call_count, writes)

    def test_local_recovery_not_found_reoffers_only_allowed_choices(self):
        from ui_protocol import Channel
        store = Mock()
        store.read.return_value = None
        store.recover_key.return_value = None
        output = io.BytesIO()
        channel = Channel(input_stream=io.BytesIO(b'{"value":"mac"}\n{"value":"stop"}\n'),
                          event_stream=output, isolate_output=False)
        identity = desktop.Identity(store, "account", TEAM, OPENSSL, channel.ask)
        message = "Apple development certificate recovery: "
        self.assertEqual(identity.certificate_choice(message, [base64.b64encode(b"leaf")]), (None, "stop"))
        events = [json.loads(line) for line in output.getvalue().splitlines()]
        self.assertEqual([event["message"] for event in events],
                         [message, message + "No matching exportable key on this Mac."])
        store.write.assert_not_called()

    @unittest.skipUnless(OPENSSL, "OpenSSL 3 is required (set ZAG_OPENSSL_PREFIX)")
    def test_replacement_requires_exact_choice_and_preserves_primary_key(self):
        values = {}
        store = Mock()
        store.read.side_effect = values.get
        store.write.side_effect = values.__setitem__
        identity = desktop.Identity(store, "account", TEAM, OPENSSL, Mock(return_value="CREATE"))
        original = identity.select([])
        primary = identity.key
        with tempfile.TemporaryDirectory() as directory:
            cert = Path(directory) / "cert.der"
            key = Path(directory) / "key.pem"
            subprocess.run([OPENSSL, "req", "-config", "/dev/null", "-new", "-x509", "-newkey", "rsa:2048", "-nodes",
                            "-keyout", str(key), "-subj", "/CN=Other Signing Identity",
                            "-set_serial", "0xA123", "-days", "1", "-outform", "DER",
                            "-out", str(cert)], check=True, capture_output=True)
            row = {"serial": "00a123", "der": base64.b64encode(cert.read_bytes()).decode(),
                   "name": "Other signer\nnot a second option"}
            cancelled = desktop.Identity(store, "account", TEAM, OPENSSL, Mock(return_value="stop"))
            writes = store.write.call_count
            self.assertEqual(cancelled.select([row["der"]], allow_replacement=True), {"replacement": True})
            cancelled.approve.assert_not_called()
            self.assertIsNone(cancelled.authorize_replacement([row]))
            self.assertFalse(cancelled.replacement_authorized)
            self.assertEqual(store.write.call_count, writes)
            invalid = desktop.Identity(store, "account", TEAM, OPENSSL, Mock(return_value="revoke:1"))
            with self.assertRaisesRegex(ValueError, "Invalid certificate replacement choice"):
                invalid.authorize_replacement([row])
            self.assertEqual(store.write.call_count, writes)
            with self.assertRaisesRegex(ValueError, "serial does not match"):
                invalid.authorize_replacement([{**row, "serial": "A124"}])
            self.assertEqual(store.write.call_count, writes)
            upgrade = desktop.Identity(store, "account", TEAM, OPENSSL, Mock(), upgrade=True)
            with self.assertRaisesRegex(ValueError, "unavailable"):
                upgrade.authorize_replacement([row])
            upgrade.approve.assert_not_called()
            approved = desktop.Identity(store, "account", TEAM, OPENSSL, Mock(return_value="revoke:0"))
            reply = approved.authorize_replacement([row])
            self.assertEqual(reply["revoke"], 0)
            self.assertEqual(reply["machine_id"], original["machine_id"])
            self.assertIn("BEGIN CERTIFICATE REQUEST", reply["csr"])
            self.assertTrue(approved.replacement_authorized)
            self.assertEqual(values[identity.key_item], primary)
            self.assertEqual(values[identity.pending_item], b"pending")
            with self.assertRaisesRegex(ValueError, "unavailable"):
                approved.authorize_replacement([row])

    def test_recovery_never_submits_another_csr(self):
        store = Mock()
        store.read.return_value = None
        approve = Mock()
        identity = desktop.Identity(store, "account", TEAM, OPENSSL, approve)
        self.assertIsNone(identity.select([], recovery=True))
        approve.assert_not_called()
        store.write.assert_not_called()


class CredentialLifecycleTests(unittest.TestCase):
    # The engine's own (isideload) sign-in relay, now behind APPLE_AUTH_SIGN_IN;
    # the apple-auth path is covered by test_apple_auth_sign_in.py.
    def setUp(self):
        self._apple_auth = desktop.APPLE_AUTH_SIGN_IN
        desktop.APPLE_AUTH_SIGN_IN = False

    def tearDown(self):
        desktop.APPLE_AUTH_SIGN_IN = self._apple_auth

    def portal(self, replies):
        from ui_protocol import Channel
        wire = b"".join((json.dumps({"value": value}) + "\n").encode()
                        for value in replies)
        output = io.BytesIO()
        channel = Channel(input_stream=io.BytesIO(wire), event_stream=output,
                          isolate_output=False)
        portal = desktop.Provisioning(None, "test-device", Mock(), "openssl",
                                      Mock(), channel.ask, native_helper="helper")
        return portal, output

    def test_combined_password_consumed_once_then_secure_retry(self):
        portal, output = self.portal([
            json.dumps({"email": "test@example.com", "password": "first-secret"}),
            "retry-secret",
        ])
        self.assertEqual(portal.handle({"event": "configuration"})["email"],
                         "test@example.com")
        self.assertEqual(portal.handle({"event": "password"}), "first-secret")
        self.assertIsNone(portal._pending_password)
        self.assertEqual(portal.handle({"event": "password"}), "retry-secret")
        rows = [json.loads(line) for line in output.getvalue().splitlines()]
        # Timeline events (no secrets, checked below) accompany the prompts.
        self.assertTrue(all(e["type"] in ("prompt", "auth_timeline") for e in rows))
        events = [e for e in rows if e["type"] == "prompt"]
        self.assertEqual([e["message"] for e in events],
                         ["Apple ID credentials: ", "Apple ID password: "])
        self.assertTrue(all(e["secure"] for e in events))
        self.assertNotIn(b"secret", output.getvalue())

    def test_provisioning_exception_clears_pending_password(self):
        portal, _ = self.portal([
            json.dumps({"email": "test@example.com", "password": "first-secret"}),
        ])
        child = Mock()
        child.stdout = iter(['{"event":"configuration"}', '{"event":"invalid"}'])
        child.poll.return_value = None
        from unittest.mock import MagicMock
        context = MagicMock()
        context.__enter__.return_value = child
        with patch.object(desktop.subprocess, "Popen", return_value=context):
            with self.assertRaisesRegex(ValueError, "Missing authenticated signing identity"):
                portal.run("unused-helper")
        self.assertIsNone(portal._pending_password)
        child.kill.assert_called_once()

    def test_launch_failure_clears_previous_password(self):
        portal, _ = self.portal([])
        portal._pending_password = "stale-secret"
        with patch.object(desktop.subprocess, "Popen", side_effect=OSError("launch failed")):
            with self.assertRaises(OSError):
                portal.run("unused-helper")
        self.assertIsNone(portal._pending_password)


class DesktopTests(unittest.TestCase):
    def test_imported_provisioning_is_native_fresh_and_isolated(self):
        import ipa_preview
        with self.assertRaises(ValueError):
            desktop.Provisioning(None, "udid", Mock(), "openssl", Mock(), Mock(),
                                 imported_bundle="com.example.app")
        with self.assertRaises(ValueError):
            desktop.Provisioning(None, "udid", Mock(), "openssl", Mock(), Mock(),
                                 native_helper="native", imported_bundle="app.zagstore.ios")
        with self.assertRaises(ValueError):
            desktop.Provisioning(None, "udid", Mock(), "openssl", Mock(), Mock(),
                                 native_helper="native", upgrade=True, imported_bundle="com.example.app")
        store = Mock()
        store.read.return_value = None  # No prior signing key: keep this a read-only isolation test.
        portal = desktop.Provisioning(None, "udid", store, "openssl", lambda _: TEAM,
                                      lambda _: "test@example.com", native_helper="native",
                                      imported_bundle="com.example.app")
        config = portal.handle({"event": "configuration"})
        self.assertEqual(config["imported_prefix"] + "." + TEAM,
                         ipa_preview.mapped_import_bundle("com.example.app", TEAM))
        self.assertEqual(config["suffixes"], [""])
        multi = desktop.Provisioning(None, "udid", store, "openssl", lambda _: TEAM,
                                     lambda _: "test@example.com", native_helper="native",
                                     components={"": "", "PlugIns/Share.appex": ".ShareExtension"},
                                     imported_bundle="com.example.app")
        self.assertEqual(multi.handle({"event": "configuration"})["suffixes"], ["", ".ShareExtension"])
        self.assertNotIn("account_bootstrap", config)
        portal.handle({"event": "team", "account": "test-account", "teams": []})
        self.assertNotEqual(portal.receipt_item, desktop.scope("installed-leaf", "udid", TEAM))


    def test_imported_app_id_inventory_requires_explicit_consent(self):
        from ui_protocol import Channel
        store = Mock()
        store.read.return_value = None
        out = io.BytesIO()
        channel = Channel(input_stream=io.BytesIO(b'{"value":"IMPORT-APP-IDS"}\n'),
                          event_stream=out, isolate_output=False)
        portal = desktop.Provisioning(None, "udid", store, "openssl", lambda _: TEAM,
                                     channel.ask, native_helper="native",
                                     components={"": "", "PlugIns/Share.appex": ".ShareExtension"},
                                     imported_bundle="com.example.app")
        portal.handle({"event": "team", "account": "test-account", "teams": []})
        event = {"event": "app_id_inventory", "registered": 10, "reused": 1, "needed": 1}
        self.assertTrue(portal.handle(event))
        prompt = json.loads(out.getvalue())
        self.assertEqual(prompt["confirmation"], "IMPORT-APP-IDS")
        self.assertIn("1 reusable, 1 new", prompt["message"])
        self.assertIn("insufficient capacity", prompt["message"])
        with self.assertRaisesRegex(ValueError, "Invalid App ID inventory counts"):
            portal.handle(dict(event, needed=2))
        with self.assertRaisesRegex(ValueError, "Invalid App ID inventory counts"):
            portal.handle(dict(event, registered=True))
        # Apple can report a balance that differs from the inventory count.
        out.seek(0)
        out.truncate(0)
        channel.input = io.BytesIO(b'{"value":"IMPORT-APP-IDS"}\n')
        self.assertTrue(portal.handle(dict(event, maximum=10, available=2)))
        prompt = json.loads(out.getvalue())
        self.assertIn("2 available App ID slots", prompt["message"])
        self.assertNotIn("insufficient capacity", prompt["message"])
        out.seek(0)
        out.truncate(0)
        with self.assertRaisesRegex(ValueError, "0 available slots"):
            portal.handle(dict(event, maximum=10, available=0))
        self.assertEqual(out.getvalue(), b"")
        # With no new IDs required, zero available slots is not a blocker.
        channel.input = io.BytesIO(b'{"value":"IMPORT-APP-IDS"}\n')
        self.assertTrue(portal.handle(dict(event, reused=2, needed=0, maximum=10, available=0)))
        out.seek(0)
        out.truncate(0)
        channel.input = io.BytesIO(b'{"value":"IMPORT-APP-IDS"}\n')
        self.assertTrue(portal.handle(dict(event, maximum=10, available=-1)))
        self.assertIn("did not report a usable quota balance", json.loads(out.getvalue())["message"])
        with self.assertRaisesRegex(ValueError, "Invalid App ID quota balance"):
            portal.handle(dict(event, available=True))
        channel.input = io.BytesIO(b'{"cancel":true}\n')
        with self.assertRaisesRegex(ValueError, "Installation cancelled"):
            portal.handle(event)

    def test_bundled_profile_root_matches_existing_pin(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder) / "apple-root.pem"
            desktop.prepare_profile_root(installer.artifact, installer.ROOT, root)
            der = base64.b64decode("".join(root.read_text().splitlines()[1:-1]), validate=True)
            import hashlib
            self.assertEqual(hashlib.sha256(der).hexdigest(), installer.artifact.APPLE_ROOT)

    def test_provider_origin_requires_verified_https_origin(self):
        self.assertEqual(desktop.provider_origin("https://ani.example/"), "https://ani.example")
        for bad in ("", "http://ani.example", "https://user:password@ani.example",
                    "https://ani.example:443", "https://ani.example/v3", "https://ani.example/?q=x"):
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                desktop.provider_origin(bad)

    def test_native_provision_requires_consent_and_reuses_account_state_offline(self):
        store = Mock()
        store.read.return_value = None
        approve = Mock(side_effect=["no", "ANISETTE"])
        native = desktop.NativeAnisette("helper", store, approve)
        native.item = desktop.scope("native", "one-account")
        with patch.object(desktop, "command") as command:
            with self.assertRaisesRegex(ValueError, "cancelled"):
                native.headers(prepare=True)
            command.assert_not_called()
            command.side_effect = [b'{"state":"c3RhdGU=","headers":{"source":"new"}}',
                                   b'{"headers":{"source":"offline"}}']
            self.assertEqual(native.headers(prepare=True), {"source": "new"})
            self.assertEqual(native.headers(prepare=False), {"source": "offline"})
            self.assertEqual(command.call_args.args[:2], (["helper", "headers"], b"state"))
        store.write.assert_called_once_with(native.item, b"state")

    def test_native_failure_keeps_stored_identity_and_logs_trace(self):
        store = Mock()
        store.read.return_value = b"stored"
        native = desktop.NativeAnisette("helper", store, Mock())
        native.item = desktop.scope("native", "one-account")
        failed = (b'{"status":4,"requests":2,"network_hint":"Apple is unavailable.",'
                  b'"trace":"lookup 200 (text/x-xml-plist, 30482 B, new, http/1.1, tx 1, 9 ms) > '
                  b'start-provisioning 503 (text/html, 190 B, new, http/1.1, tx 1, 5 ms)"}')
        with patch.object(desktop, "command", return_value=failed), \
                contextlib.redirect_stderr(io.StringIO()) as err, self.assertRaisesRegex(ValueError, "status 4 after 2"):
            native.headers(prepare=True)
        self.assertIn("start-provisioning 503 (text/html, 190 B", err.getvalue())
        store.write.assert_not_called()
        store.delete_session.assert_not_called()
        self.assertEqual(native.state, b"stored")

    def test_remote_selection_requires_explicit_approval_before_provider_exchange(self):
        portal = desktop.Provisioning("https://ani.example", "udid", Mock(), "openssl", Mock(),
                                      Mock(side_effect=["apple@example.invalid", "no"]))
        with self.assertRaisesRegex(ValueError, "cancelled"):
            portal.handle({"event": "configuration"})
        self.assertIsNone(portal.anisette_scope)

    def test_account_candidate_requires_explicit_native_opt_in_and_matching_account(self):
        import json
        store = Mock()
        store.read.return_value = None
        portal = desktop.Provisioning(None, "udid", store, "openssl", lambda _: TEAM,
                                      Mock(return_value="apple@example.invalid"), "native")
        event = {"event": "account_bootstrap", "credential": {
            "accountID": "12345", "token": "synthetic",
            "expiresAtMs": int((dt.datetime.now(dt.timezone.utc).timestamp() + 300) * 1000)}}
        self.assertNotIn("account_bootstrap", portal.handle({"event": "configuration"}))
        with self.assertRaisesRegex(ValueError, "Unexpected account"):
            portal.handle(event)
        portal.account_bootstrap = True
        self.assertTrue(portal.handle({"event": "configuration"})["account_bootstrap"])
        portal.handle({"event": "team", "account": "12345", "teams": [{"id": TEAM}]})
        with self.assertRaisesRegex(ValueError, "Invalid portable"):
            portal.handle({**event, "credential": {**event["credential"], "accountID": "67890"}})
        self.assertTrue(portal.handle(event))
        self.assertEqual(json.loads(portal.account_credential)["token"], event["credential"])
        store.write.assert_not_called()
        with self.assertRaisesRegex(ValueError, "Unexpected account"):
            portal.handle(event)

    def test_portable_authentication_identity_accepts_only_native_snapshot(self):
        import base64
        raw = json.dumps({"kind": "apple-auth-state", "version": 1,
                          "files": {"identity.json": "e30=", "adi.pb": "AQI="}}).encode()
        self.assertEqual(desktop.portable_authentication_identity(raw), base64.b64encode(raw).decode())
        for invalid in (None, b"", b"{}", b"x" * 32769,
                        raw.replace(b"adi.pb", b"session.json"),
                        raw.replace(b"AQI=", b"!!!!")):
            self.assertIsNone(desktop.portable_authentication_identity(invalid))

    def test_portable_apple_token_is_opaque_not_restricted_to_ascii_graphics(self):
        import json
        store = Mock()
        store.read.return_value = None
        portal = desktop.Provisioning(None, "udid", store, "openssl", lambda _: TEAM,
                                      Mock(return_value="apple@example.invalid"), "native")
        portal.account_bootstrap = True
        portal.handle({"event": "configuration"})
        portal.handle({"event": "team", "account": "12345", "teams": [{"id": TEAM}]})
        # Opaque Apple tokens may contain non-ASCII data or spaces. Do not
        # enforce a speculative alphabet; the bound identity and live Apple
        # service verification are authoritative.
        event = {"event": "account_bootstrap", "credential": {
            "accountID": "12345", "token": "test token · \\u00e9",
            "expiresAtMs": int((dt.datetime.now(dt.timezone.utc).timestamp() + 300) * 1000)}}
        self.assertTrue(portal.handle(event))
        self.assertEqual(json.loads(portal.account_credential)["token"]["token"], event["credential"]["token"])
        store.write.assert_not_called()

    def test_local_account_bootstrap_refuses_non_native_or_same_build(self):
        with patch.object(installer, "stage_local_candidate") as stage:
            with self.assertRaisesRegex(ValueError, "newer local candidate"):
                installer.upgrade_local_candidate(Path("candidate.ipa"), "a" * 64, "1.0.0", "6",
                    None, Path("."), Mock(), Mock(), account_bootstrap_dev=True)
            stage.assert_not_called()

    def test_direct_verification_paste_is_secure_and_requires_active_challenge(self):
        from ui_protocol import Channel
        event = {"retry": False, "unknown": False, "sms": True, "numbers": []}
        out = io.BytesIO()
        channel = Channel(input_stream=io.BytesIO(b'{"value":"012-345"}\n'),
                          event_stream=out, isolate_output=False)
        self.assertEqual(desktop.two_factor(event, channel.ask),
                         {"action": "code", "code": "012345"})
        self.assertTrue(json.loads(out.getvalue())["secure"])
        self.assertNotIn(b"012-345", out.getvalue())
        with self.assertRaises(ValueError):
            desktop.two_factor(dict(event, unknown=True), lambda _: "012345")
        with self.assertRaises(ValueError):
            desktop.two_factor(event, lambda _: "0123457")

    def test_delivery_status_does_not_claim_an_sms_was_received(self):
        event = {"retry": True, "unknown": False, "sms": True, "numbers": [],
                 "delivery": "sms_not_resent"}
        approve = Mock(return_value="q")
        self.assertEqual(desktop.two_factor(event, approve), {"action": "abort"})
        self.assertIn("Apple did not send another SMS code", approve.call_args.args[0])
        event["delivery"] = "sms_already_active"
        self.assertEqual(desktop.two_factor(event, approve), {"action": "abort"})
        self.assertIn("a new text message is not confirmed", approve.call_args.args[0])
        event["delivery"] = "private-raw-server-text"
        self.assertEqual(desktop.two_factor(event, approve), {"action": "abort"})
        self.assertNotIn("private-raw-server-text", approve.call_args.args[0])

    def test_verification_method_and_retry_are_visible_in_prompt(self):
        event = {"retry": True, "unknown": False, "sms": True,
                 "numbers": [{"id": 77, "last_two": "12"}]}
        approve = Mock(return_value="c")
        with patch.object(desktop, "secret", return_value="012345"):
            self.assertEqual(desktop.two_factor(event, approve),
                             {"action": "code", "code": "012345"})
        prompt = approve.call_args.args[0]
        self.assertIn("another verification attempt", prompt)
        self.assertIn("current SMS code", prompt)
        self.assertIn("number ending in 12", prompt)
        self.assertNotIn("012345", prompt)

    def test_unknown_second_factor_requires_a_delivery_method(self):
        event = {"retry": False, "unknown": True, "sms": False,
                 "numbers": [{"id": 77, "last_two": "12"}]}
        with patch.object(desktop, "secret") as secret_input:
            self.assertEqual(desktop.two_factor(event, lambda _: "c"), {"action": "abort"})
            self.assertEqual(desktop.two_factor(event, lambda _: "1"), {"action": "sms", "id": 77})
            secret_input.assert_not_called()
        event["unknown"] = False
        with patch.object(desktop, "secret", return_value="012345"):
            self.assertEqual(desktop.two_factor(event, lambda _: "c"),
                             {"action": "code", "code": "012345"})

    def test_profile_must_cover_exact_app_device_key_and_entitlements(self):
        identifier = f"{TEAM}.{BUNDLE}"
        profile = {
            "LocalProvision": True, "TeamIdentifier": [TEAM],
            "DeveloperCertificates": [b"certificate"], "ProvisionedDevices": ["udid"],
            "ExpirationDate": dt.datetime.now(dt.timezone.utc) + dt.timedelta(days=1),
            "Entitlements": {"application-identifier": identifier,
                             "com.apple.developer.team-identifier": TEAM, "get-task-allow": True,
                             "keychain-access-groups": [f"{TEAM}.*"]},
        }
        check = desktop.personal_entitlements
        self.assertEqual(check(installer.artifact, profile, b"certificate", TEAM, "UDID")
                         ["keychain-access-groups"], [identifier])
        for change in ({"LocalProvision": False}, {"TeamIdentifier": ["wrong"]},
                       {"ProvisionedDevices": ["wrong"]}, {"DeveloperCertificates": [b"wrong"]},
                       {"Entitlements": {"application-identifier": identifier}}):
            with self.subTest(change=change), self.assertRaises(ValueError):
                check(installer.artifact, {**profile, **change}, b"certificate", TEAM, "udid")

    def test_occupied_destination_blocks_before_any_portal_mutation(self):
        with tempfile.TemporaryDirectory() as folder:
            scratch = Path(folder)
            source = scratch / "input.ipa"
            with zipfile.ZipFile(source, "w") as archive:
                archive.writestr("Payload/Zag.app/Info.plist", plistlib.dumps({
                    "CFBundleIdentifier": installer.artifact.ORIGINAL,
                }))
            root = scratch / "root.pem"
            root.write_text("mock certificate")
            device = Mock()
            device.usb_device.return_value = ("device", "udid")
            device.apps.return_value = [{"bundleIdentifier": BUNDLE}]

            def run_portal(portal, _):
                portal.handle({"event": "team", "account": "account",
                               "teams": [{"id": TEAM, "name": "Personal Team"}]})
                self.fail("occupied destination was authorized")

            cache = Mock()
            cache.installer_tools.return_value = ("auth", "signer", "openssl", None)
            def acquire(_, _release, _helper, destination):
                shutil.copyfile(source, destination)

            with patch.object(installer.releases, "acquire", side_effect=acquire), \
                 patch.object(desktop, "prepare_profile_root"), patch.object(desktop.Provisioning, "run", run_portal), \
                 patch.object(desktop, "sign") as sign:
                with self.assertRaisesRegex(ValueError, "already installed"):
                    installer.install_release(RELEASE, "release-helper", root, "https://ani.example", None, scratch, device, cache,
                                              approve=lambda _: "1")
                device.install.assert_not_called()
                sign.assert_not_called()

    def test_signing_validation_failure_prevents_installation(self):
        device = Mock()
        with patch.object(installer.artifact, "validate", side_effect=ValueError("invalid signature")):
            with self.assertRaisesRegex(ValueError, "invalid signature"):
                installer.validate_and_install(Path("signed"), RELEASE, TEAM, Path("root"), Path("."), device,
                                               "target", "udid", Mock(), b"leaf")
        device.install.assert_not_called()

    def test_upgrade_refuses_to_create_a_new_certificate(self):
        store = Mock()
        store.read.return_value = None
        approve = Mock()
        identity = desktop.Identity(store, "account", TEAM, "openssl", approve, upgrade=True)
        with self.assertRaisesRegex(ValueError, "existing local signing key"):
            identity.select([])
        approve.assert_not_called()
        store.write.assert_not_called()

    def test_extensions_keep_their_identifier_suffix(self):
        with tempfile.TemporaryDirectory() as folder:
            app = Path(folder)
            extension = app / "PlugIns/Widget.appex"
            extension.mkdir(parents=True)
            info = extension / "Info.plist"
            info.write_bytes(plistlib.dumps({"CFBundleIdentifier": "app.zagstore.ios.widgets.home"}))
            self.assertEqual(desktop.signing_components(app, "app.zagstore.ios"),
                             {"": "", "PlugIns/Widget.appex": ".widgets.home"})
            info.write_bytes(plistlib.dumps({"CFBundleIdentifier": "another.app.widget"}))
            with self.assertRaisesRegex(ValueError, "does not belong"):
                desktop.signing_components(app, "app.zagstore.ios")


class PrecompiledHelpersTests(unittest.TestCase):
    def create_inventory(self, folder):
        root = Path(folder)
        (root / "lib").mkdir()
        for name in ("release", "handoff", "zag_desktop", "zag-desktop-signer",
                     "zag-desktop-anisette", "openssl"):
            path = root / name
            path.write_bytes(b"test helper fixture")
            path.chmod(0o700)
        for name in ("libssl.3.dylib", "libcrypto.3.dylib"):
            (root / "lib" / name).write_bytes(b"test library fixture")
        return root

    def test_missing_helpers_fail_closed(self):
        with tempfile.TemporaryDirectory() as folder:
            with self.assertRaisesRegex(ValueError, "Required precompiled helper"):
                desktop.PrecompiledCache(folder)

    def test_precompiled_adapter_reuses_exact_binaries(self):
        with tempfile.TemporaryDirectory() as folder:
            root = self.create_inventory(folder)
            adapter = desktop.PrecompiledCache(root)
            canonical = root.resolve()
            self.assertEqual(adapter.build_swift("release", []), canonical / "release")
            self.assertEqual(adapter.build_swift("handoff", []), canonical / "handoff")
            self.assertEqual(adapter.signer_tools(None),
                             (canonical / "zag-desktop-signer", canonical / "openssl"))
            self.assertEqual(adapter.installer_tools(None, native=True),
                             (canonical / "zag_desktop", canonical / "zag-desktop-signer",
                              canonical / "openssl", canonical / "zag-desktop-anisette"))
            with self.assertRaisesRegex(ValueError, "Unknown precompiled"):
                adapter.build_swift("unexpected", [])

    def test_writable_or_symlinked_executable_rejected(self):
        with tempfile.TemporaryDirectory() as folder:
            root = self.create_inventory(folder)
            (root / "openssl").chmod(0o777)
            with self.assertRaisesRegex(ValueError, "insecure ownership or permissions"):
                desktop.PrecompiledCache(root)
            (root / "openssl").unlink()
            (root / "openssl").symlink_to(root / "release")
            with self.assertRaisesRegex(ValueError, "Required precompiled helper"):
                desktop.PrecompiledCache(root)

    def test_missing_library_rejected(self):
        with tempfile.TemporaryDirectory() as folder:
            root = self.create_inventory(folder)
            (root / "lib" / "libcrypto.3.dylib").unlink()
            with self.assertRaisesRegex(ValueError, "Missing packaged OpenSSL dependency"):
                desktop.PrecompiledCache(root)

