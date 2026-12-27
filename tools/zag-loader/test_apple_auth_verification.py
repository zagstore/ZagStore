"""apple-auth 0.1.5 verification and reauthentication, identical on macOS and
Windows: the shared conversation, the Windows DLL bridge (simulated library
driving the real ctypes callbacks), expired/rejected sessions and the refusal
of the engine's own isideload sign-in. No network, no Keychain."""
import ctypes as c
import io
import json
import time
import unittest
from unittest import mock

import desktop
import windows_anisette


def answers(*values):
    replies = iter(values)
    return lambda prompt: next(replies)


class ConversationTests(unittest.TestCase):
    PHONES = [{"id": 7, "display_number": "+44 •••• ••••12"}, {"id": 9, "display_number": "(•••) •••-••34"}]

    def reply(self, message, *choices):
        return desktop.AppleAuthConversation(answers(*choices)).reply(message)

    def test_trusted_device_code_resend_devices_and_sms(self):
        code = {"event": "code", "retry": False, "method": "trusted_device", "phones": self.PHONES}
        self.assertEqual(self.reply(code, "123 456"), {"code": "123456"})
        self.assertEqual(self.reply(code, "r"), {"resend": True})
        self.assertEqual(self.reply(code, "d"), {"method": "trusted_device"})
        self.assertEqual(self.reply(code, "2"), {"method": "sms", "phone": 9})
        self.assertEqual(self.reply(code, "q"), {"cancel": True})
        self.assertEqual(self.reply(code, "x", "y", "z"), {"cancel": True})      # three invalid answers cancel

    def test_sms_code_and_phone_selection(self):
        sms = {"event": "code", "retry": True, "method": "sms", "phones": self.PHONES[:1]}
        self.assertEqual(self.reply(sms, "654321"), {"code": "654321"})
        self.assertEqual(self.reply(sms, "r"), {"resend": True})
        phones = {"event": "phones", "phones": self.PHONES, "recovery": False}
        self.assertEqual(self.reply(phones, "1"), {"phone": 7})
        self.assertEqual(self.reply(phones, "d"), {"phone": 0})
        self.assertEqual(self.reply(phones, "q"), {"cancel": True})
        self.assertEqual(self.reply(dict(phones, recovery=True), "2"), {"phone": 9})

    def test_prompt_uses_the_existing_localised_choices(self):
        prompts = []
        desktop.AppleAuthConversation(lambda prompt: prompts.append(prompt) or "q").reply(
            {"event": "code", "retry": False, "method": "trusted_device", "phones": self.PHONES})
        self.assertIn("SMS to number ending in 12", prompts[0])
        self.assertIn("Resend trusted device code", prompts[0])


class FakeLibrary:
    """Stands in for apple_auth_client.dll: calls the real ctypes callbacks."""

    def __init__(self, script):
        self.script = script
        self.logins = []

    def client_create(self, config, client):
        c.cast(client, c.POINTER(c.c_void_p))[0] = 1
        return 0

    def client_free(self, client):
        pass

    def account_session_free(self, account):
        pass

    def client_buffer_free(self, buffer):
        pass

    def client_last_error(self):
        return b"GrandSlam rejected (code -20101)"

    def client_developer_session(self, client, account, buffer):
        data = json.dumps({"account_id": "000123", "token": "synthetic-token", "expires_at_ms": 4102444800000}).encode()
        self._keep = c.create_string_buffer(data)
        target = c.cast(buffer, c.POINTER(windows_anisette._Buffer))[0]
        target.data, target.size = c.addressof(self._keep), len(data)
        return 0

    def client_login_ex(self, client, email, password, verification, flags, account):
        v = c.cast(verification, c.POINTER(windows_anisette._Verification))[0]
        self.logins.append((v.method, v.phone_number_id, flags))
        return self.script(self, v, account)


def deliver_code(v):
    output = c.create_string_buffer(8)
    written = c.c_size_t()
    status = v.code(None, c.cast(output, c.c_void_p), 8, c.byref(written))
    return status, output.raw[:written.value]


def library(script):
    lib = windows_anisette.WindowsAnisetteLibrary.__new__(windows_anisette.WindowsAnisetteLibrary)
    fake = FakeLibrary(script)
    for name in ("client_create", "client_free", "account_session_free", "client_buffer_free", "client_last_error",
                 "client_developer_session", "client_login_ex"):
        setattr(lib, name, getattr(fake, name))
    lib.can_login = True
    return lib, fake


