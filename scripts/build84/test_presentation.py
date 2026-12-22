from pathlib import Path
import sys
root=Path(sys.argv[1])
lib=(root/"Feather/Views/Library/LibraryView.swift").read_text()
p=lib[lib.index("private struct ZagContainersPage: View {"):]
r=root/"ZagContainers/LiveContainer/LiveContainerSwiftUI/Zag"
u=(r/"ZagContainersView.swift").read_text()
b=(r/"ZagIntegratedContainersView.swift").read_text()
assert 'ZagAppLanguage.localized("Containers")' in p
assert '@FocusState private var _searchFieldFocused: Bool' in p
assert 'placement: .platform()' in p and p.count('"Guest Apps and More"')==3
assert 'ZagNativeSearchMicInstaller' in p and 'ZagRepositorySearchFocusModifier' in p
a=p[p.index('private func containerList'):p.index('private func _probeSystemDictation')]
assert a.index('ToolbarItemGroup(placement: .topBarLeading)') < a.index('Image(systemName: "chevron.backward")') < a.index('Image(systemName: "info.circle")')
assert a.index('ToolbarItemGroup(placement: .topBarTrailing)') < a.index('Image(systemName: "plus")') < a.index('ZagProfileToolbarButton()')
assert 'ZagLocalVPNToolbarStatus()' in a and '.disabled(!ready || !allowed || importing)' in a
assert 'ZagLibraryHeader(' in p and 'ZagInstallControl(' in p and 'NBTitleWithSubtitleView(' in p
for k in ['compactRowHeight','actionWidth','actionHeight','separatorHeight','horizontalInset']:
    assert 'ZagListLayout.'+k in p
assert 'ZagLibrarySectionSpacingModifier()' in p and '.tint(.primary)' in p
assert 'presentation.list(AnyView(pageList), canRunGuests && busy == nil && switchRequest == nil)' in u
assert 'presentation?.search.wrappedValue ?? searchText' in u
assert 'presentation?.about ?? $showAbout' in u
sec=u[u.index('private func sections(_ presentation: ZagContainerPagePresentation) -> Sections {'):u.index('private func integratedRows(')]
loop=sec[sec.index('for model in shownGuests {'):sec.index('result.recent.sort')]
# Build 84: every guest lands in exactly one section (each branch ends in continue).
assert loop.count('.append(') == 5 and loop.count('; continue }') + loop.count('continue\n') >= 4
assert loop.index('result.running.append') < loop.index('result.updates.append') < loop.index('result.favorites.append') < loop.index('result.recent.append') < loop.index('result.installed.append')
assert '!installedIDs.contains(item.bundleIdentifier) && seen.insert(item.bundleIdentifier).inserted' in sec
for k in ['runningCollapsed','installedCollapsed','unusedCollapsed','favoritesCollapsed','recentCollapsed','updatesCollapsed','readyCollapsed']:
    assert '@AppStorage("ZagStore.containers.'+k+'")' in u
assert 'public init(title: String, name: String, enabled: Bool, action: @escaping () -> Void)' in b
assert 'presentation: presentation)' in b
assert 'try await model.runApp(' in u and u.count('try await model.runApp(')==2
assert 'ZagContainerInstallAction.start(app, appleID: appleID)' in p
print("PASS: shared Apps navigation, actual avatar/modal, native search/dictation, common row/pill/header, collapsible nonduplicate sections, existing import and launch policy")
