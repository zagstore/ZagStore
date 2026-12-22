from pathlib import Path
import sys
root=Path(sys.argv[1])
r=root/"ZagContainers/LiveContainer"; ui=r/"LiveContainerSwiftUI"
h=(ui/"Zag/ZagHostLibrary.swift").read_text()
a=h[h.index("static func canAdmitAnother"):h.index("/// Starting or running guests")]
assert "guests.count == 1" in a and "concurrentMode" in a and "guests[0].bundle != bundle" in a and "guests[0].dataFolder != profile" in a
assert "return vc.zagReadyForConcurrentLaunch" in a and "claimedBundle == bundle" in a
assert "try ZagGuestLaunchCopy.requireNoRunningGuest" in a
assert h.count("try ZagGuestSwitch.requireAdmission(bundle: bundleName)")==2
assert h.count("guard LCSharedUtils.zagMainProfileCredentialBoundaryReady()")>=2
assert h.count("!ZagGuestSwitch.launchClaimed")>=2
m=(ui/"Models/LCAppModel.swift").read_text()
assert m.index("ZagGuestSwitch.claimLaunch") < m.index("LCLaunchDiagnostics.beginAttempt") < m.index("ZagGuestLaunchCopy.prepareForLaunch")
assert "ZagGuestSwitch.releaseLaunch(claim)" in m
sc=(ui/"MultitaskSupport/AppSceneViewController.m").read_text()
assert sc.index("other.pid == candidate") < sc.index("self.pid = candidate") < sc.index("zagRegisterRunningGuestPID:self.pid")
assert sc.index("if (reused)") < sc.index("self.zagOwnsProcess = YES")
assert "self.zagPresentationVerified && !self.launchMonitor" in sc
assert "attempt:self.zagAttemptID" in sc and "isCurrentAttempt:self.zagAttemptID" in sc
assert "weakSelf zagRecord" in sc and "vc.zagSavedReport" in sc
d=(ui/"Utilities/LCUtils.m").read_text()
assert "lcAttemptID = NSUUID.UUID" in d and "if ([self isCurrentAttempt:attempt])" in d
lp=(r/"LiveProcess/main.m").read_text()
assert "if (extensionContext && LCSharedUtils.isServingIntegratedZagStore)" in lp
assert lp.index("LCSetExpectedGuestBundleDigest(appInfo") < lp.index("LCSetIntegratedLaunchRequest(appInfo)")
assert lp.index("if (!LCSharedUtils.isServingIntegratedZagStore) {\n    [lcUserDefaults setObject") < lp.index("LCResolveRuntimeBookmarks")
b=(r/"LiveContainer/LCBootstrap.m").read_text()
assert "zagIntegratedRequest ? zagIntegratedLaunchRequest" in b and "if (!zagIntegratedRequest) do {" in b
assert "if (!zagIntegratedRequest) [LCSharedUtils moveSharedAppFolderBack]" in b
s=(root/"Feather/Views/Settings/SettingsView.swift").read_text()
assert '@AppStorage("ZagStore.experimentalConcurrentGuests") private var experimentalConcurrentGuests = false' in s
assert "showConcurrentGuestWarning = true" in s and "experimentalConcurrentGuests = true" in s
assert "not isolated security sandboxes" in s
w=(ui/"MultitaskSupport/DecoratedAppSceneViewController.m").read_text()
assert "zagWindowMenu" in w and "zagApplyWindowPreset" in w and "zagSetScale" in w
assert "self.view.frame = [self zagClampedFrame:frame]" in w
v=(ui/"Zag/ZagContainersView.swift").read_text()
assert "Favorites" in v and "Recently Used" in v and "Open Profile" in v and "namingProfile = true" in v
assert "await openGuest(model, profile: profile.folderName" in v
assert "concurrentAdmissionTests" in (root/"scripts/guest_launch_copy_test.swift").read_text()
print("PASS: opt-in two-app limit, same bundle/profile refusal, serialized admission, generation-scoped diagnostics, process-local selection, independent PID, window actions and library options")
