#!/usr/bin/env python3
"""Profile reuse: pure synthetic checks; macOS also runs real policy and binding harnesses."""
import copy
import datetime
import hashlib
import importlib.util
import pathlib
import plistlib
import re
import subprocess
import sys
import tempfile

root=pathlib.Path(__file__).resolve().parents[1]
spec=importlib.util.spec_from_file_location("policy",root/"scripts/zag-stage-main-profile-runtime.py")
p=importlib.util.module_from_spec(spec);spec.loader.exec_module(p)
cert=b"synthetic-test-fixture"
fp=hashlib.sha1(cert).hexdigest()
team="TESTTEAM01"
appid=team+".example.store"
sample={"TeamIdentifier":[team],"DeveloperCertificates":[cert],"ExpirationDate":datetime.datetime.now()+datetime.timedelta(days=1),
        "Entitlements":{"application-identifier":appid,"com.apple.developer.team-identifier":team,
                        "keychain-access-groups":[team+".*"],"com.apple.security.application-groups":["group.example"],"get-task-allow":False}}
bundle,h,e=p.policy(sample,fp)
assert bundle=="example.store" and h["application-identifier"]==e["application-identifier"]==appid
assert h["keychain-access-groups"]==[appid+".ZagCredentialVault"]
assert e["keychain-access-groups"]==[appid+".ZagRuntimeProbe"]
assert h["keychain-access-groups"][0] not in e["keychain-access-groups"]+e["com.apple.security.application-groups"]+[appid]
# Build 84: memory keys are signed only when the profile grants them as true.
IML,EVA="com.apple.developer.kernel.increased-memory-limit","com.apple.developer.kernel.extended-virtual-addressing"
assert IML not in h and EVA not in h and IML not in e, "memory keys added without a grant"
granted=copy.deepcopy(sample);granted["Entitlements"].update({IML:True,EVA:1})
_,gh,ge=p.policy(granted,fp)
assert gh[IML] is True and ge[IML] is True, "granted increased memory limit not signed"
assert EVA not in gh and EVA not in ge, "non-boolean grant accepted"
assert set(gh)-set(h)=={IML} and set(ge)-set(e)=={IML}, "memory grant changed other entitlements"
for change in [lambda x:x["Entitlements"].update({"keychain-access-groups":[appid]}),
               lambda x:x["Entitlements"].update({"com.apple.security.application-groups":[]}),
               lambda x:x["Entitlements"].update({"com.apple.security.application-groups":["group.one","group.two"]}),
               lambda x:x["Entitlements"].update({"application-identifier":team+".*"}),
               lambda x:x.update({"DeveloperCertificates":[b"wrong"]}),
               lambda x:x.update({"ExpirationDate":datetime.datetime(2000,1,1)})]:
    bad=copy.deepcopy(sample);change(bad)
    try:p.policy(bad,fp)
    except SystemExit:pass
    else:raise AssertionError("incompatible profile accepted")
with tempfile.TemporaryDirectory() as tmp:
    d=pathlib.Path(tmp);app=d/"Feather.app";ext=app/"PlugIns/LiveProcess.appex";ext.mkdir(parents=True)
    (app/"Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier":"app.zagstore.ios","CFBundleExecutable":"Feather",
        "CFBundleVersion":"71","ZagRuntimeAppGroup":"group.original","ZagAutomaticSigningSetup":True,
        "CFBundleURLTypes":[{"CFBundleURLSchemes":["zagstore-app.zagstore.ios","other"]}],
        "BGTaskSchedulerPermittedIdentifiers":["app.zagstore.ios.refresh"]}))
    (ext/"Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier":"app.zagstore.ios.LiveProcess","CFBundleExecutable":"LiveProcess","CFBundleVersion":"71"}))
    p.stage(sample,fp,app,d,"71")
    info=plistlib.loads((app/"Info.plist").read_bytes())
    assert info["CFBundleIdentifier"]==bundle and info["ZagMainProfileReuse"] is True
    assert info["CFBundleURLTypes"][0]["CFBundleURLSchemes"]==["zagstore-"+bundle,"other"]
    assert info["BGTaskSchedulerPermittedIdentifiers"]==[bundle+".refresh"]
    assert plistlib.loads((ext/"Info.plist").read_bytes())["CFBundleIdentifier"]==bundle+".LiveProcess"
