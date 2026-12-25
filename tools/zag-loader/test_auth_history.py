"""Developer-access retry events and the bounded, sanitised local history."""
import io
import json
import os
import stat
import tempfile
import unittest
from unittest.mock import Mock, patch

import auth_history
import desktop
import renewal
import ui_protocol
from ui_protocol import Channel

SECRETS = ("hunter2", "123456", "TOKEN-SECRET", "OTP-SECRET", "jane@example.com")


def channel(replies=()):
    wire = b"".join((json.dumps({"value": r}) + "\n").encode() for r in replies)
    events = io.BytesIO()
    return Channel(input_stream=io.BytesIO(wire), event_stream=events, isolate_output=False), events


def sent(events, kind):
    return [row for row in map(json.loads, events.getvalue().splitlines()) if row["type"] == kind]


class HistoryFile:
    def __enter__(self):
        self.directory = tempfile.TemporaryDirectory()
        self.path = os.path.join(self.directory.name, "Diagnostics", auth_history.FILE_NAME)
        self.patch = patch.dict(os.environ, {"ZAG_AUTH_HISTORY": self.path})
        self.patch.start()
        return self

    def __exit__(self, *_):
        self.patch.stop()
        self.directory.cleanup()

    def rows(self):
        if not os.path.exists(self.path):
            return []
        with open(self.path, encoding="utf-8") as handle:
            return [json.loads(line) for line in handle.read().splitlines()]


class ServiceRetryEventTests(unittest.TestCase):
    def test_retry_is_recorded_shown_and_answered(self):
        ui, events = channel()
        with HistoryFile() as history:
            for message in (
                {"phase": "scheduled", "operation": "list-teams", "status": 503, "delay": 10, "retry_after": "absent"},
                {"phase": "waiting", "operation": "list-teams", "remaining": 9},
                {"phase": "resuming", "operation": "list-teams"},
                {"phase": "outcome", "operation": "list-teams", "outcome": "succeeded", "status": None},
            ):
                self.assertIs(desktop.service_retry_event(dict(message, event="service_retry"), ui.ask), True)
            shown = sent(events, "service_retry")
            self.assertEqual([row["phase"] for row in shown], ["scheduled", "resuming", "outcome"], "waiting is not shown")
            self.assertEqual(shown[0], {"type": "service_retry", "phase": "scheduled", "operation": "list-teams",
                                        "status": 503, "retry_after": "absent", "delay": 10})
            phases = [row["phase"] for row in sent(events, "auth_timeline")]
            self.assertEqual(phases, ["developer_retry_scheduled", "developer_retry_resuming", "developer_retry_outcome"])
            self.assertEqual([row["phase"] for row in history.rows()], phases, "the history keeps the same events")

    def test_invalid_retry_events_are_refused(self):
        ui, _ = channel()
        for message in (
            {"phase": "scheduled", "operation": "list-teams", "status": 500, "delay": 10, "retry_after": "absent"},
            {"phase": "scheduled", "operation": "list-teams", "status": 503, "delay": 121, "retry_after": "absent"},
            {"phase": "scheduled", "operation": "submitCSR", "status": 503, "delay": 10, "retry_after": "absent"},
            {"phase": "scheduled", "operation": "list-teams", "status": 503, "delay": 10, "retry_after": "soon"},
            {"phase": "outcome", "operation": "apptokens", "outcome": "retried", "status": None},
            {"phase": "outcome", "operation": "apptokens", "outcome": "failed", "status": 401},
            {"phase": "waiting", "operation": "apptokens", "remaining": 120},
            {"phase": "restart", "operation": "apptokens"},
        ):
            with self.subTest(message=message), self.assertRaises(ValueError):
                desktop.service_retry_event(dict(message, event="service_retry"), ui.ask)

    def test_read_only_inventory_and_renewal_accept_retry_events(self):
        store = Mock()
        store.read_session.return_value = None
        ui, _ = channel()
        inventory = desktop.AppIDInventory(store, "openssl", lambda _: "ABCDE12345", ui.ask, "native")
        message = {"event": "service_retry", "phase": "resuming", "operation": "list-teams"}
        self.assertIs(inventory.handle(message), True)
        refresh = renewal.Portal.__new__(renewal.Portal)
        refresh.receipt = {}
        self.assertIs(refresh.handle(dict(message)), True)

    def test_trace_keeps_only_operations_status_and_allowlisted_metadata(self):
        self.assertEqual(ui_protocol.sanitized_trace(
            "lookup 200 (text/x-xml-plist, 30482 B, http/1.1, 858 ms, skew -1s) > secret 200 (private) > "
            "developer-services 503 (text/html, retry-after 30, 0 B, TOKEN, h2, 41 ms) > apptokens 200 hunter2"),
            "lookup 200 (text/x-xml-plist, 30482 B, http/1.1, 858 ms, skew -1s) > "
            "developer-services 503 (text/html, retry-after 30, 0 B, h2, 41 ms)")
        self.assertEqual(ui_protocol.sanitized_trace(
            "start-provisioning 200 (text/xml, 412 B, new, http/1.1, tx 1, 88 ms)"),
            "start-provisioning 200 (text/xml, 412 B, new, http/1.1, tx 1, 88 ms)", "the Windows ADI transport format")
        for bad in (None, 5, "", "secret 200", "TOKEN-SECRET", "lookup 200 (\n)"):
            self.assertIsNone(ui_protocol.sanitized_trace(bad))

    def test_repeated_failure_shows_developer_access_guidance(self):
        ui, events = channel()
        ui.apple_failure(ui_protocol.AppleFailure(
            "Apple developer session", None, "The server is temporarily unavailable. Try again later.",
            "apptokens 200 (text/xml, 9 B) > developer-services 503 (text/html, 0 B) > developer-services 503 (text/html, 0 B)"))
        message = sent(events, "error")[0]["message"]
        self.assertIn(ui_protocol.platform_wording("Developer access failed. Sign in again and check your Personal Team."), message)
        self.assertIn("The server is temporarily unavailable. Try again later.", message)


