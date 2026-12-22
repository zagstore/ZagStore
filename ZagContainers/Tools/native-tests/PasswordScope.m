// Exercise the exact hook helpers against spies. No Keychain calls.
#import <Foundation/Foundation.h>
#import <Security/Security.h>
#include <assert.h>

static NSDictionary *lastQuery, *lastUpdate;
static int calls;
static OSStatus nextStatus;
static OSStatus orig_SecItemAdd(CFDictionaryRef query, CFTypeRef *result) {
    calls++;
    lastQuery = (__bridge NSDictionary *)query;
    if (result) *result = CFBridgingRetain(lastQuery);
    return nextStatus;
}
static OSStatus orig_SecItemCopyMatching(CFDictionaryRef query, CFTypeRef *result) {
    calls++;
    lastQuery = (__bridge NSDictionary *)query;
    if (result) *result = CFBridgingRetain(@[lastQuery]);
    return nextStatus;
}
static OSStatus orig_SecItemUpdate(CFDictionaryRef query, CFDictionaryRef update) {
    calls++;
    lastQuery = (__bridge NSDictionary *)query;
    lastUpdate = (__bridge NSDictionary *)update;
    return nextStatus;
}
static OSStatus orig_SecItemDelete(CFDictionaryRef query) {
    calls++;
    lastQuery = (__bridge NSDictionary *)query;
    return nextStatus;
}

#import "../../Host/ZagPasswordScope.h"

static void exercise(id kind, id field) {
    NSDictionary *query = @{(__bridge id)kSecClass: kind, field: @"same",
                            (__bridge id)kSecAttrAccount: @"user", (__bridge id)kSecReturnAttributes: @YES,
                            (__bridge id)kSecAttrAccessGroup: @"unavailable"};
    CFDictionaryRef input = (__bridge CFDictionaryRef)query;
    CFTypeRef result = NULL;
    zagPrefix = @"zag.A.";
    assert(ZagPasswordRead(input, &result, YES) == errSecSuccess);
    NSDictionary *added = CFBridgingRelease(result);
    assert([added[field] isEqual:@"same"] && !lastQuery[(__bridge id)kSecAttrAccessGroup]);
    assert([lastQuery[field] isEqual:@"zag.A.same"]);
    zagPrefix = @"zag.B.";
    assert(ZagPasswordRead(input, &result, NO) == errSecSuccess);
    NSArray *matches = CFBridgingRelease(result);
    assert([matches.firstObject[field] isEqual:@"same"] && [lastQuery[field] isEqual:@"zag.B.same"]);
    assert(ZagPasswordWrite(input, (__bridge CFDictionaryRef)@{field: @"renamed"}) == errSecSuccess);
    assert([lastUpdate[field] isEqual:@"zag.B.renamed"] && [lastQuery[field] isEqual:@"zag.B.same"]);
    assert(ZagPasswordWrite(input, (__bridge CFDictionaryRef)@{(__bridge id)kSecAttrAccount: @"new"}) == errSecSuccess);
    assert(!lastUpdate[field]);
    assert(ZagPasswordWrite(input, NULL) == errSecSuccess && [lastQuery[field] isEqual:@"zag.B.same"]);
    int before = calls;
    nextStatus = errSecParam;
    assert(ZagPasswordRead(input, NULL, NO) == errSecParam && calls == before + 1);
    nextStatus = errSecSuccess;
    NSDictionary *all = @{(__bridge id)kSecClass: kind};
    assert(ZagPasswordWrite((__bridge CFDictionaryRef)all, NULL) == errSecParam);
    zagPrefix = nil;
    assert(ZagPasswordRead(input, NULL, YES) == errSecParam && calls == before + 1);
}

int main(void) {
    @autoreleasepool {
        exercise((__bridge id)kSecClassGenericPassword, (__bridge id)kSecAttrService);
        exercise((__bridge id)kSecClassInternetPassword, (__bridge id)kSecAttrServer);
        puts("PASS: Password scope, returned attributes, update, delete and refusal paths");
    }
}
