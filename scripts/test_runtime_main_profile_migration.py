#!/usr/bin/env python3
"""Static checks plus real Objective-C migration code against synthetic Security API."""
from pathlib import Path
import subprocess, sys, tempfile
root=Path(__file__).resolve().parents[1]
r=root/"ZagContainers/LiveContainer/LiveContainer"
header=r/"ZagMainProfileMigration.h"
h=header.read_text()
j=(r/"ZagMigrationJournal.inc").read_text()
m=(r/"LCSharedUtils.m").read_text()
a=(root/"Feather/Utilities/ZagContainers/ZagContainerInstallAction.swift").read_text()
assert "SecItemDelete(" not in h+j and "SecItemAdd(" not in h+j and "kSecReturnData" not in h+j
assert h.count("SecItemUpdate(")==1 and "kSecAttrService:service" in h and "kSecAttrSynchronizable:@NO" in h and "kSecAttrAccount:account" in h
assert "ZagMigrationMatches(source, target, plan)" in h
assert "ZagMigrationSave(next)" in j and 'next[@"phase"] = @"reverse"' in j
assert m.index("ZagMigrationResume(appID, vault, group") < m.index("NSInteger legacy = ZagSharedKeychainStateWithReason")
assert 'return ZagSharedKeychainState(appID, group) == 0;' in m
assert "Move Recognised Items" in a and a.count("authorizeMainProfileMigration(")==1
assert "error.failedChecks == [\"host.credentials.main_profile_ready\"]" in a
print("PASS: scoped migration, consent, durable recovery journal and unchanged launch gate")
if sys.platform != "darwin":
    print("SKIP: real Objective-C migration harness needs macOS")
    sys.exit(0)
