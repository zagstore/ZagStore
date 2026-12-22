#!/usr/bin/env python3
"""Writes DockDragTest.xcodeproj (app + UI tests) next to this script.
Usage: make-project.py <out dir>  (sources are App/*.swift, UITests/*.swift in <out dir>)"""
import sys, os
out = sys.argv[1]
ids = iter("%024X" % (0xB88000000000000000000000 + i) for i in range(1, 200))
I = lambda: next(ids)
app_files = sorted(f for f in os.listdir(f"{out}/App") if f.endswith(".swift"))
test_files = sorted(f for f in os.listdir(f"{out}/UITests") if f.endswith(".swift"))
proj, root_group, app_group, test_group, products = I(), I(), I(), I(), I()
app_t, test_t, app_prod, test_prod = I(), I(), I(), I()
app_src_phase, test_src_phase, dep, proxy = I(), I(), I(), I()
proj_cl, app_cl, test_cl = I(), I(), I()
pd, pr, ad, ar, td, tr = (I() for _ in range(6))
o = []
fref = {}; bfile = {}
for grp, files in (("App", app_files), ("UITests", test_files)):
    for f in files:
        fref[(grp, f)] = I(); bfile[(grp, f)] = I()
        o.append(f'{fref[(grp,f)]} = {{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = "{f}"; sourceTree = "<group>"; }};')
        o.append(f'{bfile[(grp,f)]} = {{isa = PBXBuildFile; fileRef = {fref[(grp,f)]}; }};')
o.append(f'{app_prod} = {{isa = PBXFileReference; explicitFileType = wrapper.application; path = DockDragTest.app; sourceTree = BUILT_PRODUCTS_DIR; }};')
o.append(f'{test_prod} = {{isa = PBXFileReference; explicitFileType = wrapper.cfbundle; path = DockDragUITests.xctest; sourceTree = BUILT_PRODUCTS_DIR; }};')
L = lambda xs: "(" + ", ".join(xs) + ")"
o.append(f'{root_group} = {{isa = PBXGroup; children = {L([app_group, test_group, products])}; sourceTree = "<group>"; }};')
o.append(f'{app_group} = {{isa = PBXGroup; children = {L([fref[("App",f)] for f in app_files])}; path = App; sourceTree = "<group>"; }};')
o.append(f'{test_group} = {{isa = PBXGroup; children = {L([fref[("UITests",f)] for f in test_files])}; path = UITests; sourceTree = "<group>"; }};')
o.append(f'{products} = {{isa = PBXGroup; children = {L([app_prod, test_prod])}; name = Products; sourceTree = "<group>"; }};')
o.append(f'{app_src_phase} = {{isa = PBXSourcesBuildPhase; files = {L([bfile[("App",f)] for f in app_files])}; }};')
o.append(f'{test_src_phase} = {{isa = PBXSourcesBuildPhase; files = {L([bfile[("UITests",f)] for f in test_files])}; }};')
o.append(f'{proxy} = {{isa = PBXContainerItemProxy; containerPortal = {proj}; proxyType = 1; remoteGlobalIDString = {app_t}; remoteInfo = DockDragTest; }};')
o.append(f'{dep} = {{isa = PBXTargetDependency; target = {app_t}; targetProxy = {proxy}; }};')
common = 'SDKROOT = iphoneos; IPHONEOS_DEPLOYMENT_TARGET = 17.0; SWIFT_VERSION = 5.0; GENERATE_INFOPLIST_FILE = YES; CODE_SIGN_STYLE = Manual; CODE_SIGN_IDENTITY = "-"; DEVELOPMENT_TEAM = ""; TARGETED_DEVICE_FAMILY = "1,2"; ONLY_ACTIVE_ARCH = YES; ENABLE_TESTABILITY = YES;'
for cid, name in ((pd, "Debug"), (pr, "Release")):
    o.append(f'{cid} = {{isa = XCBuildConfiguration; buildSettings = {{ {common} }}; name = {name}; }};')
