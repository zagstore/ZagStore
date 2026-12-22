#!/usr/bin/env python3
"""Static integration and macOS actual Swift entitlement parsing controls."""
import pathlib, sys, tempfile, plistlib, struct, subprocess
root=pathlib.Path(sys.argv[1] if len(sys.argv)>1 else "/private/tmp/ZagContainers-RuntimeSecurity")
R="ZagContainers/LiveContainer/"
def read(p): return (root/p).read_text()
host=read(R+"LiveContainerSwiftUI/Zag/ZagHostLibrary.swift")
shared=read(R+"LiveContainer/LCSharedUtils.m")
action=read("Feather/Utilities/ZagContainers/ZagContainerInstallAction.swift")
handoff=read("Feather/Utilities/ZagContainers/ZagContainerHandoff.swift")
assert 'CFGetTypeID(value) == CFBooleanGetTypeID()' in shared
assert 'SecTaskCopyValueForEntitlement(task, CFSTR("get-task-allow"), NULL)' in shared
assert 'NSUserDefaults.standardUserDefaults' in shared[shared.index('+ (BOOL)zagContainersHostAllowed {'):shared.index('+ (NSURL *)zagRuntimeGuestBundleRoot {')]
assert 'CFGetTypeID(flag) == CFBooleanGetTypeID()' in host
assert 'ZagInstalledContainerCapability.extensionSupportsDevelopment' in host
assert 'ZagRuntimeSharedStorage.supportsDevelopmentContainers()' in handoff
assert 'supportsContainers && preference' in handoff
assert action.count("guard ZagContainerHandoff.containerActionsEnabled(preference: ZagContainerHandoff.containersPreference)")==4
assert 'method != .imported && method != .certificate' in action
assert host.count("guard ZagRuntimeSharedStorage.containersHostAllowed()")==3
for p in ["LiveContainerSwiftUI/Zag/ZagRuntimeSignedPackageBridge.swift","LiveContainerSwiftUI/Models/LCAppModel.swift"]:
    assert "guard ZagRuntimeSharedStorage.containersHostAllowed()" in read(R+p)
lp=read(R+"LiveProcess/main.m")
assert lp.index("![LCSharedUtils zagDevelopmentSigningEnabled]")<lp.index('LCRuntimeCheckpoint(@"signing-gate-passed"')
assert "ZAG-EXECMAP-DIAGNOSTIC" not in lp
cell=read("Feather/Views/Library/LibraryCellView.swift")
assert cell.count(".disabled(!ZagContainerHandoff.containerActionsEnabled(preference: containersEnabled))")==2
assert 'ZagContainerHandoff.declaresContainers' in read("Feather/Views/Library/LibraryView.swift")
assert '.disabled(!ZagContainerHandoff.supportsContainers)' in read("Feather/Views/Settings/SettingsView.swift")
ui=read(R+"LiveContainerSwiftUI/Zag/ZagContainersView.swift")
assert ui.count("guard canRunGuests else")==4
assert 'ZagButton("Restore Backup…"' in ui and 'Remove App, Keep Data' in ui
apple=read("Feather/Utilities/ZagContainers/ZagContainerAppleID.swift")
assert apple.count('entitlements[ZagFreeAccountEntitlements.getTaskAllowKey] == .bool(true)')==2
print("PASS: actual signed host/runner checks; both menu actions, backend, imports, launch, preference and credential gates")
if sys.platform!="darwin":
    print("SKIP: Swift/Foundation runtime parser controls require macOS")
    sys.exit(0)
# Real Swift parser, generated thin Mach-O fixtures. Values are synthetic only.
parser=host[host.index("private enum ZagRuntimeInstalledEntitlements {"):host.index("private enum ZagInstalledContainerCapability")]
def fixture(value):
    payload=plistlib.dumps(value)
    blob=struct.pack(">II",0xfade7171,8+len(payload))+payload
    signature=struct.pack(">IIIII",0xfade0cc0,20+len(blob),1,5,20)+blob
    header=struct.pack("<8I",0xfeedfacf,0x100000c,0,2,1,16,0,0)
    return header+struct.pack("<4I",0x1d,16,48,len(signature))+signature
with tempfile.TemporaryDirectory() as tmp:
    d=pathlib.Path(tmp)
    for name, value in [("dev",True),("dist",False),("number",1),("string","true"),("missing",None)]:
        (d/name).write_bytes(fixture({} if value is None else {"get-task-allow":value}))
    (d/"malformed").write_bytes(b"not Mach-O")
    (d/"main.swift").write_text("import Foundation\nimport CoreFoundation\n"+parser+'''
let root = URL(fileURLWithPath: CommandLine.arguments[1])
func supports(_ name: String) -> Bool {
    guard let e = try? ZagRuntimeInstalledEntitlements.entitlements(at: root.appendingPathComponent(name)),
          let flag = e["get-task-allow"] as? NSNumber,
          CFGetTypeID(flag) == CFBooleanGetTypeID() else { return false }
    return flag.boolValue
}
precondition(supports("dev"))
for x in ["dist","number","string","missing","malformed"] { precondition(!supports(x), x) }
print("PASS: real installed-entitlement reader, development and five refusal controls")
''')
    subprocess.run(["xcrun","swiftc",str(d/"main.swift"),"-o",str(d/"test")],check=True)
    subprocess.run([str(d/"test"),str(d)],check=True)
