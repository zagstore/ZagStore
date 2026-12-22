from pathlib import Path
import sys
root=Path(sys.argv[1])
r=root/"ZagContainers/LiveContainer/LiveContainerSwiftUI"
model=(r/"Models/LCAppModel.swift").read_text()
utils=(r/"Utilities/LCUtils.m").read_text()
s=utils[utils.index("+ (void)launchIntegratedGuest:"):utils.index("#pragma mark Code signing")]
assert "NSUserDefaults" not in s and "launcher.view.center" not in s and "launchURL:url" in s
assert "LCSharedUtils.zagContainersHostAllowed" in s
assert "LCUtils.launchIntegratedGuest" in model
assert model.index("try await ZagGuestLaunchCopy.prepareForLaunch(bundleName: bundle)") < model.index("LCUtils.launchIntegratedGuest")
assert "if !integrated {" in model and "profileID: profile, launchURL: urlStr" in model
scene=(r/"MultitaskSupport/AppSceneViewController.m").read_text()
assert "LCSharedUtils.isIntegratedZagStore ? launchURL :" in scene
assert 'LCSharedUtils.isIntegratedZagStore ? nil : [NSUserDefaults.standardUserDefaults stringForKey:@"launchAppUrlScheme"]' in scene
assert "zagTakePreparedGuestDigestForBundle" in scene
host=(r/"Zag/ZagHostLibrary.swift").read_text()
assert host.count('try ZagGuestSwitch.requireAdmission(bundle: bundleName)')==2
assert host.count("guard !ZagHostLibrary.profileMaintenanceActive else")>=3
d=host[host.index("static func duplicate("):host.index("private static func restoreFiles(")]
assert "try beginProfileMaintenance()" in d and "defer { profileMaintenanceActive = false }" in d
assert "try await backupFiles" in d and "try await restoreFiles" in d
assert "removeItem(at: archive)" in d and "rename(copied" in d
assert "SecItem" not in d and "removeScopedPasswords" not in d
assert 'UUID().uuidString' in host[host.index("private static func restoreFiles("):host.index("// MARK: Recovery and cleanup")]
window=(r/"MultitaskSupport/DecoratedAppSceneViewController.m").read_text()
assert "ZagStore.containerWindowMode." in window and '@"compact"' in window
views=(r/"Zag/ZagContainersView.swift").read_text()
assert "Duplicate Profile" in views and "profileWindowMenu(container)" in views and "zagClose()" in views
seal=(r.parent/"LiveContainer/Tweaks/ZagGuestBundleSeal.m").read_text()
assert seal.count("malloc(ZagHashChunk)")==1 and "CC_SHA256_Update(&context, buffer" in seal
assert "O_NOFOLLOW" in seal and "after.st_mtimespec.tv_nsec == now.st_mtimespec.tv_nsec" in seal
assert "zag-guest-bundle-seal-v1" in seal
assert "canonical v1 seal unchanged" in (root/"scripts/guest_bundle_seal_test.m").read_text()
print("PASS: explicit launch selection and profile URL, retained seal/gates, maintenance lease, clone and window options, compatible seal format (known-answer test runs on macOS)")
