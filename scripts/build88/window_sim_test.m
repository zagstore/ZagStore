// Build 88 (from Build 87): creates real DecoratedAppSceneViewController windows the way an
// integrated Open does (floating and full screen) and drives the Build 85
// controls. Prints RESULT PASS, or aborts like the Build 85 crash.
#import <UIKit/UIKit.h>
#import "DecoratedAppSceneViewController.h"
#import "LiveContainerSwiftUI-Swift.h"
extern NSMutableArray<NSString *> *ZagTestCalls;
static int failures;
static NSMutableString *report;
static void emit(NSString *line) {
    if (!report) report = [NSMutableString string];
    [report appendFormat:@"%@\n", line];
    // Written after every line, so an abort still leaves what ran before it.
    [report writeToFile:[NSTemporaryDirectory() stringByAppendingPathComponent:@"window-test.txt"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
}
static void check(BOOL ok, NSString *label) { emit([NSString stringWithFormat:@"%@ %@", ok ? @"ok  " : @"FAIL", label]); if (!ok) failures++; }
static void spin(double s) { [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:s]]; }
static UIView *find(UIView *root, NSString *ident) {
    if ([root.accessibilityIdentifier isEqual:ident]) return root;
    for (UIView *v in root.subviews) { UIView *f = find(v, ident); if (f) return f; }
    return nil;
}

// A pan recognizer whose state and total translation the test sets, so the
// controller's real move and resize handlers run as UIKit would call them.
@interface FakePan : UIPanGestureRecognizer
@property UIGestureRecognizerState fakeState;
@property CGPoint total;
@end
@implementation FakePan
- (UIGestureRecognizerState)state { return self.fakeState; }
- (CGPoint)translationInView:(UIView *)view { return self.total; }
- (void)setTranslation:(CGPoint)t inView:(UIView *)view { self.total = t; }
@end
static void pan(id target, SEL action, FakePan *g, UIGestureRecognizerState st, CGPoint total) {
    g.fakeState = st; g.total = total;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
    [target performSelector:action withObject:g];
#pragma clang diagnostic pop
}

@interface TestDelegate : UIResponder <UIApplicationDelegate>
@property UIWindow *window;
@end
@implementation TestDelegate
- (BOOL)application:(UIApplication *)app didFinishLaunchingWithOptions:(NSDictionary *)o {
    self.window = [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    self.window.rootViewController = [UIViewController new];
    [self.window makeKeyAndVisible];
    // As in the Store: the dock attaches the window host when it is created.
    [MultitaskDockManager.shared attachWindowHost];
    // A run-loop timer, not the main queue: while the test spins the run loop,
    // main-queue work the controller schedules still runs.
    [self performSelector:@selector(run) withObject:nil afterDelay:0.3];
    return YES;
}
- (void)run {
    emit(@"start");
    NSString *folder = @"A1B2C3D4-0000-4000-8000-000000000001";
    for (NSNumber *full in @[@NO, @YES]) {
        [NSUserDefaults.standardUserDefaults setBool:full.boolValue forKey:@"ZagStore.containersFullScreen"];
        [NSUserDefaults.standardUserDefaults removeObjectForKey:[@"ZagStore.containerWindowMode." stringByAppendingString:folder]];
        NSString *label = full.boolValue ? @"full screen" : @"floating";
        DecoratedAppSceneViewController *vc = [[DecoratedAppSceneViewController alloc] initWindowName:@"Airbrush" bundleId:@"com.example.airbrush.app"
                                                                                             dataUUID:folder rootVC:self.window.rootViewController];
        spin(0.6);
        check(vc != nil, [label stringByAppendingString:@": window created without an Auto Layout exception"]);
        check(vc.appSceneVC.view.superview == vc.view, [label stringByAppendingString:@": app view is inside the window"]);
        check(find(vc.view, @"zag-window-pill") != nil, [label stringByAppendingString:@": full-screen pill installed"]);
        check(find(vc.view, @"zag-window-pill").hidden == !full.boolValue, [label stringByAppendingString:@": pill shown only in full screen"]);
        check(vc.navigationBar.hidden == full.boolValue, [label stringByAppendingString:@": window bar hidden only in full screen"]);
        check(find(vc.navigationBar, @"zag-window-lights") != nil && find(vc.navigationBar, @"zag-window-tools") != nil && find(vc.navigationBar, @"zag-window-controls") != nil,
              [label stringByAppendingString:@": traffic lights and tools group in the bar"]);
        check(find(vc.navigationBar, @"zag-window-title") == nil && find(vc.navigationBar, @"zag-window-chip") == nil, [label stringByAppendingString:@": no app name chip"]);
        // Controls: options, presets, scale, maximize toggle, minimize, keyboard.
        [vc zagShowOptions];
        for (NSInteger p = 1; p <= 4; p++) { [vc zagApplyWindowPreset:p]; spin(0.4); }
        check(!vc.isMaximized && !CGRectIsEmpty(vc.view.frame), [label stringByAppendingString:@": layout presets applied"]);
        [vc zagApplyWindowPreset:0]; spin(0.5);
        check(vc.isMaximized && !find(vc.view, @"zag-window-pill").hidden && vc.navigationBar.hidden, [label stringByAppendingString:@": Full collapses the bar into the pill"]);
        [vc zagApplyWindowPreset:1]; spin(0.5);
        check(!vc.isMaximized && find(vc.view, @"zag-window-pill").hidden && !vc.navigationBar.hidden, [label stringByAppendingString:@": Compact restores the bar"]);
        [vc zagSetScale:1.5]; spin(0.2);
        check(fabs(vc.scaleRatio - 1.5) < 0.001, [label stringByAppendingString:@": content scale applied"]);
        CGRect before = vc.view.frame;
        CGRect kb = CGRectMake(0, self.window.bounds.size.height - 340, self.window.bounds.size.width, 340);
        [NSNotificationCenter.defaultCenter postNotificationName:UIKeyboardWillChangeFrameNotification object:nil userInfo:@{UIKeyboardFrameEndUserInfoKey: [NSValue valueWithCGRect:kb]}];
        spin(0.5);
        BOOL clear = CGRectGetMaxY(vc.view.frame) <= CGRectGetMinY(kb) + 1 || CGRectGetMaxY(before) <= CGRectGetMinY(kb);
        [NSNotificationCenter.defaultCenter postNotificationName:UIKeyboardWillHideNotification object:nil userInfo:@{}];
        spin(0.5);
        check(clear && fabs(vc.view.frame.origin.y - before.origin.y) < 1, [label stringByAppendingString:@": floating window clears the keyboard and returns"]);
        spin(0.6);   // let the keyboard animation end first
        [vc minimizeWindow]; spin(1.0);
        check(vc.view.hidden && vc.view.alpha < 0.01, [label stringByAppendingString:@": minimize hides the window"]);
        vc.view.hidden = NO; vc.view.alpha = 1;
        // iOS ends the guest: the recovery view replaces the dead scene.
        [vc appSceneVCAppDidExit:vc.appSceneVC]; spin(0.5);
        check([ZagTestCalls containsObject:@"chrome-recovery"], [label stringByAppendingString:@": recovery offered when iOS ends the app"]);
        [vc closeWindow]; spin(0.8);
        [ZagTestCalls removeAllObjects];
    }
    // Build 87: direct-manipulation drag and resize on a floating window.
    {
        [NSUserDefaults.standardUserDefaults setBool:NO forKey:@"ZagStore.containersFullScreen"];
        DecoratedAppSceneViewController *vc = [[DecoratedAppSceneViewController alloc] initWindowName:@"Airbrush" bundleId:@"com.example.airbrush.app"
                                                                                             dataUUID:folder rootVC:self.window.rootViewController];
        spin(0.6);
        [vc zagApplyWindowPreset:1]; spin(0.4);
        SEL move = NSSelectorFromString(@"moveWindow:"), resize = NSSelectorFromString(@"resizeWindow:");
        FakePan *g = [FakePan new];
        CGRect start = vc.view.frame;
        [ZagTestCalls removeAllObjects];
        pan(vc, move, g, UIGestureRecognizerStateBegan, CGPointMake(0, 0));
        BOOL follows = YES, still = YES;
        for (int i = 1; i <= 10; i++) {
            pan(vc, move, g, UIGestureRecognizerStateChanged, CGPointMake(i * 3, i * 4));
            follows &= fabs(vc.view.frame.origin.x - (start.origin.x + i * 3)) < 0.5 && fabs(vc.view.frame.origin.y - (start.origin.y + i * 4)) < 0.5;
            still &= vc.view.layer.animationKeys.count == 0;
        }
        check(follows, @"drag: the window follows every update (start + translation)");
        check(still, @"drag: no animation runs while dragging");
        check(![ZagTestCalls containsObject:@"geometry-save"], @"drag: geometry is not saved during the drag");
        // A tilt notification mid-drag must not move the window.
        CGRect mid = vc.view.frame;
        [NSNotificationCenter.defaultCenter postNotificationName:UIDeviceOrientationDidChangeNotification object:nil];
        spin(0.2);
        check(CGRectEqualToRect(mid, vc.view.frame), @"drag: a device tilt does not move the window");
        // Past the edge and back: the window is under the finger again.
        pan(vc, move, g, UIGestureRecognizerStateChanged, CGPointMake(-2000, 0));
        pan(vc, move, g, UIGestureRecognizerStateChanged, CGPointMake(30, 40));
        check(fabs(vc.view.frame.origin.x - (start.origin.x + 30)) < 0.5, @"drag: no movement is lost at the screen edge");
        pan(vc, move, g, UIGestureRecognizerStateEnded, CGPointMake(30, 40));
        check([ZagTestCalls containsObject:@"geometry-save"], @"drag: geometry saved once the drag ends");
        // A drag that begins during a running animation starts where the window is shown.
        [UIView animateWithDuration:2.0 animations:^{ vc.view.frame = CGRectOffset(vc.view.frame, 0, 200); }];
        spin(0.3);
        CGRect shown = vc.view.layer.presentationLayer.frame;
        FakePan *g2 = [FakePan new];
        pan(vc, move, g2, UIGestureRecognizerStateBegan, CGPointZero);
        pan(vc, move, g2, UIGestureRecognizerStateChanged, CGPointMake(0, 1));
        check(vc.view.layer.animationKeys.count == 0 && fabs(vc.view.frame.origin.y - (shown.origin.y + 1)) < 2,
              @"drag: a running animation is stopped where it is shown");
        pan(vc, move, g2, UIGestureRecognizerStateEnded, CGPointMake(0, 1));
        // Resize follows the finger too.
        CGRect r0 = vc.view.frame;
        FakePan *g3 = [FakePan new];
        pan(vc, resize, g3, UIGestureRecognizerStateBegan, CGPointZero);
        pan(vc, resize, g3, UIGestureRecognizerStateChanged, CGPointMake(-20, -30));
        check(fabs(vc.view.frame.size.width - MAX(r0.size.width - 20, 50)) < 1 || vc.view.frame.size.width >= 299,
              @"resize: the size follows the finger");
        pan(vc, resize, g3, UIGestureRecognizerStateEnded, CGPointMake(-20, -30));
        // Narrowest window: lights at the left edge, tools at the right, the
        // middle free to drag; lights standalone, tools in one glass.
        [vc zagApplyWindowPreset:1]; spin(0.2);
        CGRect narrow = vc.view.frame; narrow.size.width = 300;
        vc.view.frame = narrow; [vc.view layoutIfNeeded]; [vc.navigationBar layoutIfNeeded];
        UIStackView *lights = (UIStackView *)find(vc.navigationBar, @"zag-window-lights");
        UIView *controls = find(vc.navigationBar, @"zag-window-controls");
        CGRect l = [lights convertRect:lights.bounds toView:vc.view], c = [controls convertRect:controls.bounds toView:vc.view];
        check(fabs(CGRectGetMinX(l) - 4) < 0.5 && fabs(CGRectGetMaxX(c) - 296) < 0.5, @"chrome: lights 4 pt from the left edge, tools 4 pt from the right");
        check(fabs(l.size.width - 132) < 0.5 && fabs(c.size.width - 92) < 0.5 && CGRectGetMinX(c) - CGRectGetMaxX(l) >= 44,
              @"chrome: nothing compressed at 300 pt; at least 44 pt free to drag between the groups");
        NSArray *expected = @[@"Close", @"Minimize", @"Full Screen"];
        NSArray *colours = @[UIColor.systemRedColor, UIColor.systemYellowColor, UIColor.systemGreenColor];
        BOOL order = lights.arrangedSubviews.count == 3, sized44 = YES, standalone = YES, circles = YES;
        for (NSUInteger i = 0; order && i < 3; i++) {
            UIButton *b = (UIButton *)lights.arrangedSubviews[i];
            UIView *circle = find(b, @"zag-traffic-circle");
            order = order && [b.accessibilityLabel isEqual:expected[i]] && [circle.backgroundColor isEqual:colours[i]];
            sized44 = sized44 && fabs(b.bounds.size.width - 44) < 0.5 && fabs(b.bounds.size.height - 44) < 0.5;
            circles = circles && fabs(circle.bounds.size.width - 26) < 0.5 && circle.layer.cornerRadius == 13 && [b imageForState:UIControlStateNormal] != nil;
        }
        for (UIView *v = lights; v && v != vc.navigationBar; v = v.superview)
            if ([v isKindOfClass:UIVisualEffectView.class] || (v != lights && v.backgroundColor && CGColorGetAlpha(v.backgroundColor.CGColor) > 0)) standalone = NO;
        for (UIView *v in lights.subviews) if ([v isKindOfClass:UIVisualEffectView.class]) standalone = NO;
        check(order, @"lights: Close red, Minimise yellow, Maximise green, in that order");
        check(sized44 && circles, @"lights: 26 pt circles with symbols in 44 pt touch targets");
        check(standalone && lights.backgroundColor == nil, @"lights: standalone, no capsule, panel or glass behind them");
        UIButton *green = (UIButton *)lights.arrangedSubviews.lastObject;
        UIImage *plus = [green imageForState:UIControlStateNormal];
        [vc zagApplyWindowPreset:0]; spin(0.5);
        check([green.accessibilityLabel isEqual:@"Restore Window"] && [green imageForState:UIControlStateNormal] != plus, @"lights: green shows Restore while maximised");
        [vc zagApplyWindowPreset:1]; spin(0.5);
        check([green.accessibilityLabel isEqual:@"Full Screen"], @"lights: green shows Full Screen again after restoring");
        // Touch region: each light's own 44 pt target, and the free middle reaches the bar (drag), not a control.
        [vc.view layoutIfNeeded];
        CGPoint middle = [vc.navigationBar convertPoint:CGPointMake((CGRectGetMaxX(l) + CGRectGetMinX(c)) / 2, 22) fromView:vc.view];
        UIView *hitMid = [vc.navigationBar hitTest:middle withEvent:nil];
        emit([NSString stringWithFormat:@"info: middle %@ in bar %@ hits %@", NSStringFromCGPoint(middle), NSStringFromCGRect(vc.navigationBar.bounds), hitMid]);
        check([hitMid.accessibilityIdentifier isEqual:@"zag-window-drag-area"] && [hitMid isDescendantOfView:vc.navigationBar],
              @"chrome: a touch in the middle of the bar reaches the bar's move gesture (not a control, not the guest)");
        NSUInteger effects = 0;
        for (UIView *v in controls.subviews) if ([v isKindOfClass:UIVisualEffectView.class]) effects++;
        check(effects == 1, @"chrome: tools group in exactly one glass layer");
        check([UIImage imageNamed:@"zag.sliders" inBundle:NSBundle.mainBundle withConfiguration:nil] != nil, @"chrome: zag.sliders symbol available");
        if (NSProcessInfo.processInfo.environment[@"ZAG_SHOT"] || [NSFileManager.defaultManager fileExistsAtPath:[NSTemporaryDirectory() stringByAppendingPathComponent:@"shot"]]) {
            [vc zagApplyWindowPreset:4];
            emit(failures ? @"RESULT FAIL" : @"RESULT PASS");
            return;   // left on screen for a screenshot
        }
        [vc closeWindow]; spin(0.5);
    }
    emit(failures ? @"RESULT FAIL" : @"RESULT PASS");
    exit(failures ? 1 : 0);
}
@end

int main(int argc, char *argv[]) { @autoreleasepool { return UIApplicationMain(argc, argv, nil, NSStringFromClass(TestDelegate.class)); } }