print("PASS: main-profile staging, authorized groups, six refusal controls")
r=root/"ZagContainers/LiveContainer"
s=(r/"LiveContainer/LCSharedUtils.m").read_text()
assert 'if (check != errSecItemNotFound ||' in s and 'ZagMainProfileVaultActivated' in s
assert 'if (legacy == 1)' in s and 'if (legacy != 0) return;' in s
assert 'if (status == errSecSuccess) return 1;' in s and 'if (status == errSecItemNotFound) continue;' in s
assert 'return ZagSharedKeychainState(appID, group) == 0;' in s
assert 'zagMainProfileCredentialBoundaryReady' in (r/"LiveProcess/main.m").read_text()
assert (r/"LiveContainerSwiftUI/Zag/ZagHostLibrary.swift").read_text().count("guard LCSharedUtils.zagMainProfileCredentialBoundaryReady()")==2
a=(root/"Feather/Utilities/ZagContainers/ZagContainerAppleID.swift").read_text()
assert 'runtimeProfileData == hostProfileData' in a and 'authorizedRuntimeAppID' in a
assert 'effective_groups.exclude_vault' in a and 'host.credentials.main_profile_ready' in a
w=(root/"Feather/Utilities/ZagStoreCredentialScope.swift").read_text()
# Explicit calls to the OS are confined to the centralized Store scope.
for q in (root/"Feather").rglob("*.swift"):
    if q.name=="ZagStoreCredentialScope.swift":continue
    assert not re.search(r'Security\.Sec(?:Item(?:Add|CopyMatching|Update|Delete)|KeyCreateRandomKey)\s*\(',q.read_text()),q
for f in ["SecItemAdd","SecItemCopyMatching","SecItemUpdate","SecItemDelete","SecKeyCreateRandomKey"]:
    assert "func "+f+"(" in w
print("PASS: both launch gates, persistent no-fallback scope, signed entitlement and credential routing checks")
if sys.platform!="darwin":
    print("SKIP: ObjC/Swift compiler harnesses require macOS")
    sys.exit(0)
with tempfile.TemporaryDirectory() as tmp:
    d=pathlib.Path(tmp)
    pure=s[s.index("static NSString *ZagMainProfileGroupForEntitlements("):s.index("static BOOL ZagUsesMainProfile")]
    (d/"policy.m").write_text('#import <Foundation/Foundation.h>\n'+pure+r'''
int main(void) { @autoreleasepool {
 NSString *t=@"TESTTEAM01", *b=@"example.store", *a=@"TESTTEAM01.example.store";
 NSString *v=[a stringByAppendingString:@".ZagCredentialVault"], *r=[a stringByAppendingString:@".ZagRuntimeProbe"];
 NSArray *g=@[@"group.example"];
 NSCAssert(ZagMainProfileGroupForEntitlements(g,a,t,@[v],b,YES),@"host");
 NSCAssert(ZagMainProfileGroupForEntitlements(g,a,t,@[r],b,NO),@"runner");
 NSCAssert(!ZagMainProfileGroupForEntitlements(g,a,t,@[v],b,NO),@"vault");
 NSCAssert(!ZagMainProfileGroupForEntitlements(g,a,t,@[r,v],b,NO),@"additional group");
 NSCAssert(!ZagMainProfileGroupForEntitlements(g,a,t,@[a],b,NO),@"implicit common");
 NSCAssert(!ZagMainProfileGroupForEntitlements(g,a,t,@[@"TESTTEAM01.*"],b,NO),@"wildcard");
 NSCAssert(!ZagMainProfileGroupForEntitlements(g,@"TESTTEAM01.other",t,@[r],b,NO),@"other identity");
 NSCAssert(!ZagMainProfileGroupForEntitlements(@[],a,t,@[r],b,NO),@"missing group");
 } return 0; }
''')
    subprocess.run(["clang","-fobjc-arc","-framework","Foundation",str(d/"policy.m"),"-o",str(d/"policy")],check=True)
    subprocess.run([str(d/"policy")],check=True)
    # Build the actual Store wrappers with a deterministic blocked-scope stub.
    # A second Swift source imports Security, as Store call sites do.
    # ErrSecMissingEntitlement for an empty query proves module-local binding,
    # and no query reaches the OS (no actual credential access).
    start=w.index("    static func group() -> String? {")
    end=w.index("\n    static func query",start)
    harness=w[:start]+'    static func group() -> String? { "" }\n'+w[end:]
    (d/"scope.swift").write_text(harness)
    (d/"main.swift").write_text('''import Foundation
import Security
let q = [String: Any]() as CFDictionary
precondition(SecItemCopyMatching(q,nil) == errSecMissingEntitlement)
precondition(SecItemAdd(q,nil) == errSecMissingEntitlement)
precondition(SecItemUpdate(q,q) == errSecMissingEntitlement)
precondition(SecItemDelete(q) == errSecMissingEntitlement)
precondition(SecKeyCreateRandomKey(q,nil) == nil)
print("PASS: cross-file Store Security calls resolve scoped wrappers")
''')
    subprocess.run(["swiftc",str(d/"scope.swift"),str(d/"main.swift"),"-o",str(d/"scope")],check=True)
    subprocess.run([str(d/"scope")],check=True)
print("PASS: actual Objective-C entitlement policy and Swift call binding")
