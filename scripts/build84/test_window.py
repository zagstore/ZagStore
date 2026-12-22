from pathlib import Path
import sys
r=Path(sys.argv[1])
p=r/"ZagContainers/LiveContainer/LiveContainerSwiftUI"
w=(p/"MultitaskSupport/DecoratedAppSceneViewController.m").read_text()
assert "ZagStore.containersFullScreen" in w
assert "[self zagInitialWindowFrame]" in w
assert "window.safeAreaInsets" in w
assert "CGRectGetMaxX(safe) - w" in w and "CGRectGetMaxY(safe) - h" in w
assert "MAX(MIN(300.0, width), w)" in w and "MAX(MIN(240.0, height), h)" in w
# Build 88: 44 pt per traffic light; the tools capsule is 92 pt (two 44 pt targets).
assert "constraintEqualToConstant:44 * 3" in w and "zagGlassCapsuleWithContent:tools width:92" in w and "constraintEqualToConstant:44" in w
assert "initWithArrangedSubviews:@[close, minimize, self.zagMaximizeControl]" in w
assert "CGRectMake(0, 0, width, 44)" in w
assert "if (!self.navigationBar || LCSharedUtils.isIntegratedZagStore) return;" in w
assert w.count("[self zagClampedFrame:")>=5
settings=(r/"Feather/Views/Settings/SettingsView.swift").read_text()
assert '@AppStorage("ZagStore.containersFullScreen")' in settings
assert 'if ZagContainerHandoff.supportsContainers && containersEnabled {' in settings
model=(p/"Models/LCAppModel.swift").read_text()
assert model.index("guest-sign-check-begin") < model.index("try await signApp(force: false)") < model.index("guest-sign-check-end")
host=(p/"Zag/ZagHostLibrary.swift").read_text()
assert host.index("guest-copy-preparing")<host.index("guest-copy-prepared")
assert "Task.detached(priority: .userInitiated)" in host
assert host.count("requireNoRunningGuest")>=2 and host.count("try ZagGuestSwitch.requireAdmission(bundle: bundleName)")==2
lib=(r/"Feather/Views/Library/LibraryView.swift").read_text()
assert lib.count("pageVisibility: $_searchPageVisible")==2
assert 'recoveryPrompt: ZagAppLanguage.localized("Guest Apps and More")' in lib
print("PASS: adaptive safe frame, measured controls, private preference, launch stage timings and bounded admission; search ownership")
