// Stand-in for LiveContainerSwiftUI-Swift.h: only the Swift classes the
// window controller calls (dock and Build 85 chrome).
#import <UIKit/UIKit.h>
@class DecoratedAppSceneViewController;
@interface MultitaskDockManager : NSObject
@property (class, nonatomic, readonly) MultitaskDockManager *shared;
@property (nonatomic, strong) UIView *windowHostingView;
@property (nonatomic, readonly) BOOL isCollapsed;
- (void)attachWindowHost;
- (void)addRunningApp:(NSString *)name appUUID:(NSString *)uuid view:(UIView *)view;
- (void)removeRunningApp:(NSString *)uuid;
- (void)zagSessionEndedUnexpectedly:(NSString *)uuid;
@end
@interface ZagWindowChrome : NSObject
+ (UIView *)toolsViewFor:(DecoratedAppSceneViewController *)vc;
+ (UIView *)pillFor:(DecoratedAppSceneViewController *)vc;
+ (void)showOptionsFor:(DecoratedAppSceneViewController *)vc;
+ (UIView *)snapHintWithText:(NSString *)text;
+ (UIView *)recoveryViewFor:(DecoratedAppSceneViewController *)vc name:(NSString *)name;
+ (void)presentOverview;
@end
@interface ZagWindowGeometryBridge : NSObject
+ (void)saveFrame:(CGRect)frame available:(CGRect)available maximized:(BOOL)maximized profile:(NSString *)profile;
+ (BOOL)restoreFrame:(CGRect *)frame maximized:(BOOL *)maximized available:(CGRect)available profile:(NSString *)profile;
+ (void)forgetProfile:(NSString *)profile;
@end
@interface MultitaskRelaunchManager : NSObject
+ (void)scheduleRelaunchIfNeededWithBundleId:(NSString *)bundleId dataUUID:(NSString *)dataUUID isManualTermination:(BOOL)manual;
@end
