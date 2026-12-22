from pathlib import Path
import sys
r=Path(sys.argv[1])/"ZagContainers/LiveContainer/LiveContainerSwiftUI/MultitaskSupport"
w=(r/"DecoratedAppSceneViewController.m").read_text()
# Build 88: traffic lights (standalone) and the tools group in one capsule, laid out by the bar.
chrome=w[w.index("// Build 88: two groups at the window's edges"):w.index('capsule.accessibilityIdentifier = @"zag-window-controls";')]
assert all(x in chrome for x in ['symbol:@"xmark"', 'symbol:@"minus"', 'symbol:@"plus"', '[ZagWindowChrome toolsViewFor:self]'])
g=w[w.index("- (UIView *)zagGlassCapsuleWithContent:"):w.index("- (void)traitCollectionDidChange:")]
assert "capsule.layer.cornerRadius = 22" in g and "kCACornerCurveContinuous" in g
assert g.index("UIAccessibilityIsReduceTransparencyEnabled()") < g.index("@available(iOS 26.0, *)") < g.index("UIBlurEffectStyleSystemThinMaterial")
assert "UIGlassEffectStyleRegular" in g and "glass.interactive = YES" in g and "UIColor.secondarySystemBackgroundColor" in g
assert "UIAccessibilityReduceTransparencyStatusDidChangeNotification" in g and "material.userInteractionEnabled = NO" in g
assert not any(x in g for x in ["systemYellowColor","systemGreenColor","systemRedColor"])
# Build 88: the traffic-light colours are intended (the user's design); no ".circle" symbols.
assert all(x in chrome for x in ["systemRedColor","systemYellowColor","systemGreenColor"]) and ".circle" not in chrome
m=w[w.index("- (void)zagToggleMaximized {"):w.index("- (void)maximizeWindow {")]
assert m.index("self.isMaximized = expanding;") < m.index("self.view.frame = target;") < m.index("[self.appSceneVC updateFrameWithSettingsBlock:")
assert "target = safe;" in m and "[self updateOriginalFrame]" in m and "CGRectIsEmpty(frame)" in m
assert "self.resizeHandle.userInteractionEnabled = !expanding;" in m
# Build 87: the icon and label switch through one helper (button and bar both).
assert "[self zagShowMaximizeState:expanding];" in m
h=w[w.index("- (void)zagShowMaximizeState:(BOOL)maximized {"):]
h=h[:h.index("\n}\n")]
assert '@"square.on.square" : @"plus"' in h and "arrow." not in h   # Build 88: no diagonal arrows
assert "self.view.frame" not in m[m.index("[self.appSceneVC updateFrameWithSettingsBlock:"):]
# Build 85: integrated bar hides only in full screen, where the pill replaces it.
assert "BOOL hideWindowBar = LCSharedUtils.isIntegratedZagStore ? self.isMaximized" in w
assert "moveGesture.cancelsTouchesInView = NO;" in w
assert "if ([v isKindOfClass:UIControl.class]) return NO;" in w
assert "if (LCSharedUtils.isIntegratedZagStore) {\n        [self zagToggleMaximized];\n        return;" in w
print("PASS: dedicated neutral Zag chrome, 44-point actions, no drag cancellation, direct frame before guest resize, always-visible controls")

# Build 85 (design 05a/05b): options open the panel; full screen keeps one pill.
# Build 88: the signature-Z sliders in the tools group open the panel directly.
assert 'ZagWindowChrome.showOptions(for: window)' in (r.parent/"Zag/ZagWindowChromeBridge.swift").read_text()
assert '[ZagWindowChrome showOptionsFor:self]' in w and '[ZagWindowChrome pillFor:self]' in w
assert 'self.zagPill.hidden = !self.isMaximized;' in w
b=(r.parent/"Zag/ZagWindowChromeBridge.swift").read_text()
# Build 88: the pill has the traffic lights (Close, Minimise, Restore) and the
# tools group; its sliders open the panel (layouts, including Compact, and scale).
assert "showOptions(for: vc)" in b and "window?.minimizeWindow()" in b and "window?.zagCloseWindow()" in b and "zagApplyWindowPreset" in b
print("PASS: Build 85 window options panel and full-screen pill wired")