appset = 'PRODUCT_NAME = DockDragTest; PRODUCT_BUNDLE_IDENTIFIER = local.zagstore.build88-dock-test; INFOPLIST_KEY_UILaunchScreen_Generation = YES; INFOPLIST_KEY_UIApplicationSupportsIndirectInputEvents = YES;'
testset = 'PRODUCT_NAME = DockDragUITests; PRODUCT_BUNDLE_IDENTIFIER = local.zagstore.build88-dock-uitests; TEST_TARGET_NAME = DockDragTest;'
for cid, name, s in ((ad, "Debug", appset), (ar, "Release", appset), (td, "Debug", testset), (tr, "Release", testset)):
    o.append(f'{cid} = {{isa = XCBuildConfiguration; buildSettings = {{ {s} }}; name = {name}; }};')
for cl, a, b in ((proj_cl, pd, pr), (app_cl, ad, ar), (test_cl, td, tr)):
    o.append(f'{cl} = {{isa = XCConfigurationList; buildConfigurations = ({a}, {b}); defaultConfigurationName = Debug; }};')
o.append(f'{app_t} = {{isa = PBXNativeTarget; buildConfigurationList = {app_cl}; buildPhases = ({app_src_phase}); dependencies = (); name = DockDragTest; productName = DockDragTest; productReference = {app_prod}; productType = "com.apple.product-type.application"; }};')
o.append(f'{test_t} = {{isa = PBXNativeTarget; buildConfigurationList = {test_cl}; buildPhases = ({test_src_phase}); dependencies = ({dep}); name = DockDragUITests; productName = DockDragUITests; productReference = {test_prod}; productType = "com.apple.product-type.bundle.ui-testing"; }};')
o.append(f'{proj} = {{isa = PBXProject; attributes = {{ LastUpgradeCheck = 2600; TargetAttributes = {{ {test_t} = {{ TestTargetID = {app_t}; }}; }}; }}; buildConfigurationList = {proj_cl}; compatibilityVersion = "Xcode 14.0"; mainGroup = {root_group}; productRefGroup = {products}; projectDirPath = ""; projectRoot = ""; targets = ({app_t}, {test_t}); }};')
pbx = "// !$*UTF8*$!\n{ archiveVersion = 1; classes = {}; objectVersion = 56; objects = {\n" + "\n".join(o) + f"\n}}; rootObject = {proj}; }}\n"
d = f"{out}/DockDragTest.xcodeproj"; os.makedirs(f"{d}/xcshareddata/xcschemes", exist_ok=True)
open(f"{d}/project.pbxproj", "w").write(pbx)
ref = lambda t, n, p: f'<BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{t}" BuildableName="{p}" BlueprintName="{n}" ReferencedContainer="container:DockDragTest.xcodeproj"></BuildableReference>'
open(f"{d}/xcshareddata/xcschemes/DockDragTest.xcscheme", "w").write(f'''<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion="2600" version="1.7">
<BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES"><BuildActionEntries>
<BuildActionEntry buildForTesting="YES" buildForRunning="YES" buildForProfiling="NO" buildForArchiving="NO" buildForAnalyzing="NO">{ref(app_t,"DockDragTest","DockDragTest.app")}</BuildActionEntry>
</BuildActionEntries></BuildAction>
<TestAction buildConfiguration="Debug" selectedDebuggerIdentifier="" selectedLauncherIdentifier="Xcode.IDEFoundation.Launcher.PosixSpawn" shouldUseLaunchSchemeArgsEnv="YES">
<Testables><TestableReference skipped="NO">{ref(test_t,"DockDragUITests","DockDragUITests.xctest")}</TestableReference></Testables>
<MacroExpansion>{ref(app_t,"DockDragTest","DockDragTest.app")}</MacroExpansion>
</TestAction>
<LaunchAction buildConfiguration="Debug" selectedDebuggerIdentifier="" selectedLauncherIdentifier="Xcode.IDEFoundation.Launcher.PosixSpawn" launchStyle="0" useCustomWorkingDirectory="NO" ignoresPersistentStateOnLaunch="NO" debugDocumentVersioning="YES" debugServiceExtension="internal" allowLocationSimulation="YES">
<BuildableProductRunnable runnableDebuggingMode="0">{ref(app_t,"DockDragTest","DockDragTest.app")}</BuildableProductRunnable></LaunchAction>
</Scheme>
''')
print("wrote", d)
