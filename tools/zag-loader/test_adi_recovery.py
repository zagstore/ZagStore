"""Windows authentication device recovery: archive, verify, then set aside."""
import json
import unittest

import adi_recovery as recovery
import desktop

EMAIL = "User@Example.com"
OTHER = "other@example.com"
NOW = 1_800_000_000


class Store:
    """In-memory credential store with optional failure injection."""
    def __init__(self):
        self.items, self.sessions = {}, {}
        self.fail_write = None      # item scope whose write raises
        self.corrupt_write = None   # item scope whose stored copy differs
        self.fail_delete = False

    def read(self, item):
        return self.items.get(item)

    def write(self, item, value):
        if item == self.fail_write:
            raise OSError("disk full")
        self.items[item] = b"corrupt" if item == self.corrupt_write else value

    def delete(self, item):
        if self.fail_delete:
            raise OSError("locked")
        self.items.pop(item, None)

    def read_session(self, item):
        return self.sessions.get(item)


def seeded():
    store = Store()
    store.items[recovery.active_item(EMAIL)] = b"ORIGINAL-PROFILE"
    store.items[recovery.active_item(OTHER)] = b"OTHER-PROFILE"
    store.items[desktop.scope("unrelated-signing-key")] = b"KEY"
    store.sessions[desktop.session_scope(EMAIL)] = b"SESSION"
    store.sessions[desktop.session_scope(OTHER)] = b"OTHER-SESSION"
    return store


def archives(store, email=EMAIL):
    raw = store.read(recovery.index_item(email))
    return [] if raw is None else json.loads(raw)


class AdiRecoveryTests(unittest.TestCase):
    def test_success_archives_verifies_and_sets_aside_only_this_account(self):
        store = seeded()
        before = dict(store.items)
        self.assertEqual(recovery.recover(store, EMAIL, now=NOW), {"recovered": True, "archives": 1})
        self.assertIsNone(store.read(recovery.active_item(EMAIL)), "next sign-in provisions a new device")
        [entry] = archives(store)
        self.assertEqual(store.read(recovery.archive_item(EMAIL, entry["id"])), b"ORIGINAL-PROFILE")
        changed = {k for k in set(before) | set(store.items) if before.get(k) != store.items.get(k)}
        self.assertEqual(changed, {recovery.active_item(EMAIL), recovery.index_item(EMAIL),
                                   recovery.archive_item(EMAIL, entry["id"])})
        self.assertEqual(store.read(recovery.active_item(OTHER)), b"OTHER-PROFILE")
        self.assertEqual(store.sessions, seeded().sessions, "no session is touched")

    def test_account_scope_is_case_insensitive_like_sign_in(self):
        self.assertEqual(recovery.active_item(EMAIL), desktop.scope("anisette", "clean-room-windows-parity-v1", EMAIL.casefold()))
        store = seeded()
        recovery.recover(store, EMAIL.lower(), now=NOW)
        self.assertIsNone(store.read(recovery.active_item(EMAIL)))

    def test_failed_or_unverifiable_backup_changes_nothing_active(self):
        for failure in ("fail_write", "corrupt_write"):
            with self.subTest(failure=failure):
                store = seeded()
                archive = recovery.archive_item(EMAIL, f"{NOW}-" + __import__("hashlib").sha256(b"ORIGINAL-PROFILE").hexdigest()[:16])
                setattr(store, failure, archive)
                with self.assertRaisesRegex(ValueError, "could not be archived. Nothing was changed"):
                    recovery.recover(store, EMAIL, now=NOW)
                self.assertEqual(store.read(recovery.active_item(EMAIL)), b"ORIGINAL-PROFILE")
                self.assertEqual(archives(store), [])

    def test_interrupted_before_index_keeps_profile_and_a_rerun_completes(self):
        store = seeded()
        store.fail_write = recovery.index_item(EMAIL)
        with self.assertRaises(ValueError):
            recovery.recover(store, EMAIL, now=NOW)
        self.assertEqual(store.read(recovery.active_item(EMAIL)), b"ORIGINAL-PROFILE")
        store.fail_write = None
        self.assertEqual(recovery.recover(store, EMAIL, now=NOW + 5)["recovered"], True)
        self.assertEqual(len(archives(store)), 1)

    def test_interrupted_before_removal_finishes_without_a_second_archive(self):
        store = seeded()
        store.fail_delete = True
        with self.assertRaisesRegex(ValueError, "nothing was lost"):
            recovery.recover(store, EMAIL, now=NOW)
        self.assertEqual(store.read(recovery.active_item(EMAIL)), b"ORIGINAL-PROFILE")
        self.assertEqual(len(archives(store)), 1)
        store.fail_delete = False
        self.assertEqual(recovery.recover(store, EMAIL, now=NOW + 60), {"recovered": True, "archives": 1})
        self.assertIsNone(store.read(recovery.active_item(EMAIL)))

    def test_repeated_recovery_is_refused_within_a_day_and_capped(self):
        store = seeded()
        recovery.recover(store, EMAIL, now=NOW)
        store.items[recovery.active_item(EMAIL)] = b"FRESH-PROFILE"   # the next sign-in provisioned
        self.assertEqual(recovery.recover(store, EMAIL, now=NOW + 3600), {"recovered": False, "reason": "recent"})
        self.assertEqual(store.read(recovery.active_item(EMAIL)), b"FRESH-PROFILE", "refusal changes nothing")
        for day in range(1, 5):
            store.items[recovery.active_item(EMAIL)] = f"PROFILE-{day}".encode()
            self.assertTrue(recovery.recover(store, EMAIL, now=NOW + day * 86_400 + 1)["recovered"])
        store.items[recovery.active_item(EMAIL)] = b"PROFILE-6"
        self.assertEqual(recovery.recover(store, EMAIL, now=NOW + 9 * 86_400), {"recovered": False, "reason": "limit"})
        self.assertEqual(len(archives(store)), recovery.ARCHIVE_LIMIT)

    def test_without_a_profile_nothing_happens(self):
        store = seeded()
        before = dict(store.items)
        self.assertEqual(recovery.recover(store, "new@example.com", now=NOW), {"recovered": False, "reason": "no_profile"})
        self.assertEqual(store.items, before)

    def test_invalid_input_and_index_are_refused(self):
        for email in ("", " user@example.com", "no-at-sign", "ü@example.com"):
            with self.subTest(email=email), self.assertRaises(ValueError):
                recovery.recover(seeded(), email, now=NOW)
        store = seeded()
        store.items[recovery.index_item(EMAIL)] = b'[{"id":"../x","created":1,"sha256":"00"}]'
        with self.assertRaisesRegex(ValueError, "Invalid ADI archive index"):
            recovery.recover(store, EMAIL, now=NOW)
        self.assertEqual(store.read(recovery.active_item(EMAIL)), b"ORIGINAL-PROFILE")


