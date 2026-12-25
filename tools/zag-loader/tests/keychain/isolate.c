// Test-only: confines a helper's Keychain calls to one disposable keychain file.
// Loaded with DYLD_INSERT_LIBRARIES into unsigned test copies of the helpers;
// never part of a release. Keychain dialogs are disabled for the process. Fails closed: without ZAG_TEST_KEYCHAIN under
// ZAG_TEST_ROOT the process exits before any Keychain call is possible.
#include <Security/Security.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#define INTERPOSE(replacement, original) \
    __attribute__((used)) static struct { const void *r; const void *o; } interpose_##original \
    __attribute__((section("__DATA,__interpose"))) = { (const void *)replacement, (const void *)original };

static SecKeychainRef isolated;

static void note(const char *what) {
    const char *log = getenv("ZAG_TEST_LOG");
    if (!log) return;
    int fd = open(log, O_WRONLY | O_APPEND | O_CREAT, 0600);
    if (fd < 0) _exit(96);
    dprintf(fd, "%s\n", what);
    close(fd);
}

__attribute__((constructor)) static void confine(void) {
    const char *root = getenv("ZAG_TEST_ROOT"), *path = getenv("ZAG_TEST_KEYCHAIN");
    if (!root || !path || strlen(root) < 8 || strncmp(path, root, strlen(root)) != 0 || strstr(path, "/Library/Keychains/"))
        _exit(97);
    note("loaded");
}

// Opened before the first Keychain call; any failure ends the process.
static void ensure(void) {
    if (isolated) return;
    if (SecKeychainOpen(getenv("ZAG_TEST_KEYCHAIN"), &isolated) != errSecSuccess || !isolated) _exit(98);
    SecKeychainStatus status;
    if (SecKeychainGetStatus(isolated, &status) != errSecSuccess) _exit(99); // the file must exist
    // No macOS dialog can appear from a test process: interactive requests fail instead.
    if (SecKeychainSetUserInteractionAllowed(false) != errSecSuccess) _exit(95);
}

// macOS shows its unlock dialog even to a non-interactive process, so an item
// call on a locked test keychain ends the process instead (exit 94).
static void unlocked_or_exit(void) {
    SecKeychainStatus status = 0;
    if (SecKeychainGetStatus(isolated, &status) != errSecSuccess || !(status & kSecUnlockStateStatus)) {
        note("refused-locked");
        _exit(94);
    }
}

static CFMutableDictionaryRef confined(CFDictionaryRef query, int add) {
    ensure();
    unlocked_or_exit();
    CFMutableDictionaryRef copy = CFDictionaryCreateMutableCopy(NULL, 0, query);
    if (add) {
        CFDictionarySetValue(copy, kSecUseKeychain, isolated);
    } else {
        CFArrayRef list = CFArrayCreate(NULL, (const void **)&isolated, 1, &kCFTypeArrayCallBacks);
        CFDictionarySetValue(copy, kSecMatchSearchList, list);
        CFRelease(list);
    }
    return copy;
}

static OSStatus add(CFDictionaryRef a, CFTypeRef *r) { note("add"); CFMutableDictionaryRef q = confined(a, 1); OSStatus s = SecItemAdd(q, r); CFRelease(q); return s; }
static OSStatus copy(CFDictionaryRef a, CFTypeRef *r) { note("copy"); CFMutableDictionaryRef q = confined(a, 0); OSStatus s = SecItemCopyMatching(q, r); CFRelease(q); return s; }
static OSStatus update(CFDictionaryRef a, CFDictionaryRef c) { note("update"); CFMutableDictionaryRef q = confined(a, 0); OSStatus s = SecItemUpdate(q, c); CFRelease(q); return s; }
static OSStatus delete(CFDictionaryRef a) { note("delete"); CFMutableDictionaryRef q = confined(a, 0); OSStatus s = SecItemDelete(q); CFRelease(q); return s; }
static OSStatus copy_default(SecKeychainRef *k) { note("default"); ensure(); CFRetain(isolated); *k = isolated; return errSecSuccess; }

#pragma clang diagnostic ignored "-Wdeprecated-declarations"
INTERPOSE(add, SecItemAdd)
INTERPOSE(copy, SecItemCopyMatching)
INTERPOSE(update, SecItemUpdate)
INTERPOSE(delete, SecItemDelete)
INTERPOSE(copy_default, SecKeychainCopyDefault)
