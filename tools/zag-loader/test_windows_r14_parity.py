"""Windows R14 parity, with synthetic storage and mocked Apple transport only."""
import base64
import io
import unittest
from pathlib import Path
from unittest.mock import Mock, patch
import desktop
import ui_protocol

class Storage:
    def __init__(self):
        self.items = {}
    def read(self, item):
        return self.items.get(item)
    def write(self, item, value):
        self.items[item] = value

DEVICE = "00000000-0000-0000-0000-000000000000"
HEADERS = {"X-Apple-I-MD": "AA==", "X-Apple-I-MD-M": "AA==",
           "X-Apple-I-MD-LU": base64.b64encode(DEVICE.encode()).decode(),
           "X-MMe-Device-ID": DEVICE, "X-Apple-I-MD-RINFO": "17106176",
           "X-Apple-I-Client-Time": "2026-12-26T00:00:00Z"}

class RepairTests(unittest.TestCase):
    def setUp(self):
        self.store = Storage()
        self.item = desktop.scope("anisette", "clean-room-windows-parity-v1", "synthetic@example.com")
        self.old = b"existing-synthetic-profile"
        self.new = b"replacement-synthetic-profile"
        self.store.write(self.item, self.old)
        self.channel = ui_protocol.Channel(input_stream=io.BytesIO(), event_stream=io.BytesIO(), isolate_output=False)

    def native(self):
        native = desktop.NativeAnisette("unused", self.store, self.channel.ask)
        native.windows_staged_repair = Mock(return_value=True)
        native.item = self.item
        native.automatic_repair_allowed = True
        def execute(mode, state, stage):
            if mode == "identity":
                self.assertEqual(state, b"")
                return {"identity": {"synthetic": "identity"}}
            if mode == "provision":
                self.assertEqual(state, b"")
                return {"state": base64.b64encode(self.new).decode(), "headers": HEADERS}
            self.assertEqual(mode, "headers")
            return {"headers": HEADERS}
        native._execute = Mock(side_effect=execute)
        return native

    def reject(self, n, *, trace="lookup 200 > init 200"):
        n.state = self.old
        n.restored = True
        response = {"result": "rejected", "apple_code": -29004, "trace": trace}
        # Exercise production branch selection rather than Windows DLL loading.
        with patch.object(n, "_helper_login", return_value=response), \
                patch("windows_anisette.WindowsAnisetteLibrary") as library:
            library.return_value.login.return_value = response
            with self.assertRaises(ui_protocol.AppleFailure) as raised:
                n.apple_auth_session("synthetic@example.com", "synthetic-password", self.channel.ask)
        return raised.exception

    def test_exact_rejection_only_marks(self):
        n = self.native()
        error = self.reject(n)
        self.assertTrue(error.repair_scheduled)
        self.assertEqual(self.store.read(n.windows_rejection_marker(self.old)), b"srp-init:-29004")
        self.assertEqual(self.store.read(self.item), self.old)
        n._execute.assert_not_called()

    def test_repair_stages_then_promotes_only_on_validation(self):
        n = self.native()
        self.reject(n)
        later = self.native()
        later.identity()
        self.assertTrue(later.repair_requested)
        later.headers(True)
        self.assertEqual(later.state, self.new)
        self.assertEqual(self.store.read(self.item), self.old)
        self.assertEqual([c.args[0] for c in later._execute.call_args_list], ["identity", "provision", "headers"])
        later.promote_repaired_profile()
        self.assertEqual(self.store.read(self.item), self.new)
        archive = desktop.scope("windows-adi-staged-archive-v1", self.item, desktop.hashlib.sha256(self.old).hexdigest())
        self.assertEqual(self.store.read(archive), self.old)

    def test_no_retry_after_failed_staged_attempt(self):
        n = self.native()
        self.reject(n)
        later = self.native()
        later.identity()
        later.headers(True)
        self.reject(later)
        self.assertEqual(self.store.read(self.item), self.old)
        again = self.native()
        with self.assertRaises(ValueError):
            again.identity()
        again._execute.assert_not_called()

    def test_other_profile_and_complete_stage_not_marked(self):
        n = self.native()
        self.assertFalse(self.reject(n, trace="lookup 200 > init 200 > complete 200").repair_scheduled)
        self.assertIsNone(self.store.read(n.windows_rejection_marker(self.old)))
        self.reject(n)
        self.store.write(self.item, b"another-profile")
        later = self.native()
        later.identity()
        self.assertFalse(later.repair_requested)
        later.headers(True)
        self.assertEqual(later.state, b"another-profile")

    def test_nonexplicit_operation_never_repairs(self):
        n = self.native()
        self.reject(n)
        later = self.native()
        later.automatic_repair_allowed = False
        later.identity()
        later.headers(True)
        self.assertFalse(later.repair_requested)
        self.assertEqual(later.state, self.old)

    def test_archive_write_failure_preserves_active(self):
        n = self.native()
        self.reject(n)
        later = self.native()
        later.identity()
        later.headers(True)
        with patch.object(self.store, "write", side_effect=ValueError("synthetic failure")):
            with self.assertRaises(ValueError):
                later.promote_repaired_profile()
        self.assertEqual(self.store.read(self.item), self.old)

class VerificationUIContractTests(unittest.TestCase):
    def test_windows_editor_contract(self):
        root = Path(__file__).parent / "windows/app"
        s = (root / "Dialogs.cs").read_text(encoding="utf-8")
        editor = s[s.index("protected (Func<string> Code"):s.index("internal static class Question")]
        for required in ('TimeSpan.FromMilliseconds(300)', 'completed ? "Live" : focused ? "Accent" : "Edge"',
                         'completed ? "Live" : "Ink"', 'background.Opacity = 0.12',
                         'ReferenceEquals(pending, timer)', 'pending?.Stop()',
                         'Closed += (_,_) => CancelCompletion()', 'if (fromInput) ScheduleCompletion()',
                         'bool Ready() => !invalid && CodeEntryModel.Valid(digits)',
                         'if (IsVisible && Ready() && gate.TryEnter())',
                         'CancelCompletion(); invalid = true', 'CancelCompletion(); digits = CodeEntryModel.Empty()'):
            self.assertIn(required, editor)
        self.assertIn('var codeAllowed = message == "Apple verification code: "', s)
        self.assertIn('message == "Apple verification code: " || message.StartsWith("Apple verification options:"',
                      (root / "MainWindow.cs").read_text(encoding="utf-8"))
        self.assertEqual(s.count("= VisibleCodeEntry("), 2)

    def test_clicked_account_and_diagnostics(self):
        s = (Path(__file__).parent / "windows/app/MainWindow.cs").read_text(encoding="utf-8")
        for required in ('AccountAction.SignIn => SignInAsync(false, email)',
                         'AccountAction.CheckAppIds => AppIdsAsync(email)',
                         'AccountAction.ManageCertificates => CertificatesAsync(email)',
                         'sessionEmail = requestedAccount ?? preferences.Active',
                         'automaticSessionAccount = ReusableSession(sessionEmail)',
                         'Content = Label(T("Copy Diagnostics"),13,"Danger",true)',
                         'sealArea.Children.Add(copyDiagnostics)',
                         'copyDiagnostics.Visibility = operationFailed ? Visibility.Visible : Visibility.Collapsed'):
            self.assertIn(required, s)

if __name__ == "__main__":
    unittest.main()
