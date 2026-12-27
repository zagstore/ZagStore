"""apple-auth complete sign-in restored into the engine's saved-session path.

Offline only: the helper is mocked; no network, Keychain or ADI access."""
import datetime as dt
import io
import json
import unittest
from unittest.mock import Mock

import desktop

TEAM = "ABCDE12345"


def fresh(**changes):
    return dict({"account": "test@example.com", "accountID": "000123", "token": "apple-auth token",
                 "expires": int(dt.datetime.now(dt.timezone.utc).timestamp()) + 3600}, **changes)


class AppleAuthSignInTests(unittest.TestCase):
    def setUp(self):
        self.enabled = desktop.APPLE_AUTH_SIGN_IN
        desktop.APPLE_AUTH_SIGN_IN = True

    def tearDown(self):
        desktop.APPLE_AUTH_SIGN_IN = self.enabled

    def portal(self, keep=True, saved=None, result=None, error=None):
        from ui_protocol import Channel
        wire = (json.dumps({"value": json.dumps({"email": "test@example.com", "password": "pw", "keep": keep})})
                + "\n").encode()
        channel = Channel(input_stream=io.BytesIO(wire), event_stream=io.BytesIO(), isolate_output=False)
        channel.persistent_sessions = True
        store = Mock()
        store.read_session.return_value = None if saved is None else json.dumps(saved).encode()
        store.write_session.side_effect = lambda item, value: setattr(store.read_session, "return_value", value)
        portal = desktop.AppIDInventory(store, "openssl", lambda _: TEAM, channel.ask, "native")
        portal.native = Mock()
        if error is not None:
            portal.native.apple_auth_session.side_effect = error
        else:
            portal.native.apple_auth_session.return_value = result if result is not None else fresh()
        self.assertTrue(portal.handle({"event": "configuration"})["persistent_session"])
        return portal, store

    def test_fresh_session_is_restored_validated_and_saved(self):
        portal, store = self.portal()
        session = fresh()
        portal.native.apple_auth_session.return_value = session
        self.assertEqual(portal.handle({"event": "saved_session"}), session)
        email, password, _ = portal.native.apple_auth_session.call_args.args
        self.assertEqual((email, password), ("test@example.com", "pw"))
        # The password is consumed: the engine's own sign-in cannot replay it silently.
        self.assertIsNone(portal._pending_password)
        portal.handle({"event": "team", "account": session["accountID"], "teams": [{"id": TEAM, "name": "P"}]})
        self.assertTrue(portal.handle({"event": "session_validated", "session": session}))
        # A new session is written (not treated as an unchanged cached one) and read back.
        self.assertEqual(json.loads(store.write_session.call_args.args[1]), dict(session, teamName="P"))
        store.write.assert_not_called()

    def test_opt_out_signs_in_but_never_saves(self):
        portal, store = self.portal(keep=False)
        session = fresh()
        portal.native.apple_auth_session.return_value = session
        self.assertEqual(portal.handle({"event": "saved_session"}), session)
        portal.handle({"event": "team", "account": session["accountID"], "teams": [{"id": TEAM, "name": "P"}]})
        self.assertTrue(portal.handle({"event": "session_validated", "session": session}))
        store.write_session.assert_not_called()

    def test_saved_keychain_session_is_restored_without_signing_in(self):
        saved = fresh(accountID="123456", token="saved")
        portal, store = self.portal(saved=saved)
        self.assertEqual(portal.handle({"event": "saved_session"}), saved)
        portal.native.apple_auth_session.assert_not_called()

    def test_rejected_fresh_session_falls_back_cleanly(self):
        portal, store = self.portal()
        portal.handle({"event": "saved_session"})
        self.assertTrue(portal.handle({"event": "session_rejected"}))
        self.assertIsNone(portal.saved_session)
        self.assertFalse(portal.saved_session_fresh)

    def test_apple_rejection_stops_without_writing(self):
        portal, store = self.portal(error=ValueError("Apple rejected the sign-in (code -22406)."))
        with self.assertRaises(ValueError) as raised:
            portal.handle({"event": "saved_session"})
        self.assertNotIn("pw", str(raised.exception))
        store.write_session.assert_not_called()
        store.write.assert_not_called()

    def test_wrong_account_or_expired_fresh_session_is_refused(self):
        for bad in (fresh(account="other@example.com"), fresh(expires=1)):
            portal, store = self.portal(result=bad)
            with self.assertRaises(ValueError):
                portal.handle({"event": "saved_session"})
            store.write_session.assert_not_called()

    def test_switch_off_keeps_the_engine_sign_in(self):
        desktop.APPLE_AUTH_SIGN_IN = False
        portal, _ = self.portal()
        self.assertIsNone(portal.handle({"event": "saved_session"}))
        portal.native.apple_auth_session.assert_not_called()


