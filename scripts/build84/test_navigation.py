from pathlib import Path
import sys
r=Path(sys.argv[1])
lib=(r/"Feather/Views/Library/LibraryView.swift").read_text()
page=lib[lib.index("private struct ZagContainersPage: View"):]
base=r/"ZagContainers/LiveContainer/LiveContainerSwiftUI/Zag"
ui=(base/"ZagContainersView.swift").read_text()
integrated=(base/"ZagIntegratedContainersView.swift").read_text()
assert "_showContainersManagement" not in lib
assert "NavigationLink(isActive: $_containersOpen) {\n                        ZagContainersPage()" in lib   # Build 88: opened by Home Screen launches too
assert "ZagIntegratedContainersView(pushed: true," in page
assert "if pushed { pageContent }" in ui
assert "else { NavigationView { pageContent }.navigationViewStyle(.stack) }" in ui
assert "Button { onImportIPA() }" in ui and "Button { onChooseImported() }" in ui
assert "guard allowed, !importing else { return }" in page
assert "startAccessingSecurityScopedResource()" in page and page.count("stopAccessingSecurityScopedResource()")==2
assert "manager.handlePachageFile(url: url, dl: download)" in page
assert "download.zagImported = { uuid, error in" in page
assert "request.predicate = NSPredicate(format: \"uuid == %@\", uuid)" in page
assert "guard allowed, let app = selectedApp else { return }" in page
assert "ZagContainerInstallAction.start(app, appleID: appleID)" in page
assert "if #available(iOS 16.0, *)" in ui
assert "guard canRunGuests else" in ui
assert "showInstall = true" in page
assert "Only install apps you trust with shared runtime storage." in page
assert integrated.count("ZagContainersView(pushed: pushed,")==2
print("PASS: native navigation, real import and exact imported record, explicit install consent, existing signing gates, iOS availability")