class HistoryTests(unittest.TestCase):
    def event(self, phase="apple_signed_in", **facts):
        return dict({"type": "auth_timeline", "phase": phase, "t": 5}, **facts)

    def test_nothing_is_written_unless_the_desktop_app_names_the_file(self):
        with patch.dict(os.environ, {}, clear=False):
            os.environ.pop("ZAG_AUTH_HISTORY", None)
            self.assertFalse(auth_history.record(self.event()))
        for value in ("relative/auth-history.jsonl", "/tmp/other-name.jsonl"):
            with patch.dict(os.environ, {"ZAG_AUTH_HISTORY": value}):
                self.assertIsNone(auth_history.path())

    def test_history_survives_restarts_is_private_and_bounded(self):
        with HistoryFile() as history:
            self.assertTrue(auth_history.record(self.event(status=503), now=0))
            # A later run (new process): appended, earlier lines kept.
            with patch.object(auth_history, "RUN", "feedbeef"):
                self.assertTrue(auth_history.record(self.event("developer_retry_outcome", outcome="succeeded"), now=60))
            rows = history.rows()
            self.assertEqual([row["at"] for row in rows], ["1970-01-01T00:00:00Z", "1970-01-01T00:01:00Z"])
            self.assertEqual(rows[1]["run"], "feedbeef")
            if os.name != "nt":
                self.assertEqual(stat.S_IMODE(os.stat(history.path).st_mode), 0o600)
                self.assertEqual(stat.S_IMODE(os.stat(os.path.dirname(history.path)).st_mode), 0o700)
            for index in range(auth_history.MAX_EVENTS + 25):
                auth_history.record(self.event(requests=index))
            rows = history.rows()
            self.assertEqual(len(rows), auth_history.MAX_EVENTS)
            self.assertEqual(rows[-1]["requests"], auth_history.MAX_EVENTS + 24, "the newest are kept")
            with patch.object(auth_history, "MAX_BYTES", 2048):
                auth_history.record(self.event())
            self.assertLessEqual(os.path.getsize(history.path), 2048)
            self.assertEqual([name for name in os.listdir(os.path.dirname(history.path)) if name.startswith(".")], [],
                             "no temporary files left behind")

    def test_damaged_or_foreign_lines_are_dropped(self):
        with HistoryFile() as history:
            os.makedirs(os.path.dirname(history.path))
            with open(history.path, "w", encoding="utf-8") as handle:
                handle.write('not json\n{"type":"error","message":"x"}\n[1]\n' + json.dumps(self.event()) + "\n")
            self.assertTrue(auth_history.record(self.event("apple_rejected", code=-20101)))
            self.assertEqual([row["phase"] for row in history.rows()], ["apple_signed_in", "apple_rejected"])
            self.assertFalse(auth_history.record({"type": "error", "message": "x"}), "only timeline events")

    def test_a_storage_failure_never_breaks_sign_in(self):
        with HistoryFile():
            with patch.object(auth_history.tempfile, "mkstemp", side_effect=OSError("disk full")):
                self.assertFalse(auth_history.record(self.event()))

    def test_secrets_never_reach_the_history(self):
        ui, events = channel()
        with HistoryFile() as history:
            # Unknown or free-form fields are refused before anything is written.
            for facts in ({"password": "hunter2"}, {"code": "123456"}, {"token": "TOKEN-SECRET"},
                          {"state": "OTP-SECRET"}, {"operation": "jane@example.com"}, {"stage": "TOKEN-SECRET"}):
                with self.subTest(facts=facts), self.assertRaises(ValueError):
                    desktop.auth_timeline(ui.ask, "apple_rejected", **facts)
            # Free text that is allowed is redacted first.
            desktop.auth_timeline(ui.ask, "apple_status", code=-20101,
                                  message="Contact jane@example.com or call 123456789 at https://apple.example/x")
            desktop.auth_timeline(ui.ask, "apple_rejected", code=-20101, stage="Apple developer session",
                                  trace="apptokens 200 (text/xml, 9 B) > developer-services 503 (text/html, 0 B) TOKEN-SECRET")
            with open(history.path, encoding="utf-8") as handle:
                text = handle.read()
            for secret in SECRETS:
                self.assertNotIn(secret, text)
            self.assertIn('"stage":"Apple developer session"', text)
            # The malformed step carrying extra text is dropped whole; the valid one is kept.
            self.assertIn('"trace":"apptokens 200 (text/xml, 9 B)"', text)


if __name__ == "__main__":
    unittest.main()