class ProductionPathEquivalentTests(AppleAuthSignInTests):
    """The ten engine-sign-in tests in test_desktop.py (run there with the new
    path switched off) re-expressed on the production apple-auth path."""

    def test_combined_password_used_once_never_shown_and_engine_prompt_refused(self):
        from ui_protocol import Channel
        wire = (json.dumps({"value": json.dumps({"email": "test@example.com", "password": "private-password",
                                                  "keep": True})}) + "\n").encode()
        channel = Channel(input_stream=io.BytesIO(wire), event_stream=io.BytesIO(), isolate_output=False)
        channel.persistent_sessions = True
        for factory in (lambda: desktop.AppIDInventory(Mock(), "openssl", lambda _: TEAM, channel.ask, "native",
                                                       authentication_only=True),):
            portal = factory()
            portal.store.read_session.return_value = None
            portal.native = Mock()
            portal.native.apple_auth_session.return_value = fresh()
            self.assertTrue(portal.handle({"event": "configuration"})["authentication_only"])
            portal.handle({"event": "saved_session"})
            self.assertEqual(portal.native.apple_auth_session.call_args.args[1], "private-password")
            self.assertIsNone(portal._pending_password)
            with self.assertRaises(ValueError):           # no secure retry through the engine's sign-in
                portal.handle({"event": "password"})
            self.assertNotIn(b"private-password", channel.events.getvalue())
            portal.native.apple_auth_session.assert_called_once()

    def test_opaque_developer_session_is_saved_restored_and_displayed(self):
        session = fresh(accountID="opaque-account-123", token="test token · é")
        portal, store = self.portal(result=session)
        self.assertEqual(portal.handle({"event": "saved_session"}), session)
        portal.handle({"event": "team", "account": session["accountID"], "teams": [{"id": TEAM, "name": "Example Person"}]})
        self.assertTrue(portal.handle({"event": "session_validated", "session": session}))
        persisted = json.loads(store.write_session.call_args.args[1])
        self.assertEqual(persisted, dict(session, teamName="Example Person"))
        self.assertEqual(desktop.local_session_status(store, "TEST@example.com")["name"], "Example Person")
        again, _ = self.portal(saved=persisted)
        self.assertEqual(again.handle({"event": "saved_session"}), session)
        again.native.apple_auth_session.assert_not_called()      # reused, no second sign-in

    def test_paid_team_only_account_is_explained(self):
        portal, store = self.portal()
        portal.handle({"event": "saved_session"})
        with self.assertRaises(ValueError) as raised:
            portal.handle({"event": "team", "account": "000123", "paid_only": True, "teams": []})
        self.assertEqual(str(raised.exception), desktop.PAID_TEAM_ONLY)
        store.write_session.assert_not_called()
        free, _ = self.portal()
        free.handle({"event": "saved_session"})
        self.assertEqual(free.handle({"event": "team", "account": "000123", "teams": [{"id": TEAM, "name": "P"}]}), TEAM)

    def test_session_validation_keeps_identity_and_header_safety(self):
        for bad in (fresh(accountID="bad\nheader"), fresh(token="bad\r\nheader"), fresh(token="x" * 3501)):
            portal, store = self.portal(result=bad)
            with self.assertRaises(ValueError):
                portal.handle({"event": "saved_session"})
            store.write_session.assert_not_called()
        portal, store = self.portal()
        portal.handle({"event": "saved_session"})
        portal.handle({"event": "team", "account": "000123", "teams": []})
        with self.assertRaisesRegex(ValueError, "does not match authenticated account"):
            portal.handle({"event": "session_validated", "session": fresh(accountID="other-account")})
        store.write_session.assert_not_called()

    def test_session_saved_event_requires_successful_readback(self):
        portal, store = self.portal()
        store.write_session.side_effect = None
        portal.handle({"event": "saved_session"})
        portal.handle({"event": "team", "account": "000123", "teams": []})
        with self.assertRaisesRegex(ValueError, "could not be read back"):
            portal.handle({"event": "session_validated", "session": fresh()})
        events = [json.loads(line) for line in portal.approve.__self__.events.getvalue().splitlines()]
        self.assertFalse(any(event["type"] == "session_saved" for event in events))

    def test_expired_wrong_account_or_unsafe_saved_session_is_removed_then_signs_in(self):
        for saved in (fresh(expires=1), fresh(account="other@example.com"), fresh(token="bad\nheader")):
            with self.subTest(saved=saved["account"]):
                portal, store = self.portal(saved=saved)
                self.assertEqual(portal.handle({"event": "saved_session"}), fresh(expires=portal.saved_session["expires"]))
                store.delete_session.assert_called_once_with(desktop.session_scope("test@example.com"))
                portal.native.apple_auth_session.assert_called_once()

    def test_rejected_session_reauthenticates_and_opt_out_never_saves(self):
        portal, store = self.portal(saved=fresh(accountID="123456", token="saved"))
        portal.handle({"event": "saved_session"})
        portal.native.apple_auth_session.assert_not_called()
        portal.handle({"event": "session_rejected"})
        store.delete_session.assert_called_once_with(desktop.session_scope("test@example.com"))
        with self.assertRaises(desktop.ReauthenticationRequired):   # the run restarts with apple-auth
            portal.handle({"event": "password"})
        portal, store = self.portal(keep=False, saved=fresh())
        portal.handle({"event": "saved_session"})
        portal.handle({"event": "team", "account": "000123", "teams": []})
        portal.handle({"event": "session_validated", "session": portal.saved_session})
        store.write_session.assert_not_called()
        store.read_session.assert_not_called()


if __name__ == "__main__":
    unittest.main()
