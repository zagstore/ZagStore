// zcpatch: prepares one guest executable for LiveContainer using LiveContainer's own patcher.
// Usage: zcpatch <App.app>   Exit 0 = patched, 2 = encrypted, 3 = no arm64 slice, 1 = error.
#import <Foundation/Foundation.h>
#import "LCMachOUtils.h"

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc != 2) { fprintf(stderr, "usage: zcpatch <App.app>\n"); return 1; }
        NSString *bundle = [NSString stringWithUTF8String:argv[1]];
        NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:[bundle stringByAppendingPathComponent:@"Info.plist"]];
        NSString *name = info[@"CFBundleExecutable"];
        if (![name isKindOfClass:NSString.class] || [name containsString:@"/"]) { fprintf(stderr, "invalid CFBundleExecutable\n"); return 1; }
        NSString *exec = [bundle stringByAppendingPathComponent:name];
        __block BOOL arm64 = NO, encrypted = NO; __block int flags = 0;
        NSString *error = LCParseMachO(exec.fileSystemRepresentation, false, ^(const char *path, struct mach_header_64 *header, int fd, void *ptr, uint64_t size) {
            if (header->cputype == CPU_TYPE_ARM64) {
                arm64 = YES;
                if (!LCIsMachOEncrypted(header)) flags |= LCPatchExecSlice(path, header, size, false);
            }
            encrypted |= LCIsMachOEncrypted(header);
        });
        if (error) { fprintf(stderr, "%s\n", error.UTF8String); return 1; }
        if (encrypted) { fprintf(stderr, "encrypted: provide a decrypted app\n"); return 2; }
        if (!arm64) { fprintf(stderr, "no arm64 slice\n"); return 3; }
        LCPatchAppBundleFixupARM64eSlice([NSURL fileURLWithPath:bundle]);
        printf("{\"segCountMismatch\":%s}\n", (flags & (PATCH_EXEC_RESULT_SEG_COUNT_MISMATCH | PATCH_EXEC_RESULT_MISALIGNED_LINKEDIT_STRING_POOL)) ? "true" : "false");
        return 0;
    }
}