@unittest.skipUnless(__import__("os").name == "nt", "requires Windows DPAPI")
class WindowsStoreRecoveryTests(unittest.TestCase):
    """The same flow against the real encrypted store in a temporary folder."""
    def test_real_store_archives_and_sets_aside_only_this_account(self):
        import tempfile
        from pathlib import Path
        from windows_credentials import WindowsCredentials
        with tempfile.TemporaryDirectory() as folder:
            store = WindowsCredentials(Path(folder))
            store.write(recovery.active_item(EMAIL), b"ORIGINAL-PROFILE")
            store.write(recovery.active_item(OTHER), b"OTHER-PROFILE")
            store.write_session(desktop.session_scope(EMAIL), b"SESSION")
            self.assertEqual(recovery.recover(store, EMAIL, now=NOW), {"recovered": True, "archives": 1})
            fresh = WindowsCredentials(Path(folder))
            self.assertIsNone(fresh.read(recovery.active_item(EMAIL)))
            [entry] = json.loads(fresh.read(recovery.index_item(EMAIL)))
            self.assertEqual(fresh.read(recovery.archive_item(EMAIL, entry["id"])), b"ORIGINAL-PROFILE")
            self.assertEqual(fresh.read(recovery.active_item(OTHER)), b"OTHER-PROFILE")
            self.assertEqual(fresh.read_session(desktop.session_scope(EMAIL)), b"SESSION")
            self.assertEqual(recovery.recover(fresh, EMAIL, now=NOW + 1), {"recovered": False, "reason": "no_profile"})


