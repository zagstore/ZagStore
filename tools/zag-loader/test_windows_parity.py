"""Offline Windows GUI contracts and original signer recovery."""
import base64
import hashlib
import io
import json
from pathlib import Path
import tempfile
import time
import unittest
from unittest.mock import Mock, patch
import uuid

import desktop
import handoff
import ui_protocol as ui
import windows_anisette as adi


class WindowsParity(unittest.TestCase):
    def test_identity_is_a_single_profile(self):
        self.assertEqual(adi.AAUTH_DEVICE_MAC, 2)
        swift = Path(__file__).with_name("DesktopAnisette.swift").read_text(encoding="utf-8")
        for value in adi.IDENTITY.values():
            self.assertIn(value, swift)

    def test_auth_diagnostics_project_only_requests(self):
        output = io.BytesIO()
        with patch("sys.platform", "win32"):
            ui.Channel(event_stream=output, isolate_output=False).apple_failure(
                ui.AppleFailure("Apple developer session", -80046, "private",
                                "lookup 200 (private) > secret 200 > apptokens 200"))
        message = json.loads(output.getvalue())["message"]
        self.assertIn("application token", message)
        self.assertIn("apptokens 200", message)
        self.assertNotIn("private", message)
        self.assertNotIn("secret", message)

    def test_choice_protocol(self):
        source = (Path(__file__).parent / "windows/app/MainWindow.cs").read_text(encoding="utf-8")
        for prompt in ("Apple existing certificate options: ", "Apple pending certificate recovery: ",
                       "Apple pending certificate retry: ", "Apple development certificate choice: ",
                       "Apple development certificate recovery: ", "Apple certificate replacement:",
                       "Existing development certificate (.p12): ", "Apple ID session: ",
                       "Apple ID credentials: ", "Apple ID session credentials: ", "Apple verification options:",
                       "Select your Personal Team by number, or Enter to cancel:", "Select Personal Team by number:",
                       "Choose a Personal Team by number:"):
            self.assertIn(prompt, source)
        self.assertIn('\"revoke:\" + fields[0]', source)
        self.assertIn("MessageBoxResult.No", (Path(__file__).parent / "windows/app/Dialogs.cs").read_text(encoding="utf-8"))

    def test_import_or_cancel_before_issuance(self):
        for value in ("import", "stop", "0"):
            store = Mock()
            store.read.return_value = None
            channel = ui.Channel(input_stream=io.BytesIO(json.dumps({"value": value}).encode()+b"\n"),
                                 event_stream=io.BytesIO(), isolate_output=False)
            identity = desktop.Identity(store, "owner", "ABCDEFGHIJ", None, channel.ask)
            identity.existing = Mock(return_value=None)
            identity.import_existing = Mock(return_value={"index": 0})
            with patch.object(desktop.os, "name", "nt"):
                if value == "import":
                    self.assertEqual(identity.select(["leaf"], allow_replacement=True), {"index": 0})
                else:
                    with self.assertRaises(ValueError):
                        identity.select(["leaf"], allow_replacement=True)
                    identity.import_existing.assert_not_called()
            store.write.assert_not_called()

    def test_transfer_binding(self):
        team, udid = "ABCDEFGHIJ", "a"*40
        device = Mock(target_transport="usb")
        device.usb_device.return_value = ("target", udid)
        request = dict(protocolVersion=1, udid=udid, bundle="app.zagstore.ios."+team, team=team,
                       nonce=str(uuid.uuid4()), recipient=base64.b64encode(bytes(32)).decode(),
                       expires=time.time()+300, keyScope=desktop.scope("signing-key","owner",team),
                       certificate=base64.b64encode(b"leaf").decode())
        with tempfile.TemporaryDirectory() as folder:
            def check(**changes):
                raw = json.dumps(dict(request, **changes)).encode()
                device.copy_from_app.side_effect = lambda *args: args[-1].write_bytes(raw)
                return handoff.verified_transfer_leaf(device,"target",udid,team,"owner",
                    hashlib.sha256(raw).hexdigest()[:24],Path(folder))
            self.assertEqual(check(), hashlib.sha256(b"leaf").hexdigest())
            for changes in (dict(team="OTHER"), dict(udid="b"*40), dict(bundle="other"),
                            dict(expires=0), dict(keyScope="0"*64), dict(recipient="")):
                with self.assertRaises(ValueError):
                    check(**changes)
            device.target_transport = "network"
            with self.assertRaises(ValueError):
                check()
            self.assertEqual(list(Path(folder).iterdir()), [])
