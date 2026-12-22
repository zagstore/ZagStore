// Compiled and run by scripts/test_runtime_security.py against the real
// LiveContainer/Tweaks/ZagGuestBundleSeal.m (shared by the Store and LiveProcess).
#import <Foundation/Foundation.h>
#include <signal.h>
#include <sys/stat.h>
#include <unistd.h>
#import "ZagGuestBundleSeal.h"
#include <CommonCrypto/CommonDigest.h>
static int failures = 0;
static void check(BOOL ok, NSString *label) { printf("%s %s\n", ok ? "ok  " : "FAIL", label.UTF8String); if (!ok) failures++; }
static void put(NSString *path, NSString *text) {
    [NSFileManager.defaultManager createDirectoryAtPath:path.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
    [text writeToFile:path atomically:NO encoding:NSUTF8StringEncoding error:nil];
}
static NSString *digestOf(NSString *root, NSString **reason) { return ZagGuestBundleInventory(root, reason)[@"digest"]; }
int main(void) { @autoreleasepool {
    NSString *tmp = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    NSString *app = [tmp stringByAppendingPathComponent:@"com.example.plainuikit.app"];
    put([app stringByAppendingPathComponent:@"Info.plist"], @"info");
    put([app stringByAppendingPathComponent:@"PlainUIKit"], @"mach-o");
    put([app stringByAppendingPathComponent:@"Base.lproj/Main.strings"], @"strings");
    put([app stringByAppendingPathComponent:@"LCAppInfo.plist"], @"settings");
    NSString *why = nil;
    NSDictionary *inv = ZagGuestBundleInventory(app, &why);
    check(inv != nil, [NSString stringWithFormat:@"inventory of a plain bundle (%@)", why ?: @"accepted"]);
    check([inv[@"files"] count] == 4 && [inv[@"directories"] isEqual:@[@"Base.lproj"]], @"files and directories listed");
    check(ZagIsGuestBundleDigest(inv[@"digest"]), @"digest is 64 lowercase hex");
    check([inv[@"digest"] isEqualToString:@"336963b62c4c878bb72d068c4153faac7a7aad7e6cbdd1bfe2d2630025a851b5"], @"canonical v1 seal unchanged (independent SHA-256 known answer)");
    check([digestOf(app, nil) isEqualToString:inv[@"digest"]], @"digest is stable");
    check([ZagGuestBundleDigest(inv[@"files"], inv[@"directories"]) isEqualToString:inv[@"digest"]], @"digest recomputable from the listing");

    // A copy elsewhere has the same seal (paths are relative).
    NSString *copy = [tmp stringByAppendingPathComponent:@"copy/com.example.plainuikit.app"];
    [NSFileManager.defaultManager createDirectoryAtPath:copy.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
    [NSFileManager.defaultManager copyItemAtPath:app toPath:copy error:nil];
    check([digestOf(copy, nil) isEqualToString:inv[@"digest"]], @"identical copy has the same seal");

    put([copy stringByAppendingPathComponent:@"Base.lproj/Main.strings"], @"tampered");
    check(![digestOf(copy, nil) isEqualToString:inv[@"digest"]], @"modified resource changes the seal");
    put([copy stringByAppendingPathComponent:@"Base.lproj/Main.strings"], @"strings");
    put([copy stringByAppendingPathComponent:@"LCAppInfo.plist"], @"redirected settings");
    check(![digestOf(copy, nil) isEqualToString:inv[@"digest"]], @"modified settings file changes the seal");
    put([copy stringByAppendingPathComponent:@"LCAppInfo.plist"], @"settings");
    [NSFileManager.defaultManager createDirectoryAtPath:[copy stringByAppendingPathComponent:@"Extra"] withIntermediateDirectories:NO attributes:nil error:nil];
    check(![digestOf(copy, nil) isEqualToString:inv[@"digest"]], @"added empty directory changes the seal");
    rmdir([copy stringByAppendingPathComponent:@"Extra"].fileSystemRepresentation);
    check([digestOf(copy, nil) isEqualToString:inv[@"digest"]], @"restored copy matches again");
    put([copy stringByAppendingPathComponent:@"Frameworks/Injected.dylib"], @"code");
    check(![digestOf(copy, nil) isEqualToString:inv[@"digest"]], @"added file changes the seal");
    [NSFileManager.defaultManager removeItemAtPath:[copy stringByAppendingPathComponent:@"Frameworks"] error:nil];

    // Links and special files are refused outright.
    NSString *link = [copy stringByAppendingPathComponent:@"Linked.strings"];
    symlink("/etc/hosts", link.fileSystemRepresentation);
    why = nil;
    check(ZagGuestBundleInventory(copy, &why) == nil && [why containsString:@"symbolic link"], [NSString stringWithFormat:@"symbolic link refused (%@)", why]);
    unlink(link.fileSystemRepresentation);
    NSString *fifo = [copy stringByAppendingPathComponent:@"pipe"];
    mkfifo(fifo.fileSystemRepresentation, 0600);
    why = nil;
    check(ZagGuestBundleInventory(copy, &why) == nil && [why containsString:@"not a regular file"], [NSString stringWithFormat:@"FIFO refused (%@)", why]);
    unlink(fifo.fileSystemRepresentation);
    NSString *linkedRoot = [tmp stringByAppendingPathComponent:@"linked.app"];
    symlink(app.fileSystemRepresentation, linkedRoot.fileSystemRepresentation);
    why = nil;
    check(ZagGuestBundleInventory(linkedRoot, &why) == nil, [NSString stringWithFormat:@"bundle root that is a link refused (%@)", why]);
    put([copy stringByAppendingPathComponent:@"bad\nname"], @"x");
    why = nil;
    check(ZagGuestBundleInventory(copy, &why) == nil && [why containsString:@"unsafe"], [NSString stringWithFormat:@"control character in a name refused (%@)", why]);
    unlink([copy stringByAppendingPathComponent:@"bad\nname"].fileSystemRepresentation);
    check(ZagGuestBundleInventory([tmp stringByAppendingPathComponent:@"missing.app"], &why) == nil, @"missing bundle refused");

    // Install record comparison.
    NSMutableDictionary *record = [inv[@"files"] mutableCopy];
    [record removeObjectForKey:ZagGuestSettingsFile];
    check(ZagGuestBundleRecordMismatch(inv[@"files"], record) == nil, @"record matches (settings file excluded)");
    NSMutableDictionary *files = [inv[@"files"] mutableCopy];
    files[@"PlainUIKit"] = [@"" stringByPaddingToLength:64 withString:@"0" startingAtIndex:0];
    check([ZagGuestBundleRecordMismatch(files, record) containsString:@"PlainUIKit was modified"], @"modified executable detected");
    files = [inv[@"files"] mutableCopy]; [files removeObjectForKey:@"Info.plist"];
    check([ZagGuestBundleRecordMismatch(files, record) containsString:@"Info.plist is missing"], @"missing file detected");
    files = [inv[@"files"] mutableCopy]; files[@"Frameworks/Injected.dylib"] = inv[@"files"][@"PlainUIKit"];
    check([ZagGuestBundleRecordMismatch(files, record) containsString:@"was added"], @"added file detected");
    NSMutableDictionary *badRecord = [record mutableCopy]; badRecord[ZagGuestSettingsFile] = @"00";
    check(ZagGuestBundleRecordMismatch(inv[@"files"], badRecord) != nil, @"record listing the settings file refused");
    check(ZagGuestBundleRecordMismatch(inv[@"files"], @{}) != nil, @"empty record refused");

    check(!ZagIsGuestBundleDigest(@"ABC") && !ZagIsGuestBundleDigest([inv[@"digest"] uppercaseString]) && !ZagIsGuestBundleDigest(@5), @"digest format strict");

    // Liveness rule used by the running-guest registry: ESRCH only for a dead pid.
    pid_t child = fork();
    if (child == 0) { pause(); _exit(0); }
    errno = 0;
    check(kill(child, 0) == 0, @"running process is reported alive");
    kill(child, SIGKILL);
    int status = 0; waitpid(child, &status, 0);
    errno = 0;
    check(kill(child, 0) == -1 && errno == ESRCH, @"ended process is reported gone (ESRCH)");

    // Build 85: files are hashed by several workers. The result must equal
    // a one-at-a-time hash of every file, and refusals stay deterministic.
    {
        NSString *big = [tmp stringByAppendingPathComponent:@"Many.app"];
        NSMutableDictionary *expected = [NSMutableDictionary dictionary];
        for (int i = 0; i < 600; i++) {
            NSString *rel = [NSString stringWithFormat:@"d%d/f%d.bin", i % 17, i];
            NSMutableData *bytes = [NSMutableData dataWithLength:(NSUInteger)(i * 97 % 70000)];
            for (NSUInteger j = 0; j < bytes.length; j++) ((unsigned char *)bytes.mutableBytes)[j] = (unsigned char)(i + j * 31);
            [NSFileManager.defaultManager createDirectoryAtPath:[big stringByAppendingPathComponent:rel].stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
            [bytes writeToFile:[big stringByAppendingPathComponent:rel] atomically:NO];
            unsigned char d[32]; CC_SHA256(bytes.bytes, (CC_LONG)bytes.length, d);
            NSMutableString *hex = [NSMutableString string]; for (int k = 0; k < 32; k++) [hex appendFormat:@"%02x", d[k]];
            expected[rel] = hex;
        }
        NSString *why2 = nil;
        NSDictionary *many = ZagGuestBundleInventory(big, &why2);
        check([many[@"files"] isEqual:expected], [NSString stringWithFormat:@"parallel hashing equals per-file SHA-256 for 600 files (%@)", why2 ?: @"accepted"]);
        check([many[@"digest"] isEqual:ZagGuestBundleInventory(big, nil)[@"digest"]], @"parallel digest is stable across runs");
        NSString *a = [big stringByAppendingPathComponent:@"d3/f3.bin"], *b = [big stringByAppendingPathComponent:@"d9/f400.bin"];
        chmod(a.fileSystemRepresentation, 0); chmod(b.fileSystemRepresentation, 0);
        NSString *r1 = nil, *r2 = nil;
        BOOL refused = ZagGuestBundleInventory(big, &r1) == nil && ZagGuestBundleInventory(big, &r2) == nil;
        check(refused && [r1 isEqual:r2] && [r1 hasSuffix:@"could not be opened"], [NSString stringWithFormat:@"unreadable files refuse the bundle with the same first reason (%@)", r1]);
        chmod(a.fileSystemRepresentation, 0644); chmod(b.fileSystemRepresentation, 0644);
        symlink("/etc/hosts", [big stringByAppendingPathComponent:@"d5/link"].fileSystemRepresentation);
        NSString *r3 = nil;
        check(ZagGuestBundleInventory(big, &r3) == nil && [r3 hasSuffix:@"is a symbolic link"], @"a link in a large bundle is still refused");
    }

    [NSFileManager.defaultManager removeItemAtPath:tmp error:nil];
    printf("%s\n", failures ? "RESULT FAIL" : "RESULT PASS");
    return failures ? 1 : 0;
}}
