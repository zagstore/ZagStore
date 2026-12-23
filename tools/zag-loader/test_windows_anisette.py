import os
import ssl
import windows_anisette as adi
from unittest.mock import ANY
import unittest
from unittest.mock import MagicMock, patch

from windows_anisette import ProvisioningTransport, WindowsAnisetteLibrary


_LOOKUP = "https://gsa.apple.com/grandslam/GsService2/lookup"
_START = "https://gsa.apple.com/grandslam/MidService/startProvisioning"


class ProvisioningTransportTests(unittest.TestCase):
    def test_pinned_trust(self):
        context = adi.apple_tls_context()
        self.assertTrue(context.check_hostname)
        self.assertEqual(context.verify_mode, ssl.CERT_REQUIRED)
        self.assertEqual(context.get_ca_certs(binary_form=True), [adi.ROOT_FILE.read_bytes()])
        with patch.object(adi, "ROOT_FILE") as root:
            root.read_bytes.return_value = b"tampered"
            with self.assertRaisesRegex(ValueError, "integrity"):
                adi.apple_tls_context()
            root.read_bytes.side_effect = FileNotFoundError()
            with self.assertRaisesRegex(ValueError, "missing"):
                adi.apple_tls_context()

    @patch("windows_anisette.http.client.HTTPSConnection")
    def test_only_the_verified_apple_origin_and_ordered_paths_are_allowed(self, connect):
        transport = ProvisioningTransport(True)
        for url, method in (
            (_LOOKUP.replace("apple.com", "example.com"), "GET"),
            (_LOOKUP + "?unexpected=1", "GET"),
            (_START, "POST"),
            (_LOOKUP, "POST"),
        ):
            with self.subTest(url=url, method=method), self.assertRaises(ValueError):
                transport.request(url, method, {}, b"")
        with self.assertRaises(ValueError):
            ProvisioningTransport(False).request(_LOOKUP, "GET", {}, b"")
        connect.assert_not_called()

    @patch("windows_anisette.http.client.HTTPSConnection")
    def test_fresh_connection_for_lookup_retry_and_no_post_replay(self, connect):
        connections = [MagicMock() for _ in range(3)]
        connect.side_effect = connections
        for connection, status in zip(connections, (502, 200, 503)):
            response = connection.getresponse.return_value.__enter__.return_value
            response.status = status
            response.read.return_value = b"fixture"
            response.getheaders.return_value = []
            response.getheader.return_value = None
        transport = ProvisioningTransport(True)
        self.assertEqual(transport.request(_LOOKUP, "GET", {}, b""), (200, b"fixture", []))
        self.assertEqual(transport.request(_START, "POST", {}, b"fixture"), (503, b"fixture", []))
        self.assertEqual(transport.requests, 2)
        self.assertEqual(connect.call_count, 3)
        for connection in connections:
            connection.close.assert_called_once()

    @patch("windows_anisette.http.client.HTTPSConnection")
    def test_requests_carry_the_macos_urlsession_defaults_and_keep_apple_auth_values(self, connect):
        response = connect.return_value.getresponse.return_value.__enter__.return_value
        response.status = 200
        response.read.return_value = b"fixture"
        response.getheaders.return_value = []
        response.getheader.return_value = None
        transport = ProvisioningTransport(True)
        transport.request(_LOOKUP, "GET", {"User-Agent": "akd/1.0", "accept": "text/x-xml-plist"}, b"")
        sent = connect.return_value.request.call_args.kwargs["headers"]
        self.assertEqual(sent["User-Agent"], "akd/1.0")
        self.assertEqual(sent["accept"], "text/x-xml-plist", "apple-auth's own header wins")
        self.assertNotIn("Accept", sent, "no duplicate under another case")
        self.assertEqual(sent["Accept-Language"], "en-US,en;q=0.9")
        self.assertEqual(sent["Accept-Encoding"], "gzip, deflate")

    def test_response_bodies_are_decoded_like_urlsession_and_bounded(self):
        import gzip, zlib
        body = b"<plist>fixture</plist>"
        self.assertEqual(adi.decoded_body(body, None), body)
        self.assertEqual(adi.decoded_body(body, "identity"), body)
        self.assertEqual(adi.decoded_body(gzip.compress(body), "gzip"), body)
        self.assertEqual(adi.decoded_body(zlib.compress(body), "deflate"), body)
        with self.assertRaises(ValueError):
            adi.decoded_body(body, "br")
        with self.assertRaises(ValueError):
            adi.decoded_body(b"not gzip", "gzip")
        with self.assertRaisesRegex(ValueError, "size limit"):
            adi.decoded_body(gzip.compress(b"\0" * (adi._LIMIT + 2)), "gzip")

    @patch("windows_anisette.http.client.HTTPSConnection")
    def test_trace_records_only_safe_metadata_in_the_macos_format(self, connect):
        from ui_protocol import sanitized_trace
        response = connect.return_value.getresponse.return_value.__enter__.return_value
        response.status = 200
        response.read.return_value = b"x" * 412
        response.getheaders.return_value = [("Set-Cookie", "SECRET")]
        response.getheader.side_effect = lambda name: {"Content-Type": "text/x-xml-plist; charset=utf-8",
                                                       "Retry-After": "SECRET\r\nInjected: 1"}.get(name)
        transport = ProvisioningTransport(True)
        transport.request(_LOOKUP, "GET", {"X-Apple-I-MD": "SECRET-OTP"}, b"")
        transport.request(_START, "POST", {}, b"SECRET-BODY")
        trace = " > ".join(transport.trace)
        self.assertRegex(transport.trace[0], r"^lookup 200 \(text/x-xml-plist, 412 B, new, http/1\.1, tx 1, \d+ ms\)$")
        self.assertTrue(transport.trace[1].startswith("start-provisioning 200 ("))
        self.assertNotIn("SECRET", trace)
        self.assertEqual(sanitized_trace(trace), trace, "accepted by the shared trace sanitiser")


@unittest.skipUnless(os.name == "nt" and os.getenv("ZAG_TEST_WINDOWS_ADI_DLL"), "requires built Windows ADI DLL")
class NativeWindowsAnisetteTests(unittest.TestCase):
    def setUp(self):
        self.library = WindowsAnisetteLibrary(os.environ["ZAG_TEST_WINDOWS_ADI_DLL"])

    @patch("windows_anisette.http.client.HTTPSConnection")
    def test_native_identity_never_contacts_apple(self, connect):
        identity = self.library.run("identity")["identity"]
        self.assertIn("com.apple.AuthKit/1", identity["X-MMe-Client-Info"])
        connect.assert_not_called()

    @patch("windows_anisette.http.client.HTTPSConnection")
    def test_native_callback_accepts_fixture_and_fails_closed(self, connect):
        response = connect.return_value.getresponse.return_value.__enter__.return_value
        response.status = 200
        response.read.return_value = b"invalid lookup plist"
        response.getheaders.return_value = []
        response.getheader.return_value = None
        outcome = self.library.run("provision")
        self.assertNotEqual(outcome["status"], 0)
        self.assertEqual(outcome["requests"], 1)
        self.assertRegex(outcome["trace"], r"^lookup 200 \(20 B, new, http/1\.1, tx 1, \d+ ms\)$")
        connect.assert_called_once_with("gsa.apple.com", timeout=20, context=ANY)
