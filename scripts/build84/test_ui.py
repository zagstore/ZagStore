#!/usr/bin/env python3
"""Static UI integration controls, not a simulator test."""
from pathlib import Path
import sys
root=Path(sys.argv[1] if len(sys.argv)>1 else "/private/tmp/ZagContainers-RuntimeSecurity")
r=root/"ZagContainers/LiveContainer/LiveContainerSwiftUI"
u=(r/"Zag/ZagContainersView.swift").read_text()
h=(r/"Zag/ZagHostLibrary.swift").read_text()
d=(r/"MultitaskSupport/MultitaskDockView.swift").read_text()
assert 'searchable(text: $searchText' in u and 'localizedCaseInsensitiveContains(query)' in u
assert 'title: activeProfile(model) != nil ? "Resume" : "Open"' in u
assert 'await openGuest(model, profile: folder, link: nil)' in u
launch=u[u.index('private func openGuest('):u.index('/// A received package')]
assert launch.index('guard canRunGuests else') < launch.index('LCUtils.authenticateUser()') < launch.index('ZagGuestSwitch.open')
assert launch.index('model.uiContainers.contains') < launch.index('ZagGuestSwitch.open')
assert 'LCStrictHiding' in launch and 'model.appInfo.isLocked' in launch
assert u.count('try await model.runApp(')==2
assert u.count('ZagGuestSwitch.open(model,')==2
assert u.count('.zagGuestSwitchAlert($switchRequest)')==2
assert 'Menu {\n\t\t\t\t\t\t\tprofileActions(container)' in u
assert 'Remove App, Keep Data' in u and 'Remove App and All Data' in u
assert 'ZagButton("Restore Backup…"' in u and 'ZagButton("Back Up"' in u
assert h.count('try ZagGuestSwitch.requireAdmission(bundle: bundleName)')==2
assert h.count('guard LCSharedUtils.zagMainProfileCredentialBoundaryReady()')>=2
assert 'LCSharedUtils.isIntegratedZagStore() ? 66.0 : 90.0' in d
assert d.count('ZagSharedStorageGuard.dockWidth(LCUtils.appGroupUserDefault.double(forKey: "LCDockWidth")')==3
print("PASS: search, quick open/resume routed through existing authorization and switch policy, visible profile actions, compact integrated dock, preserved safety gates")
