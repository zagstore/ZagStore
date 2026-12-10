#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK=$(mktemp -d "${TMPDIR:-/tmp/}zag-account-activity.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
python3 - "$ROOT" "$WORK" <<'PY'
from pathlib import Path
import subprocess, sys
root, work = map(Path, sys.argv[1:])
view = (root / 'Feather/Views/TabView/VariedTabbarView.swift').read_text()
profile = view.split('struct ZagProfileToolbarButton:', 1)[1].split('struct ZagGlobalProfileAvatar:', 1)[0]
# Activity opens inside the popup's own stack (owner decision, 9 December
# 2026): the popup stays open, the main tab never changes behind it, and no
# route is replayed when the popup closes.
assert '.sheet(isPresented: $isAccountPresenting) {' in profile
assert 'ZagAccountPopup(onClose: { isAccountPresenting = false })' in profile
assert 'ZagStoreRouter.open' not in profile and 'activityHandoff' not in profile and 'onOpenActivity' not in view
assert not any(x in profile for x in ['asyncAfter', 'Task.sleep', 'Timer.', 'DispatchQueue'])
account = view.split('struct ZagAccountPopup:', 1)[1]
assert 'NavigationLink(value: AccountDestination.activity)' in account
assert 'case .activity: ZagActivityScreen()' in account
assert 'TabEnum.view(for: .activity)' not in account and 'ZagActivityPage()' not in account
certificates = (root / 'Feather/Views/Settings/Certificates/CertificatesView.swift').read_text()
toolbar = certificates.split('.toolbar {', 1)[1].split('.task {', 1)[0]
assert toolbar.count('.accessibilityLabel("Close")') == 1
assert toolbar.index('Image(systemName: "plus")') < toolbar.index('Image(systemName: "xmark")')
assert 'closeAccount()' in toolbar and 'dismiss()' in toolbar
assert 'destination != .settings && destination != .certificates' in account
settings = (root / 'Feather/Views/Settings/SettingsView.swift').read_text()
assert 'CertificatesView(openedFromSettings: true)' in settings
about = settings.split('private var _aboutRows:', 1)[1].split('private func _directories', 1)[0]
assert 'Text("GitHub")' not in about and '_showFeedback = true' in about
feedback = settings.split('.alert("Send Feedback"', 1)[1].split('Delete Certificate?', 1)[0]
actions = [feedback.index(f'Button("{name}"') for name in ('GitHub', 'Discord', 'Send Email', 'Cancel')]
assert actions == sorted(actions) and 'Choose a method to send feedback:' in feedback
assert settings.index('_socialLinks') < settings.index('ZagInstalledRelease.settingsVersion')
footer = settings.split('private enum SocialLink:', 1)[1].split('private struct ZagLoggingSettingsView', 1)[0]
import re
assert re.search(r"(?m)^\s*case website, github, reddit, discord\s*$", footer)
for social in ('website', 'github', 'reddit', 'discord'):
    assert 'case .' + social + ':' in footer
assert '.foregroundStyle(.primary)' in footer and '.frame(width: 44, height: 44)' in footer
assert 'ZagContinuousSettingsCard(verticalPadding: 8) { _featureRows }' in settings
# The approved compatibility baseline predates the navigation migration.
baseline = '6d44e01356555910a6faf469c186903fd56cc78a'
def old_source(name):
    return subprocess.check_output(['git','show',baseline+':'+name],cwd=root,text=True)
def account_body(text):
    return text.split('struct ZagAccountPopup:',1)[1].split('private struct ZagAccountToolbarHeading:',1)[0]
current=account_body(view)
previous=account_body(old_source('Feather/Views/TabView/VariedTabbarView.swift'))
assert current.count('Text("Guest User")')==1
assert 'NavigationStack(path: $accountPath)' in current
assert 'onAccountNavigate:' in current
# Remove precisely the newly approved registrations and callback, and
# restore the old path type. All other popup behaviour must match baseline.
for destination in ('ZagSettingsDestination','ZagSelfUpdateDestination'):
    current,count=re.subn(r'\.navigationDestination\(\s*for:\s*'+destination+r'\.self\s*\)\s*\{\s*destination in\s*destination\.screen\s*\}', '', current)
    assert count==1,destination
