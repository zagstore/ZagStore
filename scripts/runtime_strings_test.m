// Mac test for the runtime wording bridge. The "MARK: Zag Containers runtime
// wording" section of LiveContainer/LCSharedUtils.m is pasted at
// the stand-in @implementation below (by test_runtime_security.py): a
// LCSharedUtils whose process identity is set per run.
// Usage: runtime-strings-test <mode> <strings-file>
//   mode: standalone | store | liveprocess
@import Foundation;

static NSString *gMode;
static NSString *gFile;
static int failures = 0;
static void check(BOOL ok, NSString *what) {
    printf("%s %s\n", ok ? "ok  " : "FAIL", what.UTF8String);
    if (!ok) failures++;
}

@interface LCSharedUtils : NSObject
+ (NSString *)appGroupID;
+ (BOOL)isExtensionProcess;
+ (BOOL)isServingIntegratedZagStore;
+ (BOOL)isIntegratedZagStore;
+ (NSString *)zagRuntimeStringForKey:(NSString *)key;
+ (void)zagSetRuntimeStringTranslator:(NSString * (^)(NSString *english))translator;
+ (BOOL)zagPublishRuntimeStrings;
+ (NSDictionary<NSString *, NSString *> *)zagRuntimeEnglishStrings;
+ (NSSet<NSString *> *)zagGuestVisibleRuntimeStringKeys;
+ (NSDictionary<NSString *, NSString *> *)zagValidatedRuntimeStrings:(id)published;
@end

@implementation LCSharedUtils
+ (NSString *)appGroupID { return @"group.app.zagstore.runtime.TESTTEAM"; }
+ (BOOL)isExtensionProcess { return [gMode isEqualToString:@"liveprocess"]; }
+ (BOOL)isServingIntegratedZagStore { return [gMode isEqualToString:@"liveprocess"]; }
+ (BOOL)isIntegratedZagStore { return [gMode isEqualToString:@"store"]; }
LCTEST_RUNTIME_STRINGS
@end

