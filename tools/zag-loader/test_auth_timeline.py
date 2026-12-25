"""Sanitised authentication timeline (Windows and macOS): order, content and limits."""
import base64
import io
import json
import unittest
from unittest.mock import Mock, patch

import desktop
from ui_protocol import Channel

SECRETS = ("OTP-SECRET", "MACHINE-SECRET", "STATE-SECRET", "hunter2")
DEVICE = "0A1B2C3D-4E5F-6071-8293-A4B5C6D7E8F9"
HEADERS = {
    "X-Apple-I-MD": base64.b64encode(b"OTP-SECRET").decode(),
    "X-Apple-I-MD-M": base64.b64encode(b"MACHINE-SECRET").decode(),
    "X-Mme-Device-Id": DEVICE,
    "X-Apple-I-MD-LU": base64.b64encode(DEVICE.encode()).decode(),
    "X-Apple-I-MD-RINFO": "17106176",
    "X-Apple-I-Client-Time": "2026-12-23T18:00:00Z",
}
TRACE = "lookup 200 (text/xml, 30 B, new, http/1.1, tx 1, 12 ms) > start-provisioning 200 (text/xml, 9 B, new, http/1.1, tx 1, 30 ms)"


def channel(replies=()):
    wire = b"".join((json.dumps({"value": r}) + "\n").encode() for r in replies)
    events = io.BytesIO()
    return Channel(input_stream=io.BytesIO(wire), event_stream=events, isolate_output=False), events


def timeline(events):
    rows = [json.loads(line) for line in events.getvalue().splitlines()]
    return [row for row in rows if row["type"] == "auth_timeline"]