class RecoveryOfferTests(unittest.TestCase):
    """The engine only signals that recovery may be offered; it never starts it."""
    def portal(self, restored):
        import io
        from ui_protocol import Channel
        events = io.BytesIO()
        channel = Channel(input_stream=io.BytesIO(), event_stream=events, isolate_output=False)
        portal = desktop.AppIDInventory.__new__(desktop.AppIDInventory)
        portal.approve = channel.ask
        portal.native = desktop.NativeAnisette("helper", Store(), channel.ask)
        portal.native.restored = restored
        return portal, events

    def failure(self, restored, code, stage="Apple sign-in or verification", nt=True, hint=None):
        from unittest.mock import patch
        portal, events = self.portal(restored)
        with patch.object(desktop.os, "name", "nt" if nt else "posix"), patch.object(desktop, "TIMELINE_ENABLED", nt):
            with self.assertRaises(Exception):
                portal.handle({"event": "failure", "stage": stage, "code": code, "network_hint": hint})
        return events.getvalue()

    def offers(self, restored, code, stage="Apple sign-in or verification", nt=True, hint=None):
        return b"adi_recovery_available" in self.failure(restored, code, stage, nt, hint)

    def test_offered_only_for_minus_29004_with_a_saved_profile_on_windows(self):
        self.assertTrue(self.offers(True, -29004))
        self.assertFalse(self.offers(False, -29004), "a profile provisioned in this attempt")
        self.assertFalse(self.offers(True, -20970))
        self.assertFalse(self.offers(True, -29004, stage="Apple developer session"))
        self.assertFalse(self.offers(True, -29004, nt=False), "macOS protocol unchanged")

    def timeline(self, restored, code=-29004, nt=True):
        from unittest.mock import patch
        portal, events = self.portal(restored)
        with patch.object(desktop.os, "name", "nt" if nt else "posix"), patch.object(desktop, "TIMELINE_ENABLED", nt):
            with self.assertRaises(Exception):
                portal.handle({"event": "failure", "stage": "Apple sign-in or verification", "code": code})
        lines = [json.loads(line) for line in events.getvalue().splitlines() if line.strip()]
        return [e for e in lines if e.get("phase") == "recovery_eligibility"]

    def test_eligibility_decision_is_recorded_with_its_reason(self):
        [saved] = self.timeline(True)
        self.assertEqual((saved["eligible"], saved["reason"]), (True, "saved_device"))
        [fresh] = self.timeline(False)
        self.assertEqual((fresh["eligible"], fresh["reason"]), (False, "new_device"),
                         "a newly provisioned device rejected with -29004 is reported, not offered")
        self.assertEqual(self.timeline(True, code=-20970), [])
        self.assertEqual(self.timeline(True, nt=False), [], "macOS protocol unchanged")


class ResynchronisationTests(RecoveryOfferTests):
    """R6 field report: Apple answered srp-init with hsc 434 (anisette
    resynchronisation). The engine reports no Apple code, only its fixed
    guidance; the native ADI bridge has no synchronise operation."""
    RESYNC = "Apple requested authentication resynchronisation that this Loader cannot complete."

    def events(self, restored, **kwargs):
        raw = self.failure(restored, None, hint=self.RESYNC, **kwargs)
        return [json.loads(line) for line in raw.splitlines() if line.strip()]

    def test_guidance_is_the_engines_fixed_text(self):
        from pathlib import Path
        engine = Path(__file__).resolve().parents[2] / "AppleAuthCore/zag-isideload/src/lib.rs"
        self.assertIn('Self::ResynchronisationRequired => "%s"' % self.RESYNC, engine.read_text(encoding="utf-8"))
        self.assertEqual(desktop.RESYNC_GUIDANCE, self.RESYNC)

    def test_saved_device_is_offered_the_consented_recovery(self):
        self.assertTrue(self.offers(True, None, hint=self.RESYNC))
        [eligibility] = [e for e in self.events(True) if e.get("phase") == "recovery_eligibility"]
        self.assertEqual((eligibility["eligible"], eligibility["reason"], eligibility["trigger"]),
                         (True, "saved_device", "resync_required"))

    def test_condition_is_recorded_without_any_response_content(self):
        [condition] = [e for e in self.events(True) if e.get("phase") == "apple_protocol"]
        self.assertEqual({k: v for k, v in condition.items() if k != "t"},
                         {"type": "auth_timeline", "phase": "apple_protocol", "condition": "resync_required",
                          "hsc": 434, "operation": "srp-init"})

    def test_eligibility_is_not_broadened(self):
        self.assertFalse(self.offers(False, None, hint=self.RESYNC), "a device provisioned in this attempt")
        self.assertFalse(self.offers(True, None, hint=self.RESYNC, nt=False), "macOS protocol unchanged")
        self.assertFalse(self.offers(True, None, stage="Apple developer session", hint=self.RESYNC))
        self.assertFalse(self.offers(True, -20101, hint=self.RESYNC), "an Apple code is classified by its code")
        for other in ("Apple returned an invalid authentication response. Please try again later.",
                      "Apple returned an incomplete or unsupported SRP challenge. Please try again later.",
                      "The server is temporarily unavailable. Try again later.", None):
            self.assertFalse(self.offers(True, None, hint=other), other)

    def test_minus_29004_keeps_its_trigger(self):
        [eligibility] = self.timeline(True)
        self.assertEqual(eligibility["trigger"], "apple_code")

    def test_unknown_condition_values_are_refused(self):
        import io
        from unittest.mock import patch
        from ui_protocol import Channel
        channel = Channel(input_stream=io.BytesIO(), event_stream=io.BytesIO(), isolate_output=False)
        with patch.object(desktop, "TIMELINE_ENABLED", True):
            for facts in ({"condition": "other"}, {"hsc": 435}, {"trigger": "anything"}):
                with self.assertRaises(ValueError):
                    desktop.auth_timeline(channel.ask, "apple_protocol", **facts)


