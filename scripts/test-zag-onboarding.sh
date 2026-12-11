#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK=$(mktemp -d "${TMPDIR:-/tmp/}zag-onboarding.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
swiftc -warnings-as-errors -parse-as-library "$ROOT/Feather/Utilities/ZagOnboardingPolicy.swift" "$ROOT/Feather/Utilities/ZagDeviceWording.swift" "$ROOT/Feather/Utilities/ZagDeviceFamilyPolicy.swift" \
    "$ROOT/Feather/Utilities/ZagPairingLaunchCoordinator.swift" \
    "$ROOT/scripts/ZagOnboardingPolicyTests.swift" -o "$WORK/tests"
"$WORK/tests"
swiftc -warnings-as-errors -parse-as-library "$ROOT/Feather/Utilities/ZagOnboardingPolicy.swift" "$ROOT/Feather/Utilities/ZagDeviceWording.swift" "$ROOT/Feather/Utilities/ZagDeviceFamilyPolicy.swift" \
    "$ROOT/Feather/Utilities/ZagPairingLaunchCoordinator.swift" \
    "$ROOT/Feather/Utilities/ZagRPPairingLaunchService.swift" \
    "$ROOT/Feather/Utilities/ZagDeviceLink.swift" "$ROOT/Feather/Utilities/ZagVPNConfiguration.swift" \
    "$ROOT/scripts/ZagPairingLaunchServiceTests.swift" -o "$WORK/service-tests"
"$WORK/service-tests"
python3 - "$ROOT" <<'PY'
from pathlib import Path
import sys
root = Path(sys.argv[1])
policy = (root / 'Feather/Utilities/ZagOnboardingPolicy.swift').read_text()
coordinator = (root / 'Feather/Utilities/ZagPairingLaunchCoordinator.swift').read_text()
app = (root / 'Feather/FeatherApp.swift').read_text()
welcome = (root / 'Feather/Views/Onboarding/ZagOnboardingView.swift').read_text()
progress = (root / 'Feather/Utilities/ZagOnboardingProgress.swift').read_text()
assert all(token not in policy + coordinator for token in ['UserDefaults', 'AppStorage', 'beginInstallation', 'onboardingState'])
# Onboarding is shown once; a finished or adopted installation enters main
# through the same process-local skip as "Continue Without Pairing".
assert 'if !onboardingComplete {' in app and 'launch.startIfNeeded()' in app
assert 'ZagOnboardingProgress.adoptExistingInstallation()' in app
assert app.count('if !launch.policy.canEnterMain { launch.skip() }') == 1
assert 'if onboardingComplete && !launch.policy.canEnterMain { launch.skip() }' in app
assert 'launch.enqueue(url)' in app and 'launch.takeURLs()' in app
assert 'pairingFileExists' not in welcome + progress and 'onboardingState' not in app
assert 'InstallationView()' in welcome and 'launch.policy.status == .invalid' in app
assert 'ZagPairingLaunchCoordinator' not in welcome
print('PASS: app integration has no persisted/file-existence bypass; setup, retry and deferred URL gate remain connected')

# Saved pairing opens main, but launch state never authorises device operations.
import re
assert 'if case .reachable = model.service { return true }' in app
assert 'launch.serviceReachabilityChanged(reachable)' in app
assert 'guard reachable != lastServiceReachable else { return }' in coordinator
assert 'if tunnel == .operational { launch.connectionAvailable() }' not in app
assert '.zagPairingRepairPrompt()' in app
prompt = (root / 'Feather/Views/Settings/ZagPairingRepairPrompt.swift').read_text()
assert 'verification == .invalid' in prompt and 'InstallationView()' in prompt
assert all(t not in prompt for t in ['forgetPairing', 'removeItem', 'ZagLocalPairingRemoval'])
assert 'status = .verified' not in policy.split('func setupSucceeded')[0].split('func receive')[0]
# Distinguish the launch policy from the native core's hasSavedPairing
# prerequisite. The latter checks actual local credentials; it is not the
# onboarding presentation flag and never replaces native Pair-Verify.
users = [str(f.relative_to(root)) for f in (root / 'Feather').rglob('*.swift')
         if re.search(r'\b(canEnterMain|isPairingVerified|launch\.policy|policy\s*\.\s*hasSavedPairing|ZagOnboardingPolicy|ZagPairingLaunchCoordinator)\b', f.read_text())]
