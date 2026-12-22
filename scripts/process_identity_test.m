// Built by scripts/test_runtime_security.py together with the real identity
// code extracted from LiveContainer/LCSharedUtils.m. The binary is placed in a
// fake Host.app or Host.app/PlugIns/LiveProcess.appex; the guest bundle swap is
// simulated by replacing +[NSBundle mainBundle], as overwriteMainNSBundle does.
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
@interface LCSharedUtils : NSObject
+ (NSString *)certificatePassword;
+ (BOOL)isIntegratedZagStore;
+ (BOOL)isServingIntegratedZagStore;
+ (BOOL)isExtensionProcess;
@end
static NSBundle *guestBundle;
static NSBundle *swappedMainBundle(id self, SEL _cmd) { return guestBundle; }
int main(int argc, char **argv) { @autoreleasepool {
    // argv[1]: expected "store" | "liveprocess" | "standalone"; argv[2]: guest bundle path
    NSString *role = @(argv[1]);
    guestBundle = [NSBundle bundleWithPath:@(argv[2])];
    int failures = 0;
    void (^check)(BOOL, NSString *) = ^(BOOL ok, NSString *label) {
        printf("%s %s: %s\n", ok ? "ok  " : "FAIL", role.UTF8String, label.UTF8String);
    };
    #define CHECK(cond, label) do { BOOL _ok = (cond); check(_ok, label); if (!_ok) failures++; } while (0)
    for (int phase = 0; phase < 2; phase++) {
        NSString *when = phase == 0 ? @"before guest swap" : @"after guest swap";
        if (phase == 1) {
            method_setImplementation(class_getClassMethod(NSBundle.class, @selector(mainBundle)), (IMP)swappedMainBundle);
            CHECK([NSBundle.mainBundle.bundleIdentifier isEqualToString:@"app.zagstore.ios.guest"], @"swap simulated (main bundle is the guest)");
        }
        if ([role isEqualToString:@"liveprocess"]) {
            CHECK(LCSharedUtils.isExtensionProcess, [when stringByAppendingString:@": still the extension process"]);
            CHECK(LCSharedUtils.isServingIntegratedZagStore, [when stringByAppendingString:@": serving the integrated Store"]);
            CHECK(!LCSharedUtils.isIntegratedZagStore, [when stringByAppendingString:@": never the Store itself, whatever the guest claims"]);
            CHECK(LCSharedUtils.certificatePassword == nil, [when stringByAppendingString:@": signing password unavailable"]);
        } else if ([role isEqualToString:@"store"]) {
            CHECK(!LCSharedUtils.isExtensionProcess && LCSharedUtils.isIntegratedZagStore, [when stringByAppendingString:@": integrated Store"]);
            CHECK(!LCSharedUtils.isServingIntegratedZagStore, [when stringByAppendingString:@": not LiveProcess"]);
            CHECK(LCSharedUtils.certificatePassword == nil, [when stringByAppendingString:@": signing password withheld from the runtime"]);
        } else {
            CHECK(!LCSharedUtils.isIntegratedZagStore && !LCSharedUtils.isServingIntegratedZagStore, [when stringByAppendingString:@": standalone host"]);
            CHECK([LCSharedUtils.certificatePassword isEqualToString:@"standalone-secret"], [when stringByAppendingString:@": upstream behaviour kept"]);
        }
    }
    printf("%s\n", failures ? "RESULT FAIL" : "RESULT PASS");
    return failures ? 1 : 0;
}}