current,count=re.subn(r',\s*onAccountNavigate:\s*\{\s*destination in\s*accountPath\.append\(destination\)\s*\}', '',current)
assert count==1
assert current.count('var accountPath = NavigationPath()')==1
current=current.replace('var accountPath = NavigationPath()', 'var accountPath: [AccountDestination] = []')
def compact(text): return '\n'.join(line.strip() for line in text.splitlines() if line.strip())
assert compact(current)==compact(previous), 'unexpected change to account popup beyond approved route migration'
tabs=(root/'Feather/Views/TabView/TabEnum.swift').read_text()
activity_page=(root/'Feather/Views/Activity/ZagActivityPage.swift').read_text()
assert 'case .activity: ZagActivityPage()' in tabs and 'NBNavigationView("Activity")' in activity_page
assert 'Activity appeared; probing dictation' in activity_page and 'Activity ready' in activity_page
# The Activity and Devices pages were redesigned for 1.0.1 and moved to
# Views/Activity and Views/Devices (scripts/test-zag-devices-activity.sh
# covers them). Every other part of TabEnum must still match the baseline.
marker='// Activity and Devices live in Views/Activity and Views/Devices.\n\n'
assert tabs.count(marker)==1
tabs=tabs.replace(marker,'')
old_tabs=old_source('Feather/Views/TabView/TabEnum.swift')
_start=old_tabs.index('private struct ZagActivityPage: View {')
_end=old_tabs.index('// iOS 16-compatible replacement for ContentUnavailableView.')
old_tabs=old_tabs[:_start]+old_tabs[_end:]
# Only the approved iOS 16 dictation guard may differ in these tab factories.
pattern=r'((?:private )?func (?:probeSystemDictation|startDictationFromSearchMic)\([^\n]*\)\s*\{)\s*guard #available\(iOS 17\.0, \*\) else \{ return \}'
normalized,count=re.subn(pattern,r'\1',tabs)
assert re.search(pattern, activity_page), 'legacy dictation guards missing'
old_normalized=re.sub(pattern,r'\1',old_tabs)
assert compact(normalized)==compact(old_normalized), 'unexpected TabEnum changes beyond approved legacy dictation guards'
for bar in ['TabbarView','ExtendedTabbarView']:
    name='Feather/Views/TabView/Bars/'+bar+'.swift'
    assert (root/name).read_text()==old_source(name),name

hidden = view.split('    private func openHiddenDestination(', 1)[1].split('\n\tprivate func updateDockTint', 1)[0]
standard = (root / 'Feather/Views/TabView/Bars/TabbarView.swift').read_text()
receive = standard.split('.onReceive(NotificationCenter.default.publisher(for: .zagStoreRouteRequested)) { note in', 1)[1].split('\n\t\t}', 1)[0]
extended = (root / 'Feather/Views/TabView/Bars/ExtendedTabbarView.swift').read_text()
assert 'ZagDockConfiguration.tabs.contains(tab)' in extended and 'selectedTab.wrappedValue = route.tab' in extended
# Compile the actual root hidden-route handler and legacy dock notification handler.
(work / 'Host.swift').write_text('''import Foundation
enum TabEnum: String { case discover, sources, library, games, activity, settings }
enum ZagDockConfiguration { static var tabs: [TabEnum] = [.discover, .sources, .library, .games, .activity] }
struct Selection { var wrappedValue: TabEnum = .library }
struct ActivityHost {
    var selectedTab = Selection()
    var creations = 0
    var linkedTab: TabEnum? { didSet { if linkedTab != nil && linkedTab != oldValue { creations += 1 } } }
    mutating func openHiddenDestination(''' + hidden + '''
    mutating func receiveDock(_ note: Notification) {''' + receive + '''
    }
    mutating func route(_ route: ZagStoreRoute) {
        receiveDock(Notification(name: .zagStoreRouteRequested, object: route))
        openHiddenDestination(route)
    }
}
''')
print('PASS: Activity opens inside Account navigation without routing; other popup destinations and dock factories retained')
PY
swiftc -module-cache-path "${CLANG_MODULE_CACHE_PATH:-$WORK/module-cache}" -parse-as-library "$ROOT/Feather/Utils/ZagStoreRouter.swift" \
    "$ROOT/Feather/Utilities/ZagAccountActivityHandoff.swift" "$WORK/Host.swift" \
    "$ROOT/scripts/ZagAccountActivityNavigationTests.swift" -o "$WORK/tests"
"$WORK/tests"