class ProvenanceTests(unittest.TestCase):
    """Saved-device facts for diagnostics: known only for this exact device."""
    STATE = b"ADI-STATE"

    def test_new_device_provenance_round_trip(self):
        record = desktop.provenance_record(self.STATE, NOW, "83552807bd7e")
        self.assertNotIn(EMAIL.encode(), record)
        facts = desktop.provenance_facts(record, self.STATE, NOW + 3 * 86400 + 5)
        self.assertEqual(facts, {"provenance": "known", "age_days": 3, "provisioned_by": "83552807bd7e",
                                 "schema": desktop.PROVISIONING_SCHEMA})

    def test_legacy_restored_or_replaced_devices_are_unknown(self):
        unknown = {"provenance": "unknown", "provisioned_by": "unknown", "schema": "unknown"}
        self.assertEqual(desktop.provenance_facts(None, self.STATE, NOW), unknown, "legacy device: no record")
        other = desktop.provenance_record(b"OTHER-STATE", NOW, "83552807bd7e")
        self.assertEqual(desktop.provenance_facts(other, self.STATE, NOW), unknown, "record of another device")
        self.assertEqual(desktop.provenance_facts(b"{not json", self.STATE, NOW), unknown)
        future = desktop.provenance_record(self.STATE, NOW + 86400, "83552807bd7e")
        self.assertEqual(desktop.provenance_facts(future, self.STATE, NOW), unknown, "never invent an age")

    def test_build_revision_is_validated(self):
        from unittest.mock import patch
        for value, expected in (("83552807bd7e", "83552807bd7e"), ("", "unknown"), ("user@example.com", "unknown"),
                                ("83552807BD7E", "unknown"), ("x" * 12, "unknown")):
            with patch.dict(desktop.os.environ, {"ZAG_LOADER_REVISION": value}):
                self.assertEqual(desktop.build_revision(), expected)

    def test_timeline_accepts_only_fixed_provenance_values(self):
        from unittest.mock import patch
        import io
        from ui_protocol import Channel
        channel = Channel(input_stream=io.BytesIO(), event_stream=io.BytesIO(), isolate_output=False)
        with patch.object(desktop, "TIMELINE_ENABLED", True):
            desktop.auth_timeline(channel.ask, "adi_state", state="found", provenance="known", age_days=2,
                                  provisioned_by="83552807bd7e", schema=desktop.PROVISIONING_SCHEMA)
            for bad in ({"provisioned_by": EMAIL}, {"schema": "guess"}, {"age_days": -1}, {"reason": "other"},
                        {"provenance": "maybe"}):
                with self.assertRaises(ValueError):
                    desktop.auth_timeline(channel.ask, "adi_state", state="found", **bad)


if __name__ == "__main__":
    unittest.main()
