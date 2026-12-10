"""Execute the actual platform-independent verification editor model in Swift."""
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


class RefractionInputTests(unittest.TestCase):
    def test_desktop_update_status_model(self):
        swift = shutil.which("swift")
        if swift is None:
            self.skipTest("Swift toolchain unavailable")
        source = Path(__file__).with_name("InstallerUpdates.swift").read_text(encoding="utf-8")
        model = source.split("// BEGIN DESKTOP UPDATE STATUS MODEL", 1)[1].split("// END DESKTOP UPDATE STATUS MODEL", 1)[0]
        tests = """
precondition(DesktopUpdateStatus.noUpdate(reason: 1) == .current)
precondition(DesktopUpdateStatus.noUpdate(reason: 2) == .current)
for reason in [nil, 0, 3, 4, 5, 99] as [Int?] {
    precondition(DesktopUpdateStatus.noUpdate(reason: reason) == .noCompatibleUpdate)
}
precondition(DesktopUpdateStatus.current.title == "Up-to-date.")
precondition(DesktopUpdateStatus.available.title == "Update available.")
precondition(DesktopUpdateStatus.unavailable.title != DesktopUpdateStatus.current.title)
precondition(DesktopUpdateStatus.failed.title != DesktopUpdateStatus.current.title)
precondition(DesktopUpdatePreview.from(arguments: ["app"], configured: false) == nil)
precondition(DesktopUpdatePreview.from(arguments: ["app", "--zloader-update-preview=available"], configured: true) == nil)
precondition(DesktopUpdatePreview.from(arguments: ["app", "--zloader-update-preview=available", "--zloader-update-preview=current"], configured: false) == nil)
precondition(DesktopUpdatePreview.from(arguments: ["app", "--zloader-update-preview=unknown"], configured: false) == nil)
for (value, expected) in [("current", DesktopUpdateStatus.current), ("available", .available), ("failed", .failed), ("incompatible", .noCompatibleUpdate)] {
    precondition(DesktopUpdatePreview.from(arguments: ["app", "--zloader-update-preview=" + value], configured: false)?.result == expected)
}
let beta = URL(string: "https://zloader.zagstore.app/updates/beta/appcast.xml")
precondition(DesktopUpdatePolicy.releaseChannel(feed: beta) == "Beta")
precondition(DesktopUpdatePolicy.releaseChannel(feed: URL(string: "https://zloader.zagstore.app/updates/stable/appcast.xml")) == "Stable")
precondition(DesktopUpdatePolicy.permitsRelease(enabled: true, validKey: true, signedFeed: true, verifyBeforeExtraction: true, feed: beta))
precondition(!DesktopUpdatePolicy.permitsRelease(enabled: true, validKey: true, signedFeed: false, verifyBeforeExtraction: true, feed: beta))
precondition(!DesktopUpdatePolicy.permitsRelease(enabled: true, validKey: true, signedFeed: true, verifyBeforeExtraction: false, feed: beta))
for url in ["http://zloader.zagstore.app/updates/beta/appcast.xml", "https://example.invalid/updates/beta/appcast.xml", "https://zloader.zagstore.app/updates/beta/appcast.xml?x=1", "https://zloader.zagstore.app/updates/nightly/appcast.xml"] {
    precondition(DesktopUpdatePolicy.releaseChannel(feed: URL(string: url)) == nil)
}
let privateFeed = URL(string: "https://zloader.zagstore.app/updates/private-test/installer-appcast.xml")
precondition(DesktopUpdatePolicy.permitsPrivate(enabled: true, validKey: true, signedFeed: true, verifyBeforeExtraction: true, feed: privateFeed))
precondition(!DesktopUpdatePolicy.permitsRelease(enabled: true, validKey: true, signedFeed: true, verifyBeforeExtraction: true, feed: privateFeed))
precondition(!DesktopUpdatePolicy.permitsPrivate(enabled: true, validKey: true, signedFeed: true, verifyBeforeExtraction: true, feed: beta))
precondition(!DesktopUpdatePolicy.permitsPrivate(enabled: true, validKey: true, signedFeed: false, verifyBeforeExtraction: true, feed: privateFeed))
let launchFeed = URL(string: "https://zloader.zagstore.app/updates/private-test/launch-appcast.xml")
precondition(DesktopUpdatePolicy.permitsLaunchPreview(enabled: true, validKey: true, signedFeed: true, verifyBeforeExtraction: true, feed: launchFeed))
precondition(!DesktopUpdatePolicy.permitsPrivate(enabled: true, validKey: true, signedFeed: true, verifyBeforeExtraction: true, feed: launchFeed))
precondition(!DesktopUpdatePolicy.permitsRelease(enabled: true, validKey: true, signedFeed: true, verifyBeforeExtraction: true, feed: launchFeed))
precondition(!DesktopUpdatePolicy.permitsLaunchPreview(enabled: true, validKey: true, signedFeed: true, verifyBeforeExtraction: true, feed: privateFeed))
precondition(!DesktopUpdatePolicy.permitsLaunchPreview(enabled: true, validKey: true, signedFeed: false, verifyBeforeExtraction: true, feed: launchFeed))
precondition(!DesktopUpdatePolicy.permitsLaunchPreview(enabled: true, validKey: false, signedFeed: true, verifyBeforeExtraction: true, feed: launchFeed))
print("PASS: Desktop update status model")
"""
        with tempfile.TemporaryDirectory() as directory:
            script = Path(directory) / "updates.swift"
            script.write_text("import Foundation\n" + model + "\n" + tests, encoding="utf-8")
            result = subprocess.run([swift, str(script)], capture_output=True, text=True, timeout=90)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("PASS: Desktop update status model", result.stdout)

    def test_notice_ledger_deduplicates_and_protects_replacements(self):
        swift = shutil.which("swift")
        if swift is None:
            self.skipTest("Swift toolchain unavailable")
        source = Path(__file__).with_name("ZagInstallerApp.swift").read_text(encoding="utf-8")
        model = source.split("// BEGIN REFRACTION NOTICE MODEL", 1)[1].split("// END REFRACTION NOTICE MODEL", 1)[0]
        tests = """
var ledger = RefractionNoticeLedger()
let original = RefractionNotice(id: "auth", scope: .accounts, kind: .success, title: "Signed in")
ledger.post(original)
ledger.post(.init(id: "auth", scope: .accounts, kind: .success, title: "Signed in"))
precondition(ledger.notices.count == 1 && ledger.notices[0].revision == original.revision)
let changed = RefractionNotice(id: "auth", scope: .accounts, kind: .error, title: "Session expired")
ledger.post(changed)
ledger.clear("auth", revision: original.revision)
precondition(ledger.notices == [changed])
ledger.post(.init(id: "device", scope: .devices, kind: .warning, title: "Disconnected", dismissible: false))
precondition(ledger.inScope(.accounts) == [changed])
ledger.clear(scope: .accounts)
precondition(ledger.notices.count == 1 && ledger.notices[0].id == "device")
ledger.clear("device")
precondition(ledger.notices.isEmpty)
print("PASS: Refraction notice ledger")
"""
        with tempfile.TemporaryDirectory() as directory:
            script = Path(directory) / "notices.swift"
            script.write_text("import Foundation\n" + model + "\n" + tests, encoding="utf-8")
            result = subprocess.run([swift, str(script)], capture_output=True, text=True, timeout=90)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("PASS: Refraction notice ledger", result.stdout)

    def test_app_id_grouping_and_next_expiry(self):
        swift = shutil.which("swift")
        if swift is None:
            self.skipTest("Swift toolchain unavailable")
        source = Path(__file__).with_name("ZagInstallerApp.swift").read_text(encoding="utf-8")
        model = "struct DesktopAppIDRow:" + source.split("struct DesktopAppIDRow:", 1)[1].split("// END DESKTOP APP ID INVENTORY MODEL", 1)[0]
        tests = """
let now = Date(timeIntervalSince1970: 1000)
let later = Date(timeIntervalSince1970: 2000)
let soon = Date(timeIntervalSince1970: 1500)
let parent = DesktopAppIDRow(identifier: "com.example.app", name: "Example", expires: later)
let child = DesktopAppIDRow(identifier: "com.example.app.Share", name: "Share", expires: soon)
let unrelated = DesktopAppIDRow(identifier: "com.example.app2", name: "Other", expires: nil)
let orphan = DesktopAppIDRow(identifier: "com.orphan.Notification", name: "Orphan", expires: now)
let groups = DesktopAppIDGroup.group([child, unrelated, parent, orphan])
precondition(groups.count == 3)
precondition(groups.first(where: { $0.id == parent.id })?.children.map { $0.id } == [child.id])
precondition(groups.first(where: { $0.id == unrelated.id })?.children.isEmpty == true)
let snapshot = DesktopAppIDSnapshot(account: "test@example.com", team: "AAAAAAAAAA", rows: [parent, child, orphan, unrelated], maximum: 10, available: 0, checkedAt: now)
precondition(snapshot.nextExpiry(now: now) == soon)
precondition(snapshot.nextExpiry(now: later) == nil)
print("PASS: App ID grouping and expiry")
"""
        with tempfile.TemporaryDirectory() as directory:
            script = Path(directory) / "appids.swift"
            script.write_text("import Foundation\n" + model + "\n" + tests, encoding="utf-8")
            result = subprocess.run([swift, str(script)], capture_output=True, text=True, timeout=90)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("PASS: App ID grouping and expiry", result.stdout)

    def test_native_code_edit_model(self):
        swift = shutil.which("swift")
        if swift is None:
            self.skipTest("Swift toolchain unavailable")
        source = Path(__file__).with_name("ZagInstallerApp.swift").read_text(encoding="utf-8")
        model = source.split("// BEGIN REFRACTION CODE EDIT MODEL\n", 1)[1].split(
            "// END REFRACTION CODE EDIT MODEL", 1
        )[0]
        tests = """
let empty = Array(repeating: "", count: 6)
let first = RefractionCodeEdit.insert("0", into: empty, at: 0)!
precondition(first.digits[0] == "0" && first.focus == 1)
let full = RefractionCodeEdit.insert("012-345", into: first.digits, at: 4)!
precondition(full.digits.joined() == "012345" && full.focus == 5)
precondition(RefractionCodeEdit.valid(full.digits))
let replaced = RefractionCodeEdit.insert("9", into: full.digits, at: 2)!
precondition(replaced.digits.joined() == "019345" && replaced.focus == 3)
let pasted = RefractionCodeEdit.insert("654 321", into: replaced.digits, at: 5)!
precondition(pasted.digits.joined() == "654321" && pasted.focus == 5)
let partial = RefractionCodeEdit.insert("23", into: empty, at: 3)!
precondition(partial.digits == ["", "", "", "2", "3", ""] && partial.focus == 5)
let deleted = RefractionCodeEdit.erase(full.digits, at: 5, backward: true)!
precondition(deleted.digits[5].isEmpty && deleted.focus == 5)
let previous = RefractionCodeEdit.erase(deleted.digits, at: 5, backward: true)!
precondition(previous.digits[4].isEmpty && previous.focus == 4)
let forward = RefractionCodeEdit.erase(full.digits, at: 2, backward: false)!
precondition(forward.digits[2].isEmpty && forward.focus == 2)
for invalid in ["", "abc123", "１２３４５６", "1234567", "123.456"] {
    precondition(RefractionCodeEdit.insert(invalid, into: empty, at: 0) == nil)
}
precondition(RefractionCodeEdit.insert("12", into: empty, at: 5) == nil)
precondition(RefractionCodeEdit.insert("1", into: empty, at: -1) == nil)
precondition(RefractionCodeEdit.erase(empty, at: 6, backward: true) == nil)
precondition(!RefractionCodeEdit.valid(empty))
precondition(!RefractionCodeEdit.valid(["1"]))
print("PASS: Refraction verification input")
"""
        with tempfile.TemporaryDirectory() as directory:
            script = Path(directory) / "verification.swift"
            script.write_text("import Foundation\n" + model + "\n" + tests, encoding="utf-8")
            result = subprocess.run([swift, str(script)], capture_output=True, text=True, timeout=90)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("PASS: Refraction verification input", result.stdout)


if __name__ == "__main__":
    unittest.main()