class WindowsLoginTests(unittest.TestCase):
    def test_trusted_device_code_then_session(self):
        def script(fake, v, account):
            status, code = deliver_code(v)
            if status or code != b"123456":
                return 1
            c.cast(account, c.POINTER(c.c_void_p))[0] = 5
            return 0
        lib, fake = library(script)
        events = []
        result = lib.login("user@example.com", "pw", b"state", lambda e: events.append(e) or {"code": "123456"})
        self.assertEqual(result["result"], "session")
        self.assertEqual(result["session"]["token"], "synthetic-token")
        self.assertEqual(events[0]["event"], "code")
        self.assertEqual(fake.logins, [(windows_anisette.AAUTH_VERIFY_AUTOMATIC, 0, windows_anisette.AAUTH_LOGIN_RECOVER_SMS_DELIVERY)])

    def test_resend_and_switch_to_sms_restart_with_the_chosen_method(self):
        def script(fake, v, account):
            if v.method == windows_anisette.AAUTH_VERIFY_SMS:
                phones = c.create_string_buffer(json.dumps([{"id": 7, "display_number": "••12"}]).encode())
                selected = c.c_int64()
                if v.phone_number_id == 0 and v.select_phone(None, phones.value, c.byref(selected)):
                    return 1
            status, code = deliver_code(v)
            if status:
                return 1
            c.cast(account, c.POINTER(c.c_void_p))[0] = 5
            return 0
        lib, fake = library(script)
        replies = iter([{"resend": True}, {"method": "sms", "phone": 0}, {"phone": 7}, {"code": "222222"}])
        result = lib.login("user@example.com", "pw", b"state", lambda e: next(replies))
        self.assertEqual(result["result"], "session")
        self.assertEqual([m for m, _, _ in fake.logins], [windows_anisette.AAUTH_VERIFY_AUTOMATIC,
                                                           windows_anisette.AAUTH_VERIFY_TRUSTED_DEVICE,
                                                           windows_anisette.AAUTH_VERIFY_SMS])
        self.assertIn("restart", result["trace"])

    def test_rejection_cancel_and_bounded_restarts(self):
        lib, _ = library(lambda fake, v, account: 1)
        self.assertEqual(lib.login("u@e.com", "pw", b"s", lambda e: {"cancel": True}),
                         {"result": "rejected", "apple_code": -20101, "trace": ""})
        lib, fake = library(lambda fake, v, account: deliver_code(v)[0] or 1)
        result = lib.login("u@e.com", "pw", b"s", lambda e: {"resend": True})
        self.assertEqual(len(fake.logins), 4)
        self.assertEqual(result["result"], "cancelled")

    def test_old_library_is_refused_without_fallback(self):
        lib = windows_anisette.WindowsAnisetteLibrary.__new__(windows_anisette.WindowsAnisetteLibrary)
        lib.can_login = False
        with self.assertRaises(ValueError):
            lib.login("u@e.com", "pw", b"s", lambda e: {})

    def test_sign_in_transport_refuses_provisioning_and_other_hosts(self):
        transport = windows_anisette.AuthenticationTransport()
        for url in ("https://gsa.apple.com/grandslam/MidService/startProvisioning", "https://example.com/grandslam/GsService2",
                    "http://gsa.apple.com/grandslam/GsService2", "https://gsa.apple.com:8443/auth", "https://gsa.apple.com/other"):
            with self.assertRaises(ValueError):
                transport.request(url, "POST", {}, b"")
        self.assertEqual(transport.blocked, "path")


class ReauthenticationTests(unittest.TestCase):
    def portal(self):
        from ui_protocol import Channel
        channel = Channel(input_stream=io.BytesIO(), event_stream=io.BytesIO(), isolate_output=False)
        portal = desktop.Provisioning.__new__(desktop.Provisioning)
        portal.approve = channel.ask
        portal.native = mock.Mock()
        portal.email = "user@example.com"
        portal.session_enabled, portal.session_checked = True, False
        portal._pending_password = "pw"
        portal.store = mock.Mock()
        portal.reauthenticate = False
        return portal

    def test_expired_saved_session_signs_in_with_apple_auth(self):
        portal = self.portal()
        portal.saved_session = {"account": "user@example.com", "accountID": "1", "token": "old", "expires": int(time.time()) + 30}
        portal.native.apple_auth_session.return_value = {"account": "user@example.com", "accountID": "1", "token": "new",
                                                         "expires": int(time.time()) + 86400}
        with mock.patch.object(desktop, "validate_saved_session", side_effect=lambda value, email: value):
            restored = portal.handle({"event": "saved_session"})
        self.assertEqual(restored["token"], "new")
        portal.native.apple_auth_session.assert_called_once()

    def test_engine_password_path_is_never_used(self):
        portal = self.portal()
        with self.assertRaises(ValueError):
            portal.handle({"event": "password"})
        portal.reauthenticate = True
        with self.assertRaises(desktop.ReauthenticationRequired):
            portal.handle({"event": "password"})

    def test_rejected_session_restarts_the_run_exactly_once(self):
        portal = self.portal()
        runs = []

        def once(binary):
            runs.append(binary)
            if len(runs) == 1:
                raise desktop.ReauthenticationRequired()
            return "done"
        with mock.patch.object(portal, "_run_once", side_effect=once):
            self.assertEqual(portal.run("engine"), "done")
        self.assertEqual(len(runs), 2)
        with mock.patch.object(portal, "_run_once", side_effect=desktop.ReauthenticationRequired()):
            with self.assertRaises(ValueError):
                portal.run("engine")


if __name__ == "__main__":
    unittest.main()