class AuthTimelineTests(unittest.TestCase):
    def native(self, approve, state=None, result=None):
        store = Mock()
        saved = {}
        store.read.side_effect = lambda item: saved.get(item, state)
        store.write.side_effect = lambda item, value: saved.__setitem__(item, value)
        native = desktop.NativeAnisette("helper", store, approve)
        native.item = desktop.scope("anisette", "clean-room-windows-parity-v1", "test@example.com")
        native._execute = Mock(return_value=result)
        return native, store

    def test_timeline_can_be_disabled(self):
        ui, events = channel(["ANISETTE"])
        result = {"headers": HEADERS, "state": base64.b64encode(b"STATE-SECRET").decode(), "trace": TRACE}
        with patch.multiple(desktop, TIMELINE_ENABLED=False, ADI_DIAGNOSTICS=False):
            native, store = self.native(ui.ask, result=result)
            native.headers(True)
        self.assertEqual(timeline(events), [])
        self.assertEqual(store.read.call_count, 1)

    def test_macos_timeline_adds_no_adi_store_access(self):
        # macOS records the timeline too, but never reads or writes the Windows
        # ADI provenance record or reads the saved profile back.
        ui, events = channel(["ANISETTE"])
        result = {"headers": HEADERS, "state": base64.b64encode(b"STATE-SECRET").decode(), "trace": TRACE}
        with patch.multiple(desktop, TIMELINE_ENABLED=True, ADI_DIAGNOSTICS=False):
            native, store = self.native(ui.ask, result=result)
            native.headers(True)
        self.assertTrue(timeline(events))
        self.assertEqual(store.read.call_count, 1, "no extra readback")
        self.assertEqual(store.write.call_count, 1, "the profile only, no provenance record")
        for secret in SECRETS:
            self.assertNotIn(secret, events.getvalue().decode())

    def test_fresh_provisioning_is_ordered_timestamped_and_secret_free(self):
        ui, events = channel(["ANISETTE"])
        result = {"headers": HEADERS, "state": base64.b64encode(b"STATE-SECRET").decode(), "trace": TRACE}
        with patch.multiple(desktop, TIMELINE_ENABLED=True, ADI_DIAGNOSTICS=True):
            native, _ = self.native(ui.ask, result=result)
            self.assertEqual(native.headers(True), HEADERS)
        rows = timeline(events)
        self.assertEqual([r["phase"] for r in rows], [
            "adi_preflight", "adi_state", "adi_consent_requested", "adi_consent_accepted",
            "adi_provision_started", "adi_provision_succeeded", "adi_state_saved", "adi_provenance_saved", "anisette_returned"])
        self.assertEqual(rows[1]["state"], "missing")
        self.assertEqual(rows[5]["trace"], TRACE)
        self.assertIs(rows[6]["saved"], True)
        self.assertIs(rows[7]["saved"], True)
        self.assertIs(rows[8]["complete"], True)
        times = [r["t"] for r in rows]
        self.assertEqual(times, sorted(times))
        self.assertTrue(all(type(t) is int and t >= 0 for t in times))
        wire = events.getvalue().decode()
        for secret in SECRETS + (HEADERS["X-Apple-I-MD"], DEVICE):
            self.assertNotIn(secret, wire)

    def test_declined_dialog_and_failed_provisioning_are_recorded(self):
        ui, events = channel([])  # the dialog is cancelled
        with patch.multiple(desktop, TIMELINE_ENABLED=True, ADI_DIAGNOSTICS=True):
            native, _ = self.native(ui.ask)
            with self.assertRaises(Exception):
                native.headers(True)
        self.assertEqual(timeline(events)[-1]["phase"], "adi_consent_declined")
        ui, events = channel(["ANISETTE"])
        with patch.multiple(desktop, TIMELINE_ENABLED=True, ADI_DIAGNOSTICS=True):
            native, store = self.native(ui.ask, result={"status": -45061, "requests": 3, "trace": TRACE})
            with self.assertRaisesRegex(ValueError, "status -45061 after 3"):
                native.headers(True)
        failed = timeline(events)[-1]
        self.assertEqual((failed["phase"], failed["status"], failed["requests"], failed["trace"]),
                         ("adi_provision_failed", -45061, 3, TRACE))
        store.write.assert_not_called()

    def test_saved_profile_skips_the_dialog_and_reports_incomplete_headers(self):
        ui, events = channel([])
        with patch.multiple(desktop, TIMELINE_ENABLED=True, ADI_DIAGNOSTICS=True):
            native, _ = self.native(ui.ask, state=b"STATE-SECRET", result={"headers": {"X-Apple-I-MD": "x"}})
            native.headers(True)
        rows = timeline(events)
        self.assertEqual([r["phase"] for r in rows], ["adi_preflight", "adi_state", "anisette_returned"])
        self.assertEqual(rows[1]["state"], "found")
        self.assertIs(rows[2]["complete"], False)

    def test_only_allowlisted_values_leave_the_process(self):
        ui, _ = channel()
        with patch.multiple(desktop, TIMELINE_ENABLED=True, ADI_DIAGNOSTICS=True):
            for phase, facts in (("not_a_phase", {}), ("apple_rejected", {"password": "x"}),
                                 ("adi_state", {"state": "SECRET"}), ("apple_rejected", {"code": "-29004"}),
                                 ("adi_state_saved", {"saved": 1})):
                with self.subTest(phase=phase, facts=facts), self.assertRaises(ValueError):
                    desktop.auth_timeline(ui.ask, phase, **facts)
            ui, events = channel()
            desktop.auth_timeline(ui.ask, "apple_rejected", code=-29004, trace="srp-init 200\r\nX-Apple-I-MD: OTP")
        self.assertEqual(timeline(events), [{"type": "auth_timeline", "phase": "apple_rejected",
                                             "t": timeline(events)[0]["t"], "code": -29004}],
                         "an unsafe trace is dropped, never forwarded")

    def test_header_shape_checks_structure_only(self):
        self.assertTrue(desktop.anisette_header_shape(HEADERS))
        for name, value in (("X-Apple-I-MD", "not base64!"), ("X-Mme-Device-Id", "lowercase-not-uuid"),
                            ("X-Apple-I-MD-LU", "AAAA"), ("X-Apple-I-MD-RINFO", "abc"),
                            ("X-Apple-I-Client-Time", "2026-12-23 18:00")):
            with self.subTest(name=name):
                self.assertFalse(desktop.anisette_header_shape(dict(HEADERS, **{name: value})))
        self.assertTrue(desktop.anisette_header_shape({k.lower(): v for k, v in HEADERS.items()}))

    def test_apple_message_is_sanitised_and_redacted(self):
        text = "Your account information was entered incorrectly.\u0007 Contact a@b.example or https://x.example/y, +1 (555) 010-9999"
        clean = desktop.sanitized_apple_message(text)
        self.assertTrue(clean.startswith("Your account information was entered incorrectly."))
        for leaked in ("a@b", "https", "555", "\u0007"):
            self.assertNotIn(leaked, clean)
        self.assertLessEqual(len(desktop.sanitized_apple_message("x" * 1000)), 300)
        self.assertIsNone(desktop.sanitized_apple_message(" \n "))
        self.assertIsNone(desktop.sanitized_apple_message(42))
        self.assertIn("-20970", desktop.sanitized_apple_message("code -20970"), "short codes are kept")

    def test_field_shape_keeps_names_and_types_only(self):
        self.assertEqual(desktop.field_shape([["ec", "integer"], ["em", "string"], ["?", "dict"]]), "ec:integer em:string ?:dict")
        self.assertEqual(desktop.field_shape([]), "none")
        for bad in ([["ec", "secret-type"]], [["bad key", "string"]], [["ec"]], "ec:integer", [["x", "string"]] * 33):
            self.assertIsNone(desktop.field_shape(bad))

    def test_apple_status_and_account_shape_reach_the_timeline(self):
        ui, events = channel()
        with patch.multiple(desktop, TIMELINE_ENABLED=True, ADI_DIAGNOSTICS=True):
            desktop.auth_timeline(ui.ask, "apple_status", code=-20970, operation="srp-init",
                                  message="Your account information was entered incorrectly. Ask user@example.com",
                                  status_fields="ec:integer em:string", response_fields="Status:dict", srp_fields=0)
            desktop.auth_timeline(ui.ask, "apple_account_shape", trimmed=False, uppercase=True, inner_space=False, ascii=True)
            for facts in ({"operation": "SRP INIT"}, {"status_fields": "ec=1"}, {"srp_fields": "0"}, {"uppercase": 1}):
                with self.subTest(facts=facts), self.assertRaises(ValueError):
                    desktop.auth_timeline(ui.ask, "apple_status", **facts)
        rows = timeline(events)
        self.assertEqual(rows[0]["message"], "Your account information was entered incorrectly. Ask [redacted]")
        self.assertEqual((rows[0]["operation"], rows[0]["srp_fields"]), ("srp-init", 0))
        self.assertIs(rows[1]["uppercase"], True)
        self.assertNotIn("user@example.com", events.getvalue().decode())


if __name__ == "__main__":
    unittest.main()
