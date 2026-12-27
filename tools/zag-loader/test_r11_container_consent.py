"""Containers capability consent is scoped to the explicitly selected official install."""
import io
import unittest
from unittest.mock import Mock, patch
import desktop
import ui_protocol

TEAM = "ABCDEFGHIJ"
GROUP = desktop.runtime_group_identifier(TEAM)
COMPONENTS = {"": "", "PlugIns/LiveProcess.appex": ".LiveProcess"}

class RequiredAppGroupTests(unittest.TestCase):
    def portal(self, authorized=False, integrated=True, gui=True):
        channel = ui_protocol.Channel(input_stream=io.BytesIO(), event_stream=io.BytesIO(), isolate_output=False)
        approve = channel.ask if gui else Mock()
        portal = desktop.Provisioning(None, "device", Mock(), None, Mock(), approve,
                                      native_helper="unused", runtime_group=integrated,
                                      components=COMPONENTS if integrated else {"": ""},
                                      runtime_group_authorized=authorized)
        portal.team = TEAM
        portal.identity = Mock()
        return portal

    def test_explicit_containers_install_has_no_second_prompt(self):
        portal = self.portal(True)
        with patch.object(desktop, "confirm_action") as confirm:
            self.assertTrue(portal.handle({"event":"runtime_group_consent", "group": GROUP}))
            confirm.assert_not_called()

    def test_unapproved_or_terminal_install_keeps_confirmation(self):
        for authorized, gui in ((False, True), (True, False)):
            portal = self.portal(authorized, gui=gui)
            with patch.object(desktop, "confirm_action", return_value="RUNTIME-GROUP") as confirm:
                self.assertTrue(portal.handle({"event":"runtime_group_consent", "group":GROUP}))
                confirm.assert_called_once()
            with patch.object(desktop, "confirm_action", return_value="cancel"):
                with self.assertRaises(ValueError):
                    portal.handle({"event":"runtime_group_consent", "group":GROUP})

    def test_wrong_group_standard_or_missing_identity_refused(self):
        for portal, group in ((self.portal(True), GROUP+"X"),
                              (self.portal(True, integrated=False), GROUP)):
            with patch.object(desktop, "confirm_action") as confirm:
                with self.assertRaises(ValueError):
                    portal.handle({"event":"runtime_group_consent", "group":group})
                confirm.assert_not_called()
        portal = self.portal(True)
        portal.identity = None
        with self.assertRaises(ValueError):
            portal.handle({"event":"runtime_group_consent", "group":GROUP})

    def test_optional_capabilities_requested_without_prompts(self):
        portal = self.portal(True)
        for capability in desktop.MEMORY_CAPABILITY_IDS:
            with patch.object(desktop, "confirm_action") as confirm:
                self.assertTrue(portal.handle({"event":"memory_capability_consent","capability":capability}))
                confirm.assert_not_called()

    def test_apple_refusal_is_nonfatal_and_recorded(self):
        portal = self.portal(True)
        for capability in desktop.MEMORY_CAPABILITY_IDS:
            for suffix in ("", ".LiveProcess"):
                self.assertTrue(portal.handle({"event":"memory_capability", "suffix":suffix,
                                               "capability":capability, "status":"refused"}))
                key = suffix if capability == "INCREASED_MEMORY_LIMIT" else suffix+"|"+capability
                self.assertEqual(portal.memory_capability[key], "refused")

    def test_unapproved_or_terminal_memory_consent_unchanged(self):
        for authorized, gui in ((False, True), (True, False)):
            portal = self.portal(authorized, gui=gui)
            for capability in desktop.MEMORY_CAPABILITY_IDS:
                with patch.object(desktop, "confirm_action", return_value="cancel") as confirm:
                    self.assertFalse(portal.handle({"event":"memory_capability_consent","capability":capability}))
                    confirm.assert_called_once()

    def test_unexpected_capability_standard_or_missing_identity_refused(self):
        for portal, capability in ((self.portal(True), "UNEXPECTED"),
                                   (self.portal(True, integrated=False), "INCREASED_MEMORY_LIMIT")):
            with patch.object(desktop, "confirm_action") as confirm:
                with self.assertRaises(ValueError):
                    portal.handle({"event":"memory_capability_consent","capability":capability})
                confirm.assert_not_called()
        portal = self.portal(True)
        portal.identity = None
        with self.assertRaises(ValueError):
            portal.handle({"event":"memory_capability_consent","capability":"INCREASED_MEMORY_LIMIT"})

if __name__ == "__main__":
    unittest.main()
