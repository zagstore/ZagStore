// Build-time shim: lets LiveContainer's unmodified LCMachOUtils.m run on any Mac.
// The patcher edits iOS arm64 binaries, so the 64-bit Mach-O types are always used.
#include <mach-o/loader.h>
#include <mach-o/nlist.h>
typedef struct mach_header_64 mach_header_u;
typedef struct segment_command_64 segment_command_u;
typedef struct section_64 section_u;
typedef struct nlist_64 nlist_u;
#define LC_SEGMENT_U LC_SEGMENT_64
#include <stdint.h>
// Runtime-only symbol lookup (LCFindSymbolOffset) is never used by the patcher.
static inline void *litehook_find_symbol_file(const mach_header_u *header, const char *name) { (void)header; (void)name; return 0; }
