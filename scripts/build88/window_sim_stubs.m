// Build 86 window test: stand-ins for what DecoratedAppSceneViewController
// reaches outside itself. The guest scene, PiP, the dock and the Swift chrome
// are replaced; the controller under test is the real source file.
#import <UIKit/UIKit.h>
#import "AppSceneViewController.h"
#import "PiPManager.h"
#import "LiveContainerSwiftUI-Swift.h"
#import "../../LiveContainer/LCSharedUtils.h"
#import "../../LiveContainer/Localization.h"
#import "../../LiveContainer/utils.h"

NSMutableArray<NSString *> *ZagTestCalls;
static void note(NSString *s) { if (!ZagTestCalls) ZagTestCalls = [NSMutableArray array]; [ZagTestCalls addObject:s]; }

@implementation AppSceneViewController
- (instancetype)initWithBundleId:(NSString*)bundleId dataUUID:(NSString*)dataUUID delegate:(id<AppSceneViewControllerDelegate>)delegate { return [self initWithBundleId:bundleId dataUUID:dataUUID delegate:delegate launchURL:nil]; }
- (instancetype)initWithBundleId:(NSString*)bundleId dataUUID:(NSString*)dataUUID delegate:(id<AppSceneViewControllerDelegate>)delegate launchURL:(NSString*)launchURL {
    self = [super initWithNibName:nil bundle:nil];
    self.bundleId = bundleId; self.dataUUID = dataUUID; self.delegate = delegate; self.scaleRatio = 1; self.isAppRunning = YES; self.pid = 4242;
    return self;
}
- (void)loadView { self.view = [UIView new]; self.contentView = [UIView new]; [self.view addSubview:self.contentView]; self.view.backgroundColor = UIColor.systemTealColor; }
- (void)setBackgroundNotificationEnabled:(bool)enabled {}
- (void)updateFrameWithSettingsBlock:(void (^)(UIMutableApplicationSceneSettings *))block { note(@"frame-settings"); }
- (void)updateSettingsWithBlock:(void (^)(UIMutableApplicationSceneSettings *))block { note(@"settings"); }
- (void)appTerminationCleanUp {}
- (void)terminate { note(@"terminate"); }
- (void)openURLScheme:(NSString *)urlString {}
- (void)handleStatusBarTapAction:(UIAction *)action {}
- (BOOL)usesHostingControllerAPI { return NO; }
+ (NSArray *)zagActiveControllers { return @[]; }
- (void)zagClose { note(@"zagClose"); }
- (BOOL)zagReadyForConcurrentLaunch { return NO; }
- (void)_performActionsForUIScene:(id)a withUpdatedFBSScene:(id)b settingsDiff:(id)c fromSettings:(id)d transitionContext:(id)e lifecycleActionType:(uint32_t)f {}
@end

@implementation PiPManager
+ (PiPManager *)shared { static PiPManager *m; if (!m) m = [PiPManager new]; return m; }
- (BOOL)isPiPWithVC:(AppSceneViewController*)vc { return NO; }
- (BOOL)isPiPWithDecoratedVC:(UIViewController*)vc { return NO; }
- (void)stopPiP {}
- (void)startPiPWithVC:(AppSceneViewController*)vc {}
- (bool)isPiP { return NO; }
@end

@implementation MultitaskDockManager
+ (MultitaskDockManager *)shared { static MultitaskDockManager *m; if (!m) { m = [MultitaskDockManager new]; m.windowHostingView = [UIView new]; } return m; }
- (void)attachWindowHost { UIWindow *w = UIApplication.sharedApplication.windows.firstObject; self.windowHostingView.frame = w.bounds; [w addSubview:self.windowHostingView]; }
- (void)addRunningApp:(NSString *)name appUUID:(NSString *)uuid view:(UIView *)view { note(@"dock-add"); }
- (void)removeRunningApp:(NSString *)uuid { note(@"dock-remove"); }
- (void)zagSessionEndedUnexpectedly:(NSString *)uuid { note(@"dock-ended"); }
- (BOOL)isCollapsed { return NO; }
@end

static UIView *sized(CGFloat w, CGFloat h, NSString *ident) { UIView *v = [[UIView alloc] initWithFrame:CGRectMake(0, 0, w, h)]; v.accessibilityIdentifier = ident; return v; }
@implementation ZagWindowChrome
+ (UIView *)toolsViewFor:(DecoratedAppSceneViewController *)vc { note(@"chrome-tools"); UIView *v = sized(92, 44, @"zag-window-tools"); UIView *icon = [[UIView alloc] initWithFrame:CGRectMake(10, 8, 28, 28)]; icon.backgroundColor = UIColor.systemOrangeColor; icon.layer.cornerRadius = 7; [v addSubview:icon]; UIImageView *s = [[UIImageView alloc] initWithImage:[UIImage imageNamed:@"zag.sliders" inBundle:NSBundle.mainBundle withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:17 weight:UIImageSymbolWeightSemibold]]]; s.tintColor = UIColor.labelColor; s.center = CGPointMake(68, 22); [v addSubview:s]; return v; }
+ (UIView *)pillFor:(DecoratedAppSceneViewController *)vc { note(@"chrome-pill"); return sized(150, 44, @"zag-window-pill"); }
+ (void)showOptionsFor:(DecoratedAppSceneViewController *)vc { note(@"chrome-options"); }
+ (UIView *)snapHintWithText:(NSString *)text { note(@"chrome-snap"); return sized(10, 10, @"zag-snap"); }
+ (UIView *)recoveryViewFor:(DecoratedAppSceneViewController *)vc name:(NSString *)name { note(@"chrome-recovery"); return sized(10, 10, @"zag-recovery"); }
+ (void)presentOverview {}
@end

@implementation LCSharedUtils
+ (BOOL)isIntegratedZagStore { return YES; }
@end
@implementation NSString (ZagWindowTest)
- (NSString *)localized { return self; }
@end
@implementation NSUserDefaults (ZagWindowTest)
+ (instancetype)lcUserDefaults { return NSUserDefaults.standardUserDefaults; }
+ (instancetype)lcSharedDefaults { return NSUserDefaults.standardUserDefaults; }
@end
@implementation ZagWindowGeometryBridge
+ (void)saveFrame:(CGRect)frame available:(CGRect)available maximized:(BOOL)maximized profile:(NSString *)profile { note(@"geometry-save"); }
+ (BOOL)restoreFrame:(CGRect *)frame maximized:(BOOL *)maximized available:(CGRect)available profile:(NSString *)profile { return NO; }
+ (void)forgetProfile:(NSString *)profile {}
@end
@implementation MultitaskRelaunchManager
+ (void)scheduleRelaunchIfNeededWithBundleId:(NSString *)bundleId dataUUID:(NSString *)dataUUID isManualTermination:(BOOL)manual {}
@end
