import io
import json
import unittest
import tempfile
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch
from ui_protocol import Channel, ReleaseFailure
import releases
import windows_release

class ReleaseRecoveryTests(unittest.TestCase):
    def test_native_classification(self):
        for status in (502, 503, 504):
            error = releases.native_failure('download', f'Official IPA download: The server is temporarily unavailable (HTTP {status}). Try again later.')
            self.assertTrue(error.retryable)
            self.assertEqual(error.code, status)
        for text in ('TLS verification failed. Check the Mac\'s date, macOS trust settings, or an intercepting proxy.', 'The download server redirected outside the authorized release location.', 'secret token'):
            self.assertFalse(releases.native_failure('download', 'Official IPA download: '+text).retryable)

    def test_native_tls_category(self):
        error = releases.native_failure('download', "Official IPA download: TLS verification failed. Check the Mac's date, macOS trust settings, or an intercepting proxy.")
        self.assertEqual(error.category, 'tls')
        self.assertFalse(error.retryable)

    def test_safe_diagnostic(self):
        out = io.BytesIO()
        channel = Channel(input_stream=io.BytesIO(), event_stream=out, isolate_output=False)
        error = ReleaseFailure('download', 'server', 503)
        channel.failure('private token', error=error)
        message = json.loads(out.getvalue())['message']
        self.assertIn('release/download/server/503', message)
        self.assertNotIn('private token', message)

    def test_retry_clears_partial_bytes(self):
        output = io.BytesIO()
        calls = []
        def transfer(url, stream, *args):
            calls.append(url)
            stream.write(b'partial' if len(calls)==1 else b'complete')
            if len(calls)==1:
                raise ReleaseFailure('download','connection')
        with patch.object(windows_release, '_transfer_once', side_effect=transfer), patch.object(windows_release.time,'sleep'):
            windows_release._transfer('fixture', output, 100, 10, ('tag','asset'), retry=True)
        self.assertEqual(output.getvalue(), b'complete')
        self.assertEqual(len(calls),2)

    def test_security_failure_not_retried(self):
        with patch.object(windows_release,'_transfer_once',side_effect=ReleaseFailure('download','tls')) as transfer:
            with self.assertRaises(ReleaseFailure):
                windows_release._transfer('fixture',io.BytesIO(),100,10,('tag','asset'),retry=True)
            self.assertEqual(transfer.call_count,1)

    def test_local_checksum_message(self):
        out = io.BytesIO()
        channel = Channel(input_stream=io.BytesIO(), event_stream=out, isolate_output=False)
        error = ValueError("Local candidate SHA-256 does not match")
        channel.failure(str(error), error=error)
        self.assertIn("checksum verification", json.loads(out.getvalue())["message"])

    def test_retry_after_bounds(self):
        for header, expected in [(None, 2), ("0", 2), ("15", 15), ("31", None), ("invalid", None)]:
            self.assertEqual(windows_release._retry_delay(header), expected)

    def test_retry_after_excessive_stops(self):
        error = ReleaseFailure("download", "server", 503)
        error.retry_delay = None
        with patch.object(windows_release, "_transfer_once", side_effect=error) as transfer:
            with self.assertRaises(ReleaseFailure):
                windows_release._transfer("fixture", io.BytesIO(), 100, 10, ("tag", "asset"), retry=True)
            self.assertEqual(transfer.call_count, 1)

    def test_native_retry_header(self):
        message = "Official IPA download: The server is temporarily unavailable (HTTP 503). Try again later."
        for header, expected in [("15", 15), ("31", None), ("", 2), (None, None)]:
            fields = {"message": message}
            if header is not None:
                fields["retryAfter"] = header
            with patch.object(releases.subprocess, "run", return_value=SimpleNamespace(returncode=1, stderr=json.dumps(fields).encode())):
                with self.assertRaises(ReleaseFailure) as caught:
                    releases.run_helper([], 1, "Official IPA download")
                self.assertEqual(caught.exception.retry_delay, expected)

    def test_proxy_fallback_only_for_transport(self):
        url = "https://github.com/zagstore/zag-store-releases/releases/download/v1/test.ipa"
        for category in ("connection", "tls", "redirect", "server", "rate", "filesystem"):
            with tempfile.TemporaryDirectory() as directory:
                path = Path(directory) / "test.ipa"
                def fail(url, stream, *args, **kwargs):
                    stream.write(b"partial")
                    raise ReleaseFailure("download", category)
                with patch.object(windows_release, "_transfer", side_effect=fail), patch.object(windows_release, "_proxy_transfer", side_effect=lambda url, stream, path: stream.write(b"complete")) as fallback:
                    if category == "connection":
                        windows_release.acquire(url, path)
                        self.assertEqual(path.read_bytes(), b"complete")
                        fallback.assert_called_once()
                    else:
                        with self.assertRaises(ReleaseFailure):
                            windows_release.acquire(url, path)
                        fallback.assert_not_called()

if __name__ == '__main__':
    unittest.main()
