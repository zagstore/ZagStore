"""Post-verification continuation: desktop.py relay, diagnostics and guidance.

The engine side (single continuation, Retry-After, cancellation) is tested in
AppleAuthCore/zag-isideload/src/auth/continuation.rs."""
import io
import json
import unittest
from unittest.mock import patch

import desktop
import ui_protocol
from ui_protocol import AppleFailure, Channel, CONTINUATION_GUIDANCE


def channel():
    events = io.BytesIO()
    return Channel(input_stream=io.BytesIO(b""), event_stream=events, isolate_output=False), events


def rows(events):
    return [json.loads(line) for line in events.getvalue().splitlines()]


class ContinuationEventTests(unittest.TestCase):
    def relay(self, message, timeline=True):
        ui, events = channel()
        with patch.object(desktop, "TIMELINE_ENABLED", timeline):
            answer = desktop.continuation_event(message, ui.ask)
        return answer, rows(events)

    def test_phases_reach_the_ui_and_the_timeline(self):
        answer, out = self.relay({"event": "auth_continuation", "phase": "scheduled", "status": 503,
                                  "delay": 10, "retry_after": "absent"})
        self.assertIs(answer, True)
        shown = [r for r in out if r["type"] == "auth_continuation"]
        logged = [r for r in out if r["type"] == "auth_timeline"]
        self.assertEqual(shown, [{"type": "auth_continuation", "phase": "scheduled", "status": 503,
                                  "retry_after": "absent", "delay": 10}])
        self.assertEqual(logged[0]["phase"], "reauth_continuation_scheduled")
        self.assertEqual((logged[0]["status"], logged[0]["delay"], logged[0]["retry_after"]), (503, 10, "absent"))
        for message in ({"phase": "resuming"}, {"phase": "declined", "status": 504, "retry_after": "date"},
                        {"phase": "outcome", "outcome": "signed_in", "status": None},
                        {"phase": "outcome", "outcome": "service_unavailable", "status": 503}):
            answer, out = self.relay({"event": "auth_continuation", **message})
            self.assertIs(answer, True)
            self.assertEqual([r["phase"] for r in out if r["type"] == "auth_timeline"],
                             ["reauth_continuation_" + message["phase"]])

    def test_only_known_values_are_accepted(self):
        for bad in ({"phase": "retrying"}, {"phase": "scheduled", "status": 500, "delay": 10, "retry_after": "absent"},
                    {"phase": "scheduled", "status": 503, "delay": 121, "retry_after": "absent"},
                    {"phase": "scheduled", "status": 503, "delay": 0, "retry_after": "absent"},
                    {"phase": "scheduled", "status": 503, "delay": 10, "retry_after": "Wed, 21 Oct"},
                    {"phase": "declined", "status": "503", "retry_after": "seconds"},
                    {"phase": "outcome", "outcome": "user@example.com"},
                    {"phase": "outcome", "outcome": "failed", "status": 200}):
            with self.assertRaises(ValueError, msg=bad):
                self.relay({"event": "auth_continuation", **bad})

    def test_without_the_graphical_channel_it_prints_phases_only(self):
        with patch("sys.stderr", new_callable=io.StringIO) as err:
            self.assertIs(desktop.continuation_event({"phase": "resuming"}, print), True)
        self.assertEqual(err.getvalue(), "Sign-in continuation: resuming\n")

    def test_read_only_inventory_accepts_the_event(self):
        import pathlib
        source = pathlib.Path(desktop.__file__).read_text(encoding="utf-8")
        self.assertIn('"sign_in_trace", "auth_continuation",', source)


class ContinuationGuidanceTests(unittest.TestCase):
    def message(self, hint, stage="Apple sign-in or verification", retry_after=None,
                trace="lookup 200 > srp-init 200 > srp-complete 200 > code-submission 200 > reauth-srp-init 503 (text/html, 190 B)"):
        ui, events = channel()
        ui.apple_failure(AppleFailure(stage, None, hint, trace, retry_after))
        # Windows adds a line of request steps after the guidance.
        return rows(events)[-1]["message"].split("\n")[0]

    def test_continuation_failure_says_the_code_was_accepted_and_nothing_more(self):
        text = self.message(CONTINUATION_GUIDANCE)
        self.assertEqual(text, CONTINUATION_GUIDANCE)
        self.assertNotIn("Check your account", text)
        self.assertNotIn("will not", text.lower())

    def test_apple_requested_wait_is_kept(self):
        self.assertEqual(self.message(CONTINUATION_GUIDANCE, retry_after="600"),
                         CONTINUATION_GUIDANCE + " Apple asked to wait 10 minutes before trying again.")

    def test_other_failures_are_unchanged(self):
        hint = "The server is temporarily unavailable. Try again later."
        text = self.message(hint, trace="lookup 200 > srp-init 503 (text/html, 190 B)")
        self.assertEqual(text, ui_protocol.APPLE_GUIDANCE["Apple sign-in or verification"] + " " + hint)

    def test_engine_guidance_matches_the_catalogue_key(self):
        import pathlib
        root = pathlib.Path(__file__).resolve().parents[2]
        engine = (root / "AppleAuthCore/zag-isideload/src/lib.rs").read_text(encoding="utf-8")
        self.assertIn(json.dumps(CONTINUATION_GUIDANCE), engine)
        for catalogue in (pathlib.Path(__file__).parent / "Localizations").glob("*.lproj/Localizable.strings"):
            text = catalogue.read_text(encoding="utf-8")
            self.assertIn(json.dumps(CONTINUATION_GUIDANCE) + " = ", text, catalogue.parent.name)
            self.assertIn('"Verification accepted. Finishing sign-in…" = ', text, catalogue.parent.name)


if __name__ == "__main__":
    unittest.main()
