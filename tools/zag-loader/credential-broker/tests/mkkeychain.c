// Test-only: creates one throwaway keychain file. Run with HOME set to a
// throwaway directory: the Security framework derives the user search list
// from $HOME, so the entry SecKeychainCreate adds lands in that directory's
// preferences, never in the user's. Refuses any path outside the throwaway HOME.
#include <Security/Security.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
int main(int argc, char **argv) {
    const char *home = getenv("HOME");
    if (argc != 3 || !home || !strstr(home, "/zag-broker-tests.") || strncmp(argv[1], home, strlen(home)) != 0) return 2;
    SecKeychainRef keychain = NULL;
    OSStatus s = SecKeychainCreate(argv[1], (UInt32)strlen(argv[2]), argv[2], false, NULL, &keychain);
    if (s != errSecSuccess) { fprintf(stderr, "create %d\n", (int)s); return 4; }
    SecKeychainSettings settings = { SEC_KEYCHAIN_SETTINGS_VERS1, false, false, INT_MAX };
    SecKeychainSetSettings(keychain, &settings);   // no auto-lock during tests
    CFRelease(keychain);
    return 0;
}