int main(int argc, char **argv) {
    @autoreleasepool {
        gMode = @(argv[1]); gFile = @(argv[2]);
        NSDictionary *english = [LCSharedUtils zagRuntimeEnglishStrings];
        check([[LCSharedUtils zagGuestVisibleRuntimeStringKeys] isSubsetOfSet:[NSSet setWithArray:english.allKeys]], @"guest-visible keys all have wording");
        if ([gMode isEqualToString:@"standalone"]) {
            check([LCSharedUtils zagRuntimeStringForKey:@"lc.common.ok"] == nil, @"standalone: upstream strings kept (nil)");
            check(![LCSharedUtils zagPublishRuntimeStrings], @"standalone: nothing published");
        } else if ([gMode isEqualToString:@"store"]) {
            check([LCSharedUtils zagRuntimeStringForKey:@"lc.unknown.key"] == nil, @"store: keys outside the table keep upstream behaviour");
            check([[LCSharedUtils zagRuntimeStringForKey:@"lc.multitask.copyPid"] isEqualToString:@"Copy Process ID"], @"store: Zag English without a translator");
            [LCSharedUtils zagSetRuntimeStringTranslator:^NSString *(NSString *e) {
                if ([e isEqualToString:@"Copy Process ID"]) return @"Prozess-ID kopieren";
                if ([e isEqualToString:@"Switch to %@? This app will close."]) return @"Zu %@ wechseln? %@";     // extra argument
                if ([e isEqualToString:@"Open in %@"]) return @"In %1$@ öffnen";                                 // positional: fine
                if ([e isEqualToString:@"Scale"]) return @"%n";                                                    // dangerous
                if ([e isEqualToString:@"Close"]) return @"";                                                      // blank
                return e;
            }];
            check([[LCSharedUtils zagRuntimeStringForKey:@"lc.multitask.copyPid"] isEqualToString:@"Prozess-ID kopieren"], @"store: translated through Zag Store");
            check([[LCSharedUtils zagRuntimeStringForKey:@"lc.guestTweak.appSwitchTip %@"] isEqualToString:@"Switch to %@? This app will close."], @"store: translation with an extra argument rejected");
            check([[LCSharedUtils zagRuntimeStringForKey:@"lc.guestTweak.openInLc %@"] isEqualToString:@"In %1$@ öffnen"], @"store: positional argument accepted");
            check([[LCSharedUtils zagRuntimeStringForKey:@"lc.multitask.scale"] isEqualToString:@"Scale"], @"store: %n rejected");
            check([[LCSharedUtils zagRuntimeStringForKey:@"lc.common.close"] isEqualToString:@"Close"], @"store: blank translation rejected");
            check([LCSharedUtils zagPublishRuntimeStrings], @"store: guest-visible wording published");
            NSDictionary *written = [NSDictionary dictionaryWithContentsOfFile:gFile];
            check([[NSSet setWithArray:written.allKeys] isEqualToSet:[LCSharedUtils zagGuestVisibleRuntimeStringKeys]], @"store: only guest-visible keys published");
            check([written[@"lc.guestTweak.openInLc %@"] isEqualToString:@"In %1$@ öffnen"], @"store: published text is the translation");
        } else {
            // A previous guest may have planted anything in the shared file.
            NSDictionary *planted = @{@"lc.common.ok": @"Okay",
                                      @"lc.guestTweak.appSwitchTip %@": @"Wechseln zu %@?",
                                      @"lc.guestTweak.openInLc %@": @"%@%@%@%@",          // more arguments
                                      @"lc.common.cancel": @"Cancel\nEnter your password", // control character
                                      @"lc.guestTweak.restartToInstall": [@"" stringByPaddingToLength:401 withString:@"x" startingAtIndex:0],
                                      @"lc.multitask.copyPid": @"not guest-visible",
                                      @"zag.runtime.alertTitle": @42,
                                      @"lc.utils.requireAuthentication": @"%s"};
            NSDictionary *valid = [LCSharedUtils zagValidatedRuntimeStrings:planted];
            check([valid isEqualToDictionary:@{@"lc.common.ok": @"Okay", @"lc.guestTweak.appSwitchTip %@": @"Wechseln zu %@?"}], @"liveprocess: only well-formed guest-visible entries survive");
            check([LCSharedUtils zagValidatedRuntimeStrings:@[@"x"]].count == 0, @"liveprocess: a non-dictionary is ignored");
            NSString *how = @(argc > 3 ? argv[3] : "valid");
            if ([how isEqualToString:@"valid"]) {
                [planted writeToFile:gFile atomically:YES];
                check([[LCSharedUtils zagRuntimeStringForKey:@"lc.common.ok"] isEqualToString:@"Okay"], @"liveprocess: published translation used");
                check([[LCSharedUtils zagRuntimeStringForKey:@"lc.guestTweak.openInLc %@"] isEqualToString:@"Open in %@"], @"liveprocess: rejected entry falls back to English");
                check([[LCSharedUtils zagRuntimeStringForKey:@"lc.multitask.copyPid"] isEqualToString:@"Copy Process ID"], @"liveprocess: non-guest key not taken from the file");
            } else if ([how isEqualToString:@"oversized"]) {
                NSMutableDictionary *big = [planted mutableCopy];
                big[@"padding"] = [@"" stringByPaddingToLength:70000 withString:@"p" startingAtIndex:0];
                [big writeToFile:gFile atomically:YES];
                check([[LCSharedUtils zagRuntimeStringForKey:@"lc.common.ok"] isEqualToString:@"OK"], @"liveprocess: oversized file ignored");
            } else if ([how isEqualToString:@"symlink"]) {
                NSString *real = [gFile stringByAppendingString:@".real"];
                [planted writeToFile:real atomically:YES];
                [NSFileManager.defaultManager removeItemAtPath:gFile error:nil];
                [NSFileManager.defaultManager createSymbolicLinkAtPath:gFile withDestinationPath:real error:nil];
                check([[LCSharedUtils zagRuntimeStringForKey:@"lc.common.ok"] isEqualToString:@"OK"], @"liveprocess: symlinked file ignored");
            }
        }
        printf("RESULT %s\n", failures ? "FAIL" : "PASS");
        return failures ? 1 : 0;
    }
}
