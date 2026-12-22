// Simulator test: Zag Store's icon hooks (Feather/Utilities/iconPoc.m) and the
// embedded runtime's (LiveContainerSwiftUI/Utilities/IconServices.m) are linked
// into one process, as in the app. Linking at all proves the two images no
// longer define the same Objective-C classes. Then both install orders must end
// with the runtime's provider installed and the real IconServices original
// still reachable as -makeResourceProviderOrignal.
// Usage: icon-hooks-test store-first | runtime-first
@import UIKit;
@import ObjectiveC;
#import "LCUtils.h"
#include <dlfcn.h>

UIImage *iconTest(NSURL *bundleURL);
static int failures = 0;
static void check(BOOL ok, NSString *what) {
    printf("%s %s\n", ok ? "ok  " : "FAIL", what.UTF8String);
    if (!ok) failures++;
}

static NSURL *makeBundle(void) {
    NSURL *app = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:@"IconHookProbe.app"]];
    [NSFileManager.defaultManager createDirectoryAtURL:app withIntermediateDirectories:YES attributes:nil error:nil];
    [@{@"CFBundleIdentifier": @"app.zagstore.test.iconhooks", @"CFBundleExecutable": @"IconHookProbe",
       @"CFBundleName": @"IconHookProbe"} writeToURL:[app URLByAppendingPathComponent:@"Info.plist"] error:nil];
    return app;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        dlopen("/System/Library/PrivateFrameworks/IconServices.framework/IconServices", RTLD_LAZY | RTLD_GLOBAL);
        BOOL storeFirst = argc > 1 && strcmp(argv[1], "store-first") == 0;
        Class bundleIcon = objc_lookUpClass("ISBundleIcon"), ifBundle = objc_lookUpClass("IFBundle");
        check(bundleIcon && ifBundle, @"IconServices classes present on this simulator");
        if (!bundleIcon || !ifBundle) { printf("RESULT FAIL\n"); return 1; }
        SEL provider = @selector(makeResourceProvider), original = NSSelectorFromString(@"makeResourceProviderOrignal");
        IMP real = method_getImplementation(class_getInstanceMethod(bundleIcon, provider));
        IMP runtimeHook = method_getImplementation(class_getInstanceMethod(objc_lookUpClass("ISBundleIconFake"), provider));
        IMP storeHook = method_getImplementation(class_getInstanceMethod(objc_lookUpClass("ZagIconISBundleIconFake"), provider));
        check(runtimeHook && storeHook && runtimeHook != storeHook, @"runtime and Store hooks are distinct classes");

        NSURL *app = makeBundle();
        if (storeFirst) {
            (void)iconTest(app);   // installs the Store hooks (dispatch_once), then renders
            (void)[UIImage generateIconForBundleURL:app style:0 hasBorder:NO];
        } else {
            (void)[UIImage generateIconForBundleURL:app style:0 hasBorder:NO];
            (void)iconTest(app);
        }
        IMP installed = method_getImplementation(class_getInstanceMethod(bundleIcon, provider));
        Method kept = class_getInstanceMethod(bundleIcon, original);
        check(installed == runtimeHook, [NSString stringWithFormat:@"%s: runtime provider installed on ISBundleIcon", argv[1]]);
        check(kept && method_getImplementation(kept) == real, @"real IconServices provider kept as -makeResourceProviderOrignal");
        NSUInteger (*platform)(id, SEL) = (void *)method_getImplementation(class_getInstanceMethod(ifBundle, @selector(platform)));
        check(platform(nil, @selector(platform)) == 4, @"IFBundle -platform hooked (4)");
        // Both orders must render more than once without re-hooking.
        (void)iconTest(app);
        (void)[UIImage generateIconForBundleURL:app style:0 hasBorder:NO];
        check(method_getImplementation(class_getInstanceMethod(bundleIcon, provider)) == runtimeHook, @"stable after repeated renders");
        printf("RESULT %s\n", failures ? "FAIL" : "PASS");
        return failures ? 1 : 0;
    }
}