src=r'''
#import <Foundation/Foundation.h>
#import <Security/Security.h>
#include <stdio.h>
static NSMutableArray<NSMutableDictionary *> *items;
static NSString *rejectService;
static NSUInteger updates;
static OSStatus Copy(CFDictionaryRef input, CFTypeRef *out) {
    NSDictionary *q = (__bridge NSDictionary *)input;
    NSCAssert(!q[(__bridge id)kSecReturnData], @"no credential bytes requested");
    NSMutableArray *found = [NSMutableArray array];
    for (NSDictionary *row in items) {
        if ([row[(__bridge id)kSecClass] isEqual:q[(__bridge id)kSecClass]] &&
            [row[(__bridge id)kSecAttrAccessGroup] isEqual:q[(__bridge id)kSecAttrAccessGroup]]) {
            NSMutableDictionary *copy = row.mutableCopy;
            [copy removeObjectForKey:@"syntheticValue"];
            [found addObject:copy];
        }
    }
    if (!found.count) return errSecItemNotFound;
    if (out) *out = CFBridgingRetain(found);
    return errSecSuccess;
}
static OSStatus Update(CFDictionaryRef input, CFDictionaryRef changes) {
    NSDictionary *q = (__bridge NSDictionary *)input, *c = (__bridge NSDictionary *)changes;
    NSString *service = q[(__bridge id)kSecAttrService];
    NSCAssert(service && q[(__bridge id)kSecAttrAccount] && q[(__bridge id)kSecAttrAccessGroup] && [q[(__bridge id)kSecClass] isEqual:(__bridge id)kSecClassGenericPassword]
        && [q[(__bridge id)kSecAttrSynchronizable] isEqual:@NO] && c.count==1, @"exact transfer only");
    if ([service isEqual:rejectService]) return errSecParam;
    for (NSMutableDictionary *row in items) {
        if ([row[(__bridge id)kSecAttrService] isEqual:service] &&
            [row[(__bridge id)kSecAttrAccount] isEqual:q[(__bridge id)kSecAttrAccount]] &&
            [row[(__bridge id)kSecAttrAccessGroup] isEqual:q[(__bridge id)kSecAttrAccessGroup]])
            row[(__bridge id)kSecAttrAccessGroup] = c[(__bridge id)kSecAttrAccessGroup];
    }
    updates++;
    return errSecSuccess;
}
#define SecItemCopyMatching Copy
#define SecItemUpdate Update
#import "ZagMainProfileMigration.h"
static NSDictionary *mockJournal;
static BOOL failSave;
static NSDictionary *ZagMigrationLoad(void) { return mockJournal; }
static BOOL ZagMigrationSave(NSDictionary *obj) { if (failSave) return NO; mockJournal=obj.copy; return YES; }
static BOOL ZagMigrationClear(void) { mockJournal=nil; return YES; }
static NSInteger ZagSharedKeychainState(NSString *appID, NSString *group) {
    for (NSDictionary *row in items) {
        NSString *g=row[(__bridge id)kSecAttrAccessGroup];
        if ([g isEqual:appID] || [g isEqual:group]) return 1;
    }
    return 0;
}
// Journal validation and recovery function inserted verbatim below.
JOURNAL_CODE
static void seed(NSString *service, NSString *account, NSString *group) {
    [items addObject:[@{(__bridge id)kSecClass:(__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService:service, (__bridge id)kSecAttrAccount:account,
        (__bridge id)kSecAttrAccessGroup:group, (__bridge id)kSecAttrSynchronizable:@NO,
        @"syntheticValue":@"unchanged"} mutableCopy]];
}
int main(void) { @autoreleasepool {
    items=[NSMutableArray array]; NSString *reason=nil;
    NSString *s1=@"app.zagstore.free-account.v1", *s2=@"app.zagstore.native-account";
    seed(s1,@"test-a",@"old"); seed(s2,@"test-b",@"old");
    NSDictionary *plan=ZagMigrationSnapshot(@"old",&reason);
    NSCAssert(ZagMigrationPlanValid(plan),@"valid plan");
    NSCAssert(![plan.description containsString:@"test-a"],@"no raw account");
    NSCAssert(ZagMigrationTransfer(@"old",@"new",plan,&reason),@"forward");
    NSCAssert([ZagMigrationSnapshot(@"new",&reason) isEqual:plan] && updates==2,@"verified");
    NSCAssert(ZagMigrationTransfer(@"old",@"new",plan,&reason) && updates==2,@"idempotent resume");
    NSCAssert(ZagMigrationTransfer(@"new",@"old",plan,&reason),@"reverse");
    NSCAssert([ZagMigrationSnapshot(@"old",&reason) isEqual:plan],@"restored");
    rejectService=s2; updates=0;
    NSCAssert(!ZagMigrationTransfer(@"old",@"new",plan,&reason) && updates==1,@"partial error");
    rejectService=nil;
    NSCAssert(ZagMigrationTransfer(@"new",@"old",plan,&reason),@"partial rollback");
    seed(@"unrecognised.service",@"unknown",@"old");
    updates=0;
    NSCAssert(!ZagMigrationSnapshot(@"old",&reason),@"unknown refusal");
    NSCAssert(!ZagMigrationTransfer(@"old",@"new",plan,&reason) && updates==0,@"no unknown move");
    [items removeLastObject];
    seed(s1,@"test-a",@"new");
    NSCAssert(!ZagMigrationTransfer(@"old",@"new",plan,&reason) && updates==0,@"duplicate refusal");
    [items removeLastObject];
    items[0][(__bridge id)kSecAttrSynchronizable]=@YES;
    NSCAssert(!ZagMigrationSnapshot(@"old",&reason),@"sync refusal");
    items[0][(__bridge id)kSecAttrSynchronizable]=@NO;
    items[0][(__bridge id)kSecClass]=(__bridge id)kSecClassKey;
    NSCAssert(!ZagMigrationSnapshot(@"old",&reason),@"key refusal");
    items[0][(__bridge id)kSecClass]=(__bridge id)kSecClassGenericPassword;
    // A journal is persisted before any movement; test the real resume logic
    // with fake persistence and the mock Keychain, never the host Keychain.
    mockJournal=@{@"appID":@"old",@"vault":@"new",@"plan":plan,@"phase":@"forward"};
    NSCAssert(ZagMigrationResume(@"old",@"new",@"provider",errSecItemNotFound,&reason),@"journal forward");
    NSCAssert([mockJournal[@"phase"] isEqual:@"complete"],@"complete journal retained until marker");
    NSCAssert(ZagMigrationResume(@"old",@"new",@"provider",errSecSuccess,&reason) && !mockJournal,@"activated cleanup");
    NSCAssert(ZagMigrationTransfer(@"new",@"old",plan,&reason),@"reset fixture");
    mockJournal=@{@"appID":@"old",@"vault":@"new",@"plan":plan,@"phase":@"forward"};
    rejectService=s2;
    NSCAssert(!ZagMigrationResume(@"old",@"new",@"provider",errSecItemNotFound,&reason),@"failure locks");
    rejectService=nil;
    NSCAssert([ZagMigrationSnapshot(@"old",&reason) isEqual:plan] && !mockJournal,@"rollback completed");
    mockJournal=@{@"appID":@"old",@"vault":@"new",@"plan":plan,@"phase":@"forward"};
    failSave=YES;
    NSCAssert(!ZagMigrationResume(@"old",@"new",@"provider",errSecItemNotFound,&reason),@"journal failure locks");
    failSave=NO;
    NSCAssert(ZagMigrationResume(@"old",@"new",@"provider",errSecItemNotFound,&reason),@"restart resumes moved items");
    NSCAssert(ZagMigrationResume(@"old",@"new",@"provider",errSecSuccess,&reason),@"cleanup resumed");
    for (NSDictionary *row in items) NSCAssert([row[@"syntheticValue"] isEqual:@"unchanged"],@"no value modification");
    puts("PASS: real migration policy; forward, resume, partial recovery, unknown, duplicate, sync and key refusals");
    return 0;
} }
'''
with tempfile.TemporaryDirectory() as tmp:
    p=Path(tmp)
    journal_code=j[j.index("static BOOL ZagMigrationJournalValid("):]
    # Test without modifying the user's preferences. The activation sentinel
    # belongs to the Store, so the standalone harness supplies false.
    journal_code=journal_code.replace('[NSUserDefaults.standardUserDefaults boolForKey:@"ZagMainProfileVaultActivated"]','NO')
    (p/"main.m").write_text(src.replace("JOURNAL_CODE",journal_code))
    subprocess.run(["clang","-fobjc-arc","-framework","Foundation","-framework","Security","-I",str(r),str(p/"main.m"),"-o",str(p/"test")],check=True)
    subprocess.run([str(p/"test")],check=True)
