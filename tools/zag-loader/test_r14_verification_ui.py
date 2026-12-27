"""Source contract checks; actual AppKit interaction requires macOS hardware."""
import unittest
from pathlib import Path
s=Path(__file__).with_name("ZagLoaderApp.swift").read_text(encoding="utf-8")
def block(start,end):
    return s[s.index(start):s.index(end,s.index(start))]
editor=block('private struct RefractionCodeInput:', 'private struct CertificateReplacementSheet:')
receive=block('        func receive(_ raw:', '        func erase(_ index:')
erase=block('        func erase(_ index:', '    func makeCoordinator()')
apple=block('private struct AppleVerificationSheet:', 'private struct InstallerProgressControl:')
tv=s[s.index('private struct DesktopTVPairingSheet:'):]
checks={
 'six valid digits required': 'guard RefractionCodeEdit.valid(parent.digits), !parent.invalidPaste else { return }' in editor,
 'automatic submit on accepted edit': 'scheduleCompletion()' in receive and receive.index('apply(edit.digits)') < receive.index('scheduleCompletion()'),
 'green completion visible': all(x in editor for x in ('300_000_000','field.complete = complete','complete ? palette.live : palette.primary','complete ? palette.live : palette.border','complete ? palette.live : palette.focus')),
 'stale task checks': all(x in editor for x in ('!Task.isCancelled','self.parent.digits == expected','self.stack?.window?.isVisible == true','!self.parent.invalidPaste')),
 'edit and erase cancel': 'cancelCompletion()' in receive and 'cancelCompletion()' in erase,
 'dismantle cancels': 'coordinator.cancelCompletion()' in editor,
 'Return cancels scheduled submission': 'func verifyNow() {\n            cancelCompletion()' in editor and 'coordinator?.verifyNow()' in editor,
 'Apple prompt one-shot': 'guard !answered else { return }' in apple and 'answered = true\n        digits' in apple and 'answered = true\n                digits' in apple,
 'Apple button guards valid': 'Button { if valid { submit(code) } }' in apple,
 'TV preserves phase guard': 'guard valid, model.phase == .entry else { return }' in tv,
 'both dialogs share editor': 'RefractionCodeInput(digits:' in apple and 'RefractionCodeInput(digits:' in tv,
 'new prompt has distinct identity': 'AppleVerificationSheet(prompt: prompt' in s and '.id(prompt.id)' in s[s.index('AppleVerificationSheet(prompt: prompt'):s.index('AppleVerificationSheet(prompt: prompt')+250],
}
class VerificationUIContractTests(unittest.TestCase):
    def test_verification_completion_contract(self):
        for name, ok in checks.items():
            with self.subTest(name=name):
                self.assertTrue(ok, name)

if __name__ == "__main__":
    unittest.main()
