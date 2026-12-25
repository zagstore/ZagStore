"""Confirmation dialogs on macOS and Windows: one shared, translated vocabulary.

- the macOS (DesktopConfirmation) and Windows (Confirmations) tables are identical;
- every confirmation word the engines send is classified, so a new one cannot
  silently fall back to an installation title;
- every title and action label is a key in all 40 catalogues;
- a cancelled prompt names the running operation (installation only when installing).
The per-operation title matrix itself runs in tests/DesktopAccountMenuTests.swift
and windows/tests/Program.cs.
"""
import io
import json
import pathlib
import re
import unittest

import ui_protocol

HERE = pathlib.Path(__file__).resolve().parent
SWIFT = (HERE / "DesktopAccountMenu.swift").read_text(encoding="utf-8")
CSHARP = (HERE / "windows/app/OperationScope.cs").read_text(encoding="utf-8")
APP = (HERE / "ZagLoaderApp.swift").read_text(encoding="utf-8")
ENGINES = {name: (HERE / name).read_text(encoding="utf-8") for name in ("zag_loader.py", "desktop.py", "tvos_gui.py")}
CATALOGUES = sorted((HERE / "Localizations").glob("*.lproj/Localizable.strings"))

# Words built at run time (f-strings); the literal words are scanned from the sources.
DYNAMIC = {"REPLACE ", "UPGRADE ", "IMPORT-", "INSTALL ", "REINSTALL ", "UPDATE "}
FIXED_TITLES = {"Confirm installation", "Your confirmation is required", "Unlock signing identity",
                "Sign in with your Apple ID", "Secure verification", "Personal Team", "Signing Setup",
                "Unexpected response from the Zag Loader engine"}


def swift_table():
    block = SWIFT[SWIFT.index("enum DesktopConfirmation"):]
    steps = dict(re.findall(r'"([A-Z-]+)": "([^"]+)"', block[block.index("static let steps"):block.index("static let installationWords")]))
    words = set(re.findall(r'"([A-Z -]+)"', block[block.index("static let installationWords"):block.index("static let installationPrefixes")]))
    prefixes = set(re.findall(r'"([A-Z-]+ ?)"', block[block.index("static let installationPrefixes"):block.index("static let neutral")]))
    return steps, words, prefixes


def csharp_table():
    block = CSHARP[CSHARP.index("class Confirmations"):]
    steps = dict(re.findall(r'\["([A-Z-]+)"\] = "([^"]+)"', block))
    words = set(re.findall(r'"([A-Z -]+)"', block[block.index("InstallationWords"):block.index("InstallationPrefixes")]))
    prefixes = set(re.findall(r'"([A-Z-]+ ?)"', block[block.index("InstallationPrefixes = "):block.index("IsInstallationWord")]))
    actions = re.findall(r'"([A-Za-z ]+)"', block[block.index("Action(string? action)"):])
    return steps, words, prefixes, actions


def catalogue(path):
    return dict(re.findall(r'^"((?:[^"\\]|\\.)*)" = "((?:[^"\\]|\\.)*)";$', path.read_text(encoding="utf-8"), re.M))


