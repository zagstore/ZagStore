// SPDX-License-Identifier: AGPL-3.0-or-later
// Zag Containers: LiveContainer's guest executable patch (see ZagLCPatch.m).
#import <Foundation/Foundation.h>

typedef NS_ENUM(int, ZagLCPrepareResult) {
	ZagLCPrepareOK = 0,
	ZagLCPrepareFailed = 1,
	ZagLCPrepareEncrypted = 2,
	ZagLCPrepareNoARM64 = 3,
};

/// Converts the guest's main executable into a dylib in place, exactly as
/// LiveContainer does. Returns a ZagLCPrepareResult.
int ZagLCPrepareGuestExecutable(NSString *bundlePath, NSString *executable, BOOL *segCountMismatch, NSString **error);
