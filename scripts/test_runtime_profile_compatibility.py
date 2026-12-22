#!/usr/bin/env python3
"""Independent Build 69 compatibility checks; no account, signing or device."""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
def read(p):
    return (root / p).read_text()

base = "ZagContainers/LiveContainer/"
shared = read(base + "LiveContainer/LCSharedUtils.m")
signer = read("Feather/Utilities/Handlers/ZsignHandler.swift")
apple = read("Feather/Utilities/ZagContainers/ZagContainerAppleID.swift")
action = read("Feather/Utilities/ZagContainers/ZagContainerInstallAction.swift")
assert shared.index("appGroupID = ZagEntitledRuntimeGroup()") < shared.index("possibleAppGroups")
assert 'info[@"ZagRuntimeAppGroup"] != nil' in shared
assert 'SecTaskCopyValueForEntitlement(task, CFSTR("keychain-access-groups")' in shared
assert 'if (!LCSharedUtils.zagRuntimeGuestBundleRoot)' in read(base + "LiveProcess/main.m")
assert "try prepareSingleProfileStore" in signer
assert signer.index("try prepareSingleProfileStore") < signer.index("try _embedProvisioningProfileInAppExtensions")
assert signer.index("replacingRunningStore && runningHasRuntime") < signer.index("try fm.removeItem(at: runtime)")
assert 'target.contains("*") ? oldID : target' in signer
assert "ZagMobileProvision.parseAppleVerified" in signer
assert "ZagMobileProvision.parseAppleVerified" in apple
assert "runtimeKeychainGroups == [runtimeAppID]" in apple
assert "certificate == runtime.signer" in apple
assert "verifyImportedRuntime" in action
assert "method != .imported && method != .certificate" in action
assert "guard ZagContainerHandoff.hasEmbeddedRuntime else { return true }" in read("Feather/Utilities/ZagContainers/ZagRuntimeCredentialBoundary.swift")
print("PASS: profile-driven identity, single-profile compatibility, runtime and credential gates")
if sys.platform != "darwin":
    print("SKIP: real Objective-C and Swift policy harnesses require macOS")
    sys.exit(0)

