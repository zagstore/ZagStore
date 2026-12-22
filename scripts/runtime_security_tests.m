#import <Foundation/Foundation.h>
#import "../ZagContainers/LiveContainer/LiveProcess/RuntimeLaunchValidator.h"
#import "../ZagContainers/LiveContainer/LiveContainer/LivePlugInSupport/GuestIPCValidation.h"

static void Check(BOOL condition, NSString *message) {
    if (!condition) {
        fprintf(stderr, "FAIL: %s\n", message.UTF8String);
        exit(1);
    }
}

static NSMutableDictionary *ValidLaunchInfo(void) {
    return [@{
        @"hostUrlScheme": @"zagstore-test",
        @"selected": @"org.example.synthetic",
        @"selectedContainer": @"Profile_1",
        @"bookmarks": @[[NSData dataWithBytes:"x" length:1]],
        @"lcHomePath": @"/tmp/ZagRuntime/Home"
    } mutableCopy];
}

int main(void) {
    @autoreleasepool {
        NSMutableDictionary *valid = ValidLaunchInfo();
        Check(LCValidateRuntimeLaunchInfo(valid), @"valid launch dictionary accepted");
        valid[@"customPayloadDylib"] = @"/tmp/guest.dylib";
        Check(!LCValidateRuntimeLaunchInfo(valid), @"unexpected launch key rejected");
        valid = ValidLaunchInfo();
        valid[@"selected"] = @"org.example/escape";
        Check(!LCValidateRuntimeLaunchInfo(valid), @"path-like app identifier rejected");
        valid = ValidLaunchInfo();
        valid[@"lcHomePath"] = @"/tmp/ZagRuntime/../escape";
        Check(!LCValidateRuntimeLaunchInfo(valid), @"non-normalized home path rejected");
        valid = ValidLaunchInfo();
        valid[@"bookmarks"] = @[[NSURL URLWithString:@"file:///tmp/not-data"]];
        Check(!LCValidateRuntimeLaunchInfo(valid), @"non-data bookmark object rejected");
        valid = ValidLaunchInfo();
        valid[@"bookmarks"] = @[[NSMutableData dataWithLength:4 * 1024 * 1024 + 1]];
        Check(!LCValidateRuntimeLaunchInfo(valid), @"oversized bookmark rejected");
        valid = ValidLaunchInfo();
        valid[@"launchAppUrlScheme"] = @"bad/scheme";
        Check(!LCValidateRuntimeLaunchInfo(valid), @"unsafe optional launch scheme rejected");

        Check(LCIsGuestIPCValue(@{@"array": @[@"text", @42, [NSData dataWithBytes:"x" length:1]]}, 0), @"primitive IPC values accepted");
        Check(!LCIsGuestIPCValue([NSNull null], 0), @"NSNull IPC object rejected");
        Check(!LCIsGuestIPCValue([NSURL URLWithString:@"https://example.invalid"], 0), @"URL IPC object rejected");
        Check(!LCIsGuestIPCValue(@{@"nested": @[@{@"too": @{@"deep": [NSNull null]}}]}, 0), @"nested unsupported IPC object rejected");
        NSMutableArray *tooMany = [NSMutableArray arrayWithCapacity:4097];
        for (NSUInteger i = 0; i < 4097; i++) [tooMany addObject:@1];
        Check(!LCIsGuestIPCValue(tooMany, 0), @"oversized IPC collection rejected");
        Check(!LCIsGuestIPCValue([NSMutableData dataWithLength:8 * 1024 * 1024 + 1], 0), @"oversized IPC data rejected");

        NSMutableArray<NSURL *> *resolved = [NSMutableArray array];
        NSMutableArray<NSURL *> *started = [NSMutableArray array];
        NSMutableArray<NSURL *> *stopped = [NSMutableArray array];
        NSArray *syntheticBookmarks = @[[NSData dataWithBytes:"one" length:3], [NSData dataWithBytes:"two" length:3]];
        BOOL opened = LCResolveRuntimeBookmarks(syntheticBookmarks, resolved,
            ^NSURL *(NSData *data, NSError **error) {
                (void)error;
                NSString *name = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
                if ([name isEqualToString:@"bad"]) return nil;
                return [NSURL fileURLWithPath:[@"/tmp/" stringByAppendingString:name]];
            },
            ^BOOL(NSURL *url) { [started addObject:url]; return YES; },
            ^(NSURL *url) { [stopped addObject:url]; }, nil);
        Check(opened && resolved.count == 2 && started.count == 2 && stopped.count == 0, @"valid bookmark scopes retained");

        [resolved removeAllObjects]; [started removeAllObjects]; [stopped removeAllObjects];
        NSArray *oneThenBad = @[[NSData dataWithBytes:"one" length:3], [NSData dataWithBytes:"bad" length:3]];
        opened = LCResolveRuntimeBookmarks(oneThenBad, resolved,
            ^NSURL *(NSData *data, NSError **error) {
                NSString *name = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
                if ([name isEqualToString:@"bad"]) {
                    if (error) *error = [NSError errorWithDomain:@"Synthetic" code:1 userInfo:nil];
                    return nil;
                }
                return [NSURL fileURLWithPath:[@"/tmp/" stringByAppendingString:name]];
            },
            ^BOOL(NSURL *url) { [started addObject:url]; return YES; },
            ^(NSURL *url) { [stopped addObject:url]; }, nil);
        Check(!opened && resolved.count == 0 && started.count == 1 && stopped.count == 1, @"failed bookmark cleans up prior security scopes");

        [resolved removeAllObjects]; [started removeAllObjects]; [stopped removeAllObjects];
        opened = LCResolveRuntimeBookmarks(syntheticBookmarks, resolved,
            ^NSURL *(NSData *data, NSError **error) { (void)data; (void)error; return [NSURL fileURLWithPath:@"/tmp/synthetic"]; },
            ^BOOL(NSURL *url) { [started addObject:url]; return started.count == 1; },
            ^(NSURL *url) { [stopped addObject:url]; }, nil);
        Check(!opened && resolved.count == 0 && stopped.count == 1, @"failed scope start releases earlier scope");

        NSString *suite = [@"com.zag.runtime.tests." stringByAppendingString:NSUUID.UUID.UUIDString];
        NSUserDefaults *defaults = [[NSUserDefaults alloc] initWithSuiteName:suite];
        Check(!LCSharedSigningMaterialIsAbsent(nil), @"missing shared suite fails closed");
        Check(LCSharedSigningMaterialIsAbsent(defaults), @"empty shared suite permits runtime");
        [defaults setObject:@"synthetic-test-password" forKey:@"LCCertificatePassword"];
        Check(!LCSharedSigningMaterialIsAbsent(defaults), @"synthetic shared credential blocks guest activation");
        [defaults removePersistentDomainForName:suite];

        NSLog(@"PASS: launch validation, IPC class/size validation, bookmark cleanup, credential gate");
    }
    return 0;
}