assert sorted(users) == ['Feather/FeatherApp.swift', 'Feather/Utilities/ZagOnboardingPolicy.swift',
                         'Feather/Utilities/ZagPairingLaunchCoordinator.swift', 'Feather/Utilities/ZagRPPairingLaunchService.swift'], users
# RPPairing keeps its credential check; iOS 16 checks the lockdown record.
assert 'return !localPairingCleanupPending && Self.savedPairing.hasCredentials' in (root / 'Feather/RPPairing/ZagRPPairingCore.swift').read_text()
assert 'if transport.isLegacy { return legacyRecord != nil }' in (root / 'Feather/RPPairing/ZagRPPairingCore.swift').read_text()
assert 'launch.setSceneActive(phase == .active)' in app
assert 'guard sceneActive, pendingSetupSuccess else { return }' in coordinator
core = (root / 'Feather/RPPairing/ZagRPPairingCore.swift').read_text()
assert core.count('guard pairingFileExists else') >= 5 and 'guard !localPairingCleanupPending' in core
print('PASS: saved pairing opens main only; device operations keep native live verification; repair never deletes')
PY

python3 - "$ROOT" <<'PY'
from pathlib import Path
import sys
root = Path(sys.argv[1])
w = (root / 'Feather/Views/Onboarding/ZagOnboardingView.swift').read_text()
for copy in ['Initial Setup', 'Your repositories', 'Altstore compatible sources.', 'Own certificate or free Apple IDs.', 'No computer needed.', 'Use a .p12 and .mobileprovision. Apps last as long as the certificate.', 'Sign with free Apple IDs. Apps renew every 7 days, up to 3 at a time.', 'Zag Store is ready!', 'on a computer with Zag Loader']:
    assert copy in w, copy
assert w.count('"Set up later"') == 3
# Zag VPN step: before pairing, honest about what it is, handles refusal.
progress = (root / 'Feather/Utilities/ZagOnboardingProgress.swift').read_text()
assert 'case welcome, signing, account, vpn, pairing, done' in progress
assert 'Not a privacy VPN' in w and 'model.requestVPNPermission()' in w and 'model.deferVPN()' in w and 'model.vpnDenied' in w
assert 'LocalDevVPN' not in w and 'Shortcut' not in w
app = (root / 'Feather/FeatherApp.swift').read_text()
assert '!ZagOnboardingProgress.vpnIntroduced' in app and 'setupGuide = .vpn' in app
assert 'Set up later in Settings' not in w
assert 'Welcome to Zag Store' not in w
assert 'lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)' in w
h = (root / 'Feather/Utilities/ZagIdentityHandoff.swift').read_text()
assert 'Authorise Signing Identity' in h and 'Authorize Signing Identity' not in h
assert 'authorised && handoff.message != nil' not in h
assert 'if setupComplete { return "Signing Setup Complete" }' in h
assert 'handoff.identityImported && handoff.setupAcknowledged && pairingReceiver.installationVerified' in h
assert 'if handoff.identityImported && handoff.setupAcknowledged { return ("checkmark.seal.fill", .success) }' in h
assert 'Text("Discover, sign and install apps")' in w
assert 'Text("from your favourite repositories")' in w
assert '.alignmentGuide(.listRowSeparatorLeading) { _ in 0 }' in h
apps = (root / 'Feather/Views/TabView/Bars/ZagAppsTabIcon.swift').read_text()
dock = (root / 'Feather/Views/TabView/VariedTabbarView.swift').read_text()
assert 'UIColor.systemGray.resolvedColor(with: traits)' in apps
assert 'items.normal.iconColor = .systemGray' in dock
assert '.renderingMode(.original)' in apps
print('PASS: compact onboarding copy and truthful signing header')
PY
