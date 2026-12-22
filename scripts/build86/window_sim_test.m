// Build 86: creates real DecoratedAppSceneViewController windows the way an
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
        check([vc.navigationItem.leftBarButtonItem.customView.accessibilityIdentifier isEqual:@"zag-window-title"], [label stringByAppendingString:@": title chip in the bar"]);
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
    emit(failures ? @"RESULT FAIL" : @"RESULT PASS");
    exit(failures ? 1 : 0);
}
@end

int main(int argc, char *argv[]) { @autoreleasepool { return UIApplicationMain(argc, argv, nil, NSStringFromClass(TestDelegate.class)); } }
