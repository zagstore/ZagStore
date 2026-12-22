// Compiled and run by scripts/test_runtime_security.py against the real
// LiveProcess/RuntimeLaunchValidator.m. Payloads mirror what
// AppSceneViewController sends from the integrated Store.
#import <Foundation/Foundation.h>
#import "RuntimeLaunchValidator.h"
static int failures = 0;
static NSMutableDictionary *payload(id home) {
    NSData *b = [@"bookmark" dataUsingEncoding:NSUTF8StringEncoding];
    NSMutableDictionary *d = [@{@"hostUrlScheme": @"zagstore-com.cwd43.gu29", @"selected": @"com.example.plainuikit.app",
        @"selectedContainer": @"6FDDFFA7-367A-48E2-ABCE-21D753D6E54B", @"bookmarks": @[b, b, b]} mutableCopy];
    if (home) d[@"lcHomePath"] = home;
    return d;
}
static void expect(BOOL accepted, NSString *label, id info) {
    NSString *reason = LCRuntimeLaunchInfoRejection(info);
    BOOL ok = LCValidateRuntimeLaunchInfo(info);
    if (ok != (reason == nil)) { printf("FAIL %s: BOOL and reason disagree\n", label.UTF8String); failures++; return; }
    if (ok != accepted) { printf("FAIL %s: %s\n", label.UTF8String, reason.UTF8String ?: "accepted"); failures++; return; }
    printf("ok   %-58s %s\n", label.UTF8String, reason.UTF8String ?: "accepted");
}
int main(void) { @autoreleasepool {
    NSString *app = @"Containers/Data/Application/6FDDFFA7-367A-48E2-ABCE-21D753D6E54B";
    // Legitimate container homes.
    expect(YES, @"device home /var/mobile/...", payload([@"/var/mobile/" stringByAppendingString:app]));
    expect(YES, @"device home /private/var/mobile/... (absent here)", payload([@"/private/var/mobile/" stringByAppendingString:app]));
    expect(YES, @"simulator home", payload([@"/Users/u/Library/Developer/CoreSimulator/Devices/0A/data/" stringByAppendingString:app]));
    NSMutableDictionary *d = payload([@"/var/mobile/" stringByAppendingString:app]); d[@"launchAppUrlScheme"] = @"plainuikit";
    expect(YES, @"launchAppUrlScheme identifier", d);
    // Existence-dependent standardization: an existing /private path is not standard form.
    NSString *existing = [@"/private" stringByAppendingString:NSTemporaryDirectory().stringByStandardizingPath];
    expect(NO, @"existing /private/... path (standardizes away /private)", payload(existing));
    // Rejected homes.
    expect(NO, @"home with trailing slash", payload([@"/var/mobile/" stringByAppendingFormat:@"%@/", app]));
    expect(NO, @"home with //", payload([@"/var/mobile//" stringByAppendingString:app]));
    expect(NO, @"home with /./", payload([@"/var/mobile/./" stringByAppendingString:app]));
    expect(NO, @"home with /../", payload([@"/var/mobile/" stringByAppendingFormat:@"%@/../x", app]));
    expect(NO, @"home ending /..", payload([@"/var/mobile/" stringByAppendingFormat:@"%@/..", app]));
    expect(NO, @"relative home", payload(@"var/mobile"));
    expect(NO, @"empty home", payload(@""));
    expect(NO, @"home not a string", payload(@42));
    expect(NO, @"home missing", payload(nil));
    // Other fields.
    d = payload([@"/var/mobile/" stringByAppendingString:app]); d[@"launchAppUrlScheme"] = @"plainuikit://open";
    expect(NO, @"launchAppUrlScheme URL", d);
    d = payload([@"/var/mobile/" stringByAppendingString:app]); d[@"hostUrlScheme"] = @"evil://x";
    expect(NO, @"unsafe hostUrlScheme", d);
    d = payload([@"/var/mobile/" stringByAppendingString:app]); d[@"selected"] = @"../x.app";
    expect(NO, @"selected with path separator", d);
    d = payload([@"/var/mobile/" stringByAppendingString:app]); d[@"extra"] = @1;
    expect(NO, @"unexpected key", d);
    // Build 59 device capture: the five launch keys plus the NSExtensionItem
    // attachments envelope field (empty), six keys in total.
    d = payload([@"/var/mobile/" stringByAppendingString:app]); d[NSExtensionItemAttachmentsKey] = @[];
    if (d.count != 6) { printf("FAIL six-key fixture has %lu keys\n", (unsigned long)d.count); failures++; }
    expect(YES, @"received six-key request (empty attachments envelope)", d);
    NSExtensionItem *carrier = [NSExtensionItem new]; carrier.userInfo = payload([@"/var/mobile/" stringByAppendingString:app]); carrier.attachments = @[];
    expect(YES, @"NSExtensionItem with attachments = @[]", carrier.userInfo);
    d = payload([@"/var/mobile/" stringByAppendingString:app]); d[NSExtensionItemAttachmentsKey] = @[[[NSItemProvider alloc] initWithObject:@"x"]];
    expect(NO, @"attachments present", d);
    d = payload([@"/var/mobile/" stringByAppendingString:app]); d[NSExtensionItemAttachmentsKey] = @"x";
    expect(NO, @"attachments not an array", d);
    d = payload([@"/var/mobile/" stringByAppendingString:app]); d[NSExtensionItemAttachmentsKey] = @[]; d[NSExtensionItemAttributedTitleKey] = [[NSAttributedString alloc] initWithString:@"t"];
    expect(NO, @"other NSExtensionItem envelope field (title)", d);
    d = payload([@"/var/mobile/" stringByAppendingString:app]); d[NSExtensionItemAttachmentsKey] = @[]; d[@"extra"] = @1;
    expect(NO, @"six-key request plus unknown key", d);
    d = payload([@"/var/mobile/" stringByAppendingString:app]); d[NSExtensionItemAttachmentsKey] = @[]; [d removeObjectForKey:@"lcHomePath"];
    expect(NO, @"envelope present but launch field missing", d);
    d = payload([@"/var/mobile/" stringByAppendingString:app]); d[NSExtensionItemAttachmentsKey] = @[]; d[@"selected"] = @"../x.app";
    expect(NO, @"envelope present with malformed launch field", d);
    NSData *b = [@"b" dataUsingEncoding:NSUTF8StringEncoding];
    d = payload([@"/var/mobile/" stringByAppendingString:app]); d[@"bookmarks"] = @[b,b,b,b,b,b,b,b,b];
    expect(NO, @"nine bookmarks", d);
    d = payload([@"/var/mobile/" stringByAppendingString:app]); d[@"bookmarks"] = @[NSData.data];
    expect(NO, @"empty bookmark", d);
    expect(NO, @"not a dictionary", @[]);
    // Transport: the payload survives an NSExtensionItem secure round trip unchanged.
    NSExtensionItem *item = [NSExtensionItem new]; item.userInfo = payload([@"/var/mobile/" stringByAppendingString:app]);
    NSData *archive = [NSKeyedArchiver archivedDataWithRootObject:item requiringSecureCoding:YES error:nil];
    NSSet *classes = [NSSet setWithObjects:NSExtensionItem.class, NSDictionary.class, NSArray.class, NSString.class, NSData.class, NSAttributedString.class, NSItemProvider.class, nil];
    NSExtensionItem *back = [NSKeyedUnarchiver unarchivedObjectOfClasses:classes fromData:archive error:nil];
    expect(YES, @"after NSExtensionItem secure round trip", back.userInfo);
    // Build 62: seal of the published guest bundle (integrated Store, one data bookmark).
    NSString *seal = [@"" stringByPaddingToLength:64 withString:@"0123456789abcdef" startingAtIndex:0];
    NSMutableDictionary *sealed = payload([@"/var/mobile/" stringByAppendingString:app]);
    sealed[@"bookmarks"] = @[[@"bookmark" dataUsingEncoding:NSUTF8StringEncoding]];
    sealed[@"bundleDigest"] = seal;
    expect(YES, @"bundleDigest with one data bookmark", sealed);
    sealed[@"bundleDigest"] = seal.uppercaseString;
    expect(NO, @"bundleDigest in upper case", sealed);
    sealed[@"bundleDigest"] = [seal substringToIndex:63];
    expect(NO, @"bundleDigest too short", sealed);
    sealed[@"bundleDigest"] = [[seal substringToIndex:63] stringByAppendingString:@"g"];
    expect(NO, @"bundleDigest with a non-hex character", sealed);
    sealed[@"bundleDigest"] = [seal dataUsingEncoding:NSUTF8StringEncoding];
    expect(NO, @"bundleDigest as data", sealed);
    printf("%s\n", failures ? "RESULT FAIL" : "RESULT PASS");
    return failures ? 1 : 0;
}}