with tempfile.TemporaryDirectory() as work:
    d = Path(work)
    policy = shared[shared.index("static NSString *ZagRuntimeGroupForEntitlements("):shared.index("// Reused main profile:")]
    (d / "group.m").write_text('#import <Foundation/Foundation.h>\n' + policy + r'''
int main(void) { @autoreleasepool {
    NSString *team = @"7S3MGZK59N", *host = @"com.cwd43.gu29", *ext = @"com.cwd43.gu29.LiveProcess";
    NSString *h = [team stringByAppendingFormat:@".%@",host], *e = [team stringByAppendingFormat:@".%@",ext];
    NSArray *provider = @[@"group.zunbengege.top"];
    NSCAssert([ZagRuntimeGroupForEntitlements(provider,h,team,@[h,@"com.apple.token"],host,YES) isEqual:provider[0]], @"provider host");
    NSCAssert([ZagRuntimeGroupForEntitlements(provider,e,team,@[e],ext,NO) isEqual:provider[0]], @"provider extension");
    NSCAssert(ZagRuntimeGroupForEntitlements(@[@"group.app.zagstore.runtime.FTB8PRW638"],h,team,@[h],host,YES), @"native");
    NSCAssert(!ZagRuntimeGroupForEntitlements(provider,h,team,@[e],ext,NO), @"wrong app");
    NSCAssert(!ZagRuntimeGroupForEntitlements(provider,e,team,@[h,e],ext,NO), @"host keychain");
    NSCAssert(!ZagRuntimeGroupForEntitlements(provider,e,team,@[@"7S3MGZK59N.*"],ext,NO), @"wildcard");
    NSCAssert(!ZagRuntimeGroupForEntitlements(provider,e,team,@[e,@"com.apple.token"],ext,NO), @"token group");
    NSCAssert(!ZagRuntimeGroupForEntitlements(@[],e,team,@[e],ext,NO), @"missing group");
    NSCAssert(!ZagRuntimeGroupForEntitlements(@[@"group.one",@"group.two"],e,team,@[e],ext,NO), @"ambiguous group");
    NSCAssert(!ZagRuntimeGroupForEntitlements(@[@1],e,team,@[e],ext,NO), @"malformed");
} return 0; }
''')
    subprocess.run(["clang", "-fobjc-arc", "-framework", "Foundation", str(d/"group.m"), "-o", str(d/"group")], check=True)
    subprocess.run([str(d/"group")], check=True)
    print("PASS: actual signed-entitlement selection accepts provider IDs and rejects unsafe identities")
    mapping = read("Feather/Utilities/FreeAccount/ZagFreeAccountProvisioning.swift")
    mapping = mapping[mapping.index("enum ZagBundleIdentifierMapping"):mapping.index("/// The integrated runtime host")]
    compat = read("Feather/Utilities/ZagEntitlementCompatibility.swift")
    compat = "enum ZagEntitlementCompatibility {\n" + compat[compat.index("    static func matches("):compat.index("/// Entitlement resolution for an imported signing identity.")]
    helper = signer[signer.index("enum ZagSingleProfileStoreCompatibility"): ]
    (d / "main.swift").write_text("import Foundation\nimport CoreFoundation\n" + "enum ZagDeveloperTeam { static func isValidIdentifier(_ s: String) -> Bool { s.count == 10 } }\n" + mapping + compat + helper + r'''
let fm = FileManager.default
let d = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
defer { try? fm.removeItem(at: d) }
let old = "app.zagstore.ios"
let mapped = "com.cwd43.gu29"
let profile = "7S3MGZK59N." + mapped
func make(_ name: String) throws -> URL {
    let app = d.appendingPathComponent(name + ".app")
    let ext = app.appendingPathComponent("PlugIns/LiveProcess.appex")
    try fm.createDirectory(at: ext, withIntermediateDirectories: true)
    try NSDictionary(dictionary: ["CFBundleIdentifier": old, "CFBundleExecutable":"Feather",
        "ZagRuntimeAppGroup":"group.app.zagstore.runtime", "ZagAutomaticSigningSetup":true,
        "ZagDesktopAccountBootstrap":true,
        "CFBundleURLTypes":[["CFBundleURLSchemes":["zagstore-" + old, "unrelated"]]],
        "BGTaskSchedulerPermittedIdentifiers":[old + ".refresh"]]).write(to:app.appendingPathComponent("Info.plist"))
    try NSDictionary(dictionary:["CFBundleIdentifier":old + ".LiveProcess","CFBundleExecutable":"LiveProcess"]).write(to:ext.appendingPathComponent("Info.plist"))
    return app
}
let app = try make("candidate")
try ZagSingleProfileStoreCompatibility.prepare(app: app, profileID: profile, runningIdentifier: nil, runningHasRuntime: false)
let info = NSDictionary(contentsOf: app.appendingPathComponent("Info.plist"))!
precondition(info["CFBundleIdentifier"] as? String == mapped)
precondition(info["BGTaskSchedulerPermittedIdentifiers"] as? [String] == [mapped + ".refresh"])
precondition((info["CFBundleURLTypes"] as? [[String:Any]])?.first?["CFBundleURLSchemes"] as? [String] == ["zagstore-" + mapped, "unrelated"])
precondition(!fm.fileExists(atPath:app.appendingPathComponent("PlugIns/LiveProcess.appex").path))
let update = try make("update")
do {
    try ZagSingleProfileStoreCompatibility.prepare(app:update,profileID:profile,runningIdentifier:mapped,runningHasRuntime:true)
    fatalError("downgrade accepted")
} catch {}
precondition(fm.fileExists(atPath:update.appendingPathComponent("PlugIns/LiveProcess.appex").path))
let wildcard = try make("wildcard")
try ZagSingleProfileStoreCompatibility.prepare(app:wildcard,profileID:"7S3MGZK59N.*",runningIdentifier:nil,runningHasRuntime:false)
precondition(NSDictionary(contentsOf:wildcard.appendingPathComponent("Info.plist"))?["CFBundleIdentifier"] as? String == old)
print("PASS: actual single-profile Store staging, identifier remap, wildcard, downgrade protection")
''')
    subprocess.run(["swiftc", str(d/"main.swift"), "-o", str(d/"swift-policy")], check=True)
    subprocess.run([str(d/"swift-policy")], check=True)
