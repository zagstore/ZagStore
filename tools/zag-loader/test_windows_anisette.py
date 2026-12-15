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
        transport = ProvisioningTransport(True)
        self.assertEqual(transport.request(_LOOKUP, "GET", {}, b""), (200, b"fixture", []))
        self.assertEqual(transport.request(_START, "POST", {}, b"fixture"), (503, b"fixture", []))
        self.assertEqual(transport.requests, 2)
        self.assertEqual(connect.call_count, 3)
        for connection in connections:
            connection.close.assert_called_once()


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
        outcome = self.library.run("provision")
        self.assertNotEqual(outcome["status"], 0)
        self.assertEqual(outcome["requests"], 1)
        connect.assert_called_once_with("gsa.apple.com", timeout=20, context=ANY)