class ConfirmationVocabularyTests(unittest.TestCase):
    def test_macos_and_windows_tables_are_identical(self):
        swift, csharp = swift_table(), csharp_table()
        self.assertEqual(swift, csharp[:3])
        self.assertEqual(swift[0]["KEYCHAIN"], "Keychain access required")

    def test_every_engine_confirmation_word_is_classified(self):
        steps, words, prefixes = swift_table()
        found = set()
        for source in ENGINES.values():
            found |= set(re.findall(r'confirm_action\([\s\S]*?,\s*"([A-Z][A-Z -]*)",\s*"[A-Za-z ]+"\)', source))
            found |= set(re.findall(r'confirmation="([A-Z][A-Z -]*)"', source))
        self.assertTrue({"KEYCHAIN", "CREATE", "REVOKE-CERTIFICATE", "PROVISION", "REMOVE EXTENSIONS"} <= found, found)
        for word in found:
            self.assertTrue(word in steps or word in words or any(word.startswith(p) for p in prefixes),
                            f"{word}: add it to DesktopConfirmation and Confirmations")
        self.assertTrue(DYNAMIC <= prefixes)
        self.assertTrue({"AUTO-RECOVER", "AUTO-UPGRADE"} <= words)  # sent by the macOS app itself

    def test_action_labels_are_the_engine_contract(self):
        engine = set(re.findall(r'"([A-Za-z ]+)"', re.search(
            r'not \(action in \(([^)]*)\)', (HERE / "ui_protocol.py").read_text(encoding="utf-8")).group(1)))
        engine |= {"Remove extensions", "Revoke Certificate"}
        app = set(re.findall(r'"([A-Za-z ]+)"', re.search(r'\["Install", "Upgrade"[^\]]*\]', APP).group(0)))
        app |= {"Remove extensions", "Revoke Certificate"}
        windows = set(csharp_table()[3])
        self.assertEqual(engine, app)
        self.assertEqual(engine, windows)

    def test_every_title_and_action_is_translated_in_40_languages(self):
        keys = set(swift_table()[0].values()) | FIXED_TITLES | set(csharp_table()[3])
        keys |= {"Operation cancelled", "Installation cancelled.", "Pair Device", "Forget Apple TV", "Forget",
                 "Zag Loader engine response interrupted", "Unable to start the Zag Loader engine",
                 "The Zag Loader engine did not finish responding. Check the device before retrying.",
                 "Finish the Zag Loader update before starting another operation."}
        self.assertEqual(len(CATALOGUES), 40)
        for path in CATALOGUES:
            strings = catalogue(path)
            for key in keys:
                self.assertTrue(strings.get(key), f"{path.parent.name}: {key}")

    def test_no_shared_default_says_installation(self):
        sheet = APP[APP.index(".sheet(item: $installer.prompt)"):]
        sheet = sheet[:sheet.index("VStack(spacing: 12)")]
        self.assertNotIn('"Confirm installation"', sheet, "the prompt sheet takes its title from DesktopConfirmation")
        self.assertIn("DesktopConfirmation.title(", sheet)
        self.assertNotIn('?? "Installation failed"', APP)
        windows = (HERE / "windows/app/MainWindow.cs").read_text(encoding="utf-8")
        prompt = windows[windows.index("private Task<string?> PromptAsync"):]
        prompt = prompt[:prompt.index("if (message == SessionReuse.Prompt")]
        self.assertIn("Confirmations.Title(confirmation, operationScope)", prompt)
        self.assertIn('Confirmations.Action(prompt.Text("action"))', prompt)

    def test_cancelled_prompt_names_the_running_operation(self):
        for mode in ui_protocol.INSTALLATION_MODES:
            self.assertEqual(ui_protocol.cancel_message(mode), "Installation cancelled")
        for mode in ("sign-in", "sign-out", "certificates", "app-ids", "adi-recover"):
            self.assertEqual(ui_protocol.cancel_message(mode), "Operation cancelled")
        for mode, expected in (("sign-in", "Operation cancelled"), ("install", "Installation cancelled")):
            events = io.BytesIO()
            channel = ui_protocol.Channel(input_stream=io.BytesIO(b'{"cancel":true}\n'), event_stream=events,
                                          isolate_output=False)
            channel.cancelled = ui_protocol.cancel_message(mode)
            with self.assertRaises(ui_protocol.PromptCancelled) as raised:
                channel.confirm("Continue?", "KEYCHAIN", "Continue")
            self.assertEqual(str(raised.exception), expected)
            self.assertIsInstance(raised.exception, ValueError)
            channel.failure(str(raised.exception), error=raised.exception)
            error = [json.loads(line) for line in events.getvalue().splitlines()][-1]
            self.assertTrue(error["message"].startswith(expected), error["message"])
            self.assertNotIn("Unexpected Zag Loader engine failure", error["message"])


if __name__ == "__main__":
    unittest.main()
