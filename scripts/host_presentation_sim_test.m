// Built by scripts/test_runtime_security.py for the iOS simulator. The check
// (LCViewDrawsAt, LCViewCovering and -hostPresentationProblem:) is extracted
// verbatim from AppSceneViewController.m into PresentationCheck below. The view
// tree reproduces the integrated Store's decorated guest window: guest view at
// index 0, upstream's empty content views stacked above it, navigation bar and
// resize handle, inside the window host in the key window.
#import <UIKit/UIKit.h>

@interface PresentationCheck : NSObject
@property(nonatomic) UIView *contentView, *view, *launchStatusView;
- (NSString *)hostPresentationProblem:(NSString **)geometry;
@end
@implementation PresentationCheck
LCTEST_PRESENTATION_CHECK
@end

static int failures;
static void check(BOOL ok, NSString *label) { printf("%s %s\n", ok ? "ok  " : "FAIL", label.UTF8String); if (!ok) failures++; }

int main(int argc, char **argv) { @autoreleasepool {
    UIWindow *window = [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, 402, 874)];
    window.hidden = NO;
    UIView *store = [[UIView alloc] initWithFrame:window.bounds]; store.backgroundColor = UIColor.systemBackgroundColor;
    [window addSubview:store];
    UIView *host = [[UIView alloc] initWithFrame:window.bounds];          // VirtualWindowsHostView
    [window addSubview:host];
    UIView *decorated = [[UIView alloc] initWithFrame:CGRectMake(20, 120, 360, 560)];
    decorated.backgroundColor = UIColor.systemBackgroundColor; decorated.clipsToBounds = YES;
    [host addSubview:decorated];
    UIView *sceneVCView = [[UIView alloc] initWithFrame:CGRectMake(0, 44, 360, 516)];
    UIView *hosted = [[UIView alloc] initWithFrame:sceneVCView.bounds];   // _UISceneHostingView stand-in
    [sceneVCView addSubview:hosted];
    UIView *fixed = [[UIView alloc] initWithFrame:CGRectMake(0, 44, 360, 516)];
    UIView *emptyContent = [[UIView alloc] initWithFrame:fixed.bounds];
    [fixed addSubview:emptyContent];
    UINavigationBar *bar = [[UINavigationBar alloc] initWithFrame:CGRectMake(0, 0, 360, 44)];
    UIView *resize = [[UIView alloc] initWithFrame:CGRectMake(316, 516, 44, 44)]; resize.backgroundColor = UIColor.grayColor;
    [decorated addSubview:fixed]; [decorated addSubview:bar]; [decorated addSubview:resize];
    [decorated insertSubview:sceneVCView atIndex:0];                         // as DecoratedAppSceneViewController does
    UIView *dock = [[UIView alloc] initWithFrame:CGRectMake(330, 400, 60, 60)]; dock.backgroundColor = UIColor.whiteColor;
    [window addSubview:dock];                                                // the floating dock tile

    PresentationCheck *c = [PresentationCheck new];
    c.contentView = hosted; c.view = sceneVCView;
    NSString *geometry = nil, *problem = nil;

    UIView *hit = [window hitTest:[hosted convertPoint:CGPointMake(180, 258) toView:window] withEvent:nil];
    check(hit == emptyContent, [NSString stringWithFormat:@"layout reproduces Build 64: the Store hit test lands on the empty %@ above the guest", NSStringFromClass(hit.class)]);
    problem = [c hostPresentationProblem:&geometry];
    check(problem == nil, [NSString stringWithFormat:@"visible guest window: presentation verified (%@)", problem ?: @"no problem"]);
    check([geometry containsString:@"drawn above it at centre: nothing"] && [geometry containsString:@"information only"], @"geometry records the cover check and the hit test as information");

    UIView *sheet = [[UIView alloc] initWithFrame:window.bounds]; sheet.backgroundColor = [UIColor colorWithWhite:0 alpha:0.4];
    [window addSubview:sheet];
    problem = [c hostPresentationProblem:&geometry];
    check([problem isEqualToString:@"it is covered by UIView"], [NSString stringWithFormat:@"Store sheet drawn above the guest: reported (%@)", problem]);
    [sheet removeFromSuperview];

    UILabel *overlay = [[UILabel alloc] initWithFrame:CGRectMake(0, 200, 360, 120)]; overlay.text = @"Starting"; overlay.backgroundColor = UIColor.systemBackgroundColor;
    [sceneVCView addSubview:overlay]; c.launchStatusView = overlay;
    problem = [c hostPresentationProblem:&geometry];
    check([problem isEqualToString:@"the launch status panel covers it"], [NSString stringWithFormat:@"status panel above the guest: reported (%@)", problem]);
    [overlay removeFromSuperview]; c.launchStatusView = nil;

    decorated.hidden = YES;
    problem = [c hostPresentationProblem:&geometry];
    check([problem hasSuffix:@"is hidden"], [NSString stringWithFormat:@"minimised (hidden) guest window: reported (%@)", problem]);
    decorated.hidden = NO;

    decorated.frame = CGRectMake(600, 120, 360, 560);
    problem = [c hostPresentationProblem:&geometry];
    check([problem isEqualToString:@"it has no usable on-screen area"], [NSString stringWithFormat:@"window off screen: reported (%@)", problem]);
    decorated.frame = CGRectMake(20, 120, 360, 560);

    [sceneVCView removeFromSuperview];
    problem = [c hostPresentationProblem:&geometry];
    check([problem isEqualToString:@"the guest view is not in any window"], [NSString stringWithFormat:@"detached guest view: reported (%@)", problem]);
    [decorated insertSubview:sceneVCView atIndex:0];
    check([c hostPresentationProblem:&geometry] == nil, @"reattached: verified again");

    printf("%s\n", failures ? "RESULT FAIL" : "RESULT PASS");
    return failures ? 1 : 0;
}}
