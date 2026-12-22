#!/usr/bin/env python3
"""Focused source and entitlement regression checks for the Zag runtime boundary."""
from pathlib import Path
import plistlib
import re

root = Path(__file__).resolve().parents[1]
runtime = root / "ZagContainers/LiveContainer"
read = lambda rel: (root / rel).read_text()

# The XPC server accepts exact command shapes, validates primitive values,
# authenticates the peer PID, and requires secure archive coding.
server = (runtime / "LiveContainer/LivePlugInSupport/LivePlugInServer.m").read_text()
client = (runtime / "LiveProcess/LivePlugIn.m").read_text()
ipc = (runtime / "LiveContainer/LivePlugInSupport/GuestIPCValidation.m").read_text()
assert "xpc_dictionary_get_count(event) != 1" in server
assert "xpc_dictionary_get_count(event) == 2" in server
assert "xpc_dictionary_get_count(request) == 1" in server
assert "LCXPCConnectionGetPID(self.connection) != self.pid" in server
assert "requiringSecureCoding:YES" in server and "16 * 1024 * 1024" in server
assert "unarchivedObjectOfClasses:allowedClasses" in client
assert "LCIsLaunchPropertyList(payload, 0)" in client
assert all(t in ipc for t in ("NSString.class", "NSNumber.class", "NSDate.class", "NSData.class", "NSArray.class", "NSDictionary.class"))
assert "depth > 24" in ipc and "count] > 4096" in ipc and "8 * 1024 * 1024" in ipc
assert "NSNull.class" not in ipc and "NSURL.class" not in ipc

# Runtime launch payload validation and scoped-bookmark cleanup are exercised
# by the compiled Objective-C regression harness.
validator = (runtime / "LiveProcess/RuntimeLaunchValidator.m").read_text()
main = (runtime / "LiveProcess/main.m").read_text()
# Same checks as LCValidateRuntimeLaunchInfo (asserted below), with a reason.
assert "LCRuntimeLaunchInfoRejection(appInfo)" in main and "return LCRuntimeLaunchInfoRejection(value) == nil;" in validator
assert "LCResolveRuntimeBookmarks(bookmarks" in main
assert "[resolved removeAllObjects]" in validator and "stopAccessing(url)" in validator
assert "LCSharedSigningMaterialIsAbsent(sharedDefaults)" in main
credential_boundary = read("Feather/Utilities/ZagContainers/ZagRuntimeCredentialBoundary.swift")
store_startup = read("Feather/FeatherApp.swift")
assert "purgeLegacySharedSigningMaterial()" in store_startup
assert "shared.removeObject(forKey: key)" in credential_boundary and "shared.synchronize()" in credential_boundary
assert "ZAG_RUNTIME_SECURITY_LAB" in credential_boundary
assert "ZagLab.synthetic.runtime-boundary" in credential_boundary
assert "ZagSecurityLab.createFixtures()" in credential_boundary
assert "kSecAttrAccessibleWhenUnlockedThisDeviceOnly" in (runtime / "LiveContainerSwiftUI/Zag/ZagSecurityLab.swift").read_text()
assert "LCSharedUtils.isIntegratedZagStore" in (runtime / "LiveContainerSwiftUI/Utilities/LCUtils.m").read_text()
assert "!LCSharedUtils.isIntegratedZagStore" in (runtime / "LiveContainerSwiftUI/Views/Settings/LCSettingsView.swift").read_text()

# No decoder class-validation bypass, dyld library-validation bypass, or
# arbitrary payload dylib path remains. Normal F_CHECK_LV validation remains.
security_sources = "\n".join(p.read_text(errors="replace") for p in runtime.rglob("*") if p.is_file() and p.suffix in {".m", ".h", ".c"})
for forbidden in ("_validateAllowedClass:forKey:allowingInvocations:", "bypass_linkedit_checks", "init_bypassDyldLibValidation", "customPayloadDylib", "_builtin_vm_protect"):
    assert forbidden not in security_sources, f"forbidden runtime mechanism found: {forbidden}"
assert "F_CHECK_LV" in (runtime / "LiveContainer/LCMachOUtils.m").read_text()
assert "vm_protect(" in (runtime / "LiveContainer/Tweaks/Dyld.m").read_text()
dyld_protection = (runtime / "LiveContainer/Tweaks/Dyld.m").read_text()
bootstrap_protection = (runtime / "LiveContainer/LCBootstrap.m").read_text()
assert "os_thread_self_restrict_tpro_to_rw" not in dyld_protection + bootstrap_protection
assert "vm_protect denied guest Mach-O header write" in dyld_protection
assert "vm_protect denied dyld vtable update" in dyld_protection
assert "failed to restore dyld vtable read-only protection" in dyld_protection
assert "return NULL;" in dyld_protection[dyld_protection.index("vm_protect denied dlopen lock update"):]
assert "return -1;" in bootstrap_protection[bootstrap_protection.index("vm_protect denied dyld configuration update"):]
assert "failed to restore dyld configuration read-only protection" in bootstrap_protection
assert "The OS denied the guest executable-path memory update." in bootstrap_protection
litehook = (runtime / "litehook/src/litehook.c").read_text()
assert "kr = litehook_unprotect((vm_address_t)toHook, 5*4);\n\tif (kr != KERN_SUCCESS) return kr;" in litehook
assert "failed to restore executable protection after hook" in litehook
assert "denied symbol pointer update" in litehook
assert "failed to restore symbol pointer protection" in litehook
assert "os_thread_self_restrict_tpro_to_rw" not in litehook
assert "os_thread_self_restrict_tpro_to_ro" not in litehook
assert "msr s3_6_c15_c1_5" not in litehook

# App and guest runtime share only the dedicated non-credential data group.
app_ent = plistlib.loads((root / "Feather/Supporting Files/Feather.entitlements").read_bytes())
guest_ent = plistlib.loads((runtime / "LiveProcess/LiveProcess.entitlements").read_bytes())
runtime_group = "$(APP_GROUP_ZAG_RUNTIME)"
assert app_ent.get("com.apple.security.application-groups") == [runtime_group]
assert guest_ent.get("com.apple.security.application-groups") == [runtime_group]
assert "keychain-access-groups" not in app_ent
guest_keychain = guest_ent.get("keychain-access-groups", [])
assert len(guest_keychain) == 128
assert all(group.startswith("$(AppIdentifierPrefix)com.kdt.livecontainer.shared") for group in guest_keychain)
assert all("zagstore" not in group.lower() and "feather" not in group.lower() for group in guest_keychain)

# Store hands off only a signed package; the runtime inspects it before install.
bridge = (runtime / "LiveContainerSwiftUI/Zag/ZagRuntimeSignedPackageBridge.swift").read_text()
assert "install(package: URL)" in bridge
assert bridge.index("installer.inspect(package: package)") < bridge.index("ZagHostLibrary.install(package: package, approved: review)")
bridge_code = re.sub(r"//.*", "", bridge)
assert not re.search(r"p12|password|certificateData|privateKey|provisioningProfile", bridge_code, re.I)
install_action = read("Feather/Utilities/ZagContainers/ZagContainerInstallAction.swift")
assert "ZagRuntimeSignedPackageBridge.install(package: prepared.package)" in install_action
assert "appleID || ZagContainerHandoff.hasEmbeddedRuntime" not in install_action
assert "verifyImportedRuntime(certificate: der" in install_action
assert "method != .imported && method != .certificate" in install_action
assert "ZagContainerAppleID.prepareEmbeddedRuntime()" in install_action
assert "identity.sign($0, identifier: host)" in install_action
native_identity = read("Feather/Utilities/ZagContainers/ZagContainerAppleID.swift")
embedded_signer = native_identity[native_identity.index("static func prepareEmbeddedRuntime"):
                                  native_identity.index("func seal(_ payload:")]
for check in ("ZagMobileProvision.parseAppleVerified", "ZagNativeAccountInstall.runningSigningScope",
              "ZagNativeAccountInstall.secrets.load", "ZagKeychainSigningKeyFactory.verify",
              'runtime.bundleIdentifier == runtimeID',
              'runtimeAppID = "\\(expectedTeam).\\(runtimeID)"',
              'host.profile.application_identifier', 'LiveProcess.profile.application_identifier',
              'host.profile.authorizes_executable_certificate', 'LiveProcess.profile.authorizes_executable_certificate',
              'host.signed_entitlements.within_profile', 'LiveProcess.signed_entitlements.within_profile',
              'host.signed_entitlements.application_identifier', 'LiveProcess.signed_entitlements.application_identifier',
              'host.signed_entitlements.team', 'LiveProcess.signed_entitlements.team',
              'host.signed_keychain_access_groups.include_host_default',
              'LiveProcess.keychain_groups.isolated_from_host', 'keychainGroupsAreIsolated',
              'native_identity.active_certificate_matches_host',
              'native_identity.certificate_equals_host', 'native_identity.public_key_matches_certificate',
              'runtimeSigners.isEmpty', 'runtime.bundleURL.appendingPathComponent("embedded.mobileprovision")'):
    assert check in embedded_signer, f"embedded native signing guard missing: {check}"
assert 'signers.isEmpty ? "no verifiable CMS signer certificate"' in embedded_signer
assert 'runtimeSigners.isEmpty ? "no verifiable CMS signer certificate"' in embedded_signer
assert 'if let error = audit.error { throw error }' in embedded_signer
assert 'host.profile.authorizes_runtime_group' in embedded_signer
assert 'LiveProcess.profile.authorizes_runtime_group' in embedded_signer
assert 'LiveProcess.profile.denies_host_keychain_group' not in embedded_signer, "profile wildcard is an entitlement ceiling, not an effective process grant"
assert 'host.signed_entitlements.runtime_group' in embedded_signer
assert 'LiveProcess.signed_entitlements.runtime_group' in embedded_signer
assert 'validatedHostGroups = hostGroups ?? []' in embedded_signer
assert 'validatedRuntimeGroups = runtimeGroups ?? []' in embedded_signer
assert 'Recovery.embedded' not in native_identity
assert 'embeddedRuntimeIdentity()' not in embedded_signer, "native signing audit must use only Apple-CMS-verified profile content"
assert 'sha256Fingerprint' in read("Feather/Utilities/ZagNativeAccountInstall.swift")
assert 'Copy Diagnostic' in install_action and 'UIPasteboard.general.string = error.report' in install_action
assert 'private-key bytes remain outside this process' in embedded_signer
assert 'keyIsInKeychain' in embedded_signer
assert "ZagNativeAccountInstall.secrets.load" in native_identity
assert 'no persisted signing identity for the selected Apple ID/team' in embedded_signer
assert 'the selected Apple ID has a different persisted certificate' in embedded_signer
assert 'multiple matching identity records exist' in embedded_signer
assert 'persistedSigningScopes(signer: signer, team: expectedTeam)' in embedded_signer
native_install = read("Feather/Utilities/ZagNativeAccountInstall.swift")
assert 'if active.count == 1 { return active[0] }' in native_install
assert 'if active.count > 1 { return nil }' in native_install
enrollment = native_install[native_install.index("static func enrollRunningInstallation"):
                            native_install.index("private static func runInlineUnrecorded")]
assert 'ZagContainerAppleID.prepareEmbeddedRuntime()' in enrollment
assert 'Set(error.failedChecks).isSubset(of: repairable)' in enrollment
assert 'Bundle.main.bundleURL' in enrollment and 'requiredInstalledIdentifier: identifier' in enrollment
assert 'requiredScope: scope' in enrollment and 'installAfterSigning: true' in enrollment
assert 'PlugIns/LiveProcess.appex' in native_install
assert 'main.originalBundleIdentifier == "app.zagstore.containers.dev" && !containsIntegratedRuntime' in native_install
assert 'Set Up Apple ID Signing for This Install' in read("Feather/Views/Settings/FreeAccount/ZagAppleSigningSettingsView.swift")
assert 'are never sent to LiveProcess' in native_install
# Build 53 regression: the enrollment action must never be hidden behind
# `recovery` or silent prerequisites; blockers are stated, and the Install in
# Container failure offers the repair only for the two ownership checks.
running = read("Feather/Utilities/ZagRunningInstallation.swift")
settings_view = read("Feather/Views/Settings/FreeAccount/ZagAppleSigningSettingsView.swift")
assert 'var offersNativeIdentityEnrollment: Bool' in running
assert 'func enrollmentBlocker(accountID: UUID?) -> String?' in running
assert 'ZagRPPairingCore.shared.hasSavedPairing' in running and 'not shared with the Store that originally installed' in running
assert 'enum ZagRunningIdentityEnrollment' in running and 'Existing certificates are never revoked' in running
assert 'revoke' not in running[running.index('enum ZagRunningIdentityEnrollment'):].replace('never revoked', '').replace('Nothing is revoked', '')
card = settings_view[settings_view.index('if runningInstallation.offersNativeIdentityEnrollment'):]
card = card[:card.index('.padding(16)')]
assert 'runningInstallation.recovery' not in card
assert '.disabled(blocker != nil' in card and 'Set Up Apple ID Signing for This Install' in card
recovery_block = settings_view[settings_view.index('if let recovery = runningInstallation.recovery'):settings_view.index('if runningInstallation.offersNativeIdentityEnrollment')]
assert 'Set Up Apple ID Signing' not in recovery_block
assert 'ZagRunningIdentityEnrollment.isRepairable(error)' in install_action
assert 'ZagRunningIdentityEnrollment.present()' in install_action
assert "ZagRuntimeSignedPackageBridge.install(package: prepared.package)" in install_action
assert "if ZagContainerHandoff.hasEmbeddedRuntime" in install_action
assert 'Bundle.main.bundleIdentifier.map({ $0 + ".LiveProcess" })' in install_action
assert 'return (storeIdentifier, true)' in install_action
project = read("Feather.xcodeproj/project.pbxproj")
assert "LiveContainerSwiftUI.framework in Frameworks" in project
assert "LiveContainerSwiftUI.framework in Embed Frameworks" in project
assert "LiveContainerSwiftUI dependency" in project
development = read("Feather/Utilities/FreeAccount/ZagFreeAccountProvisioner.swift")
assert 'identifier.hasPrefix("app.zagstore.ios.")' in development
assert '?? "app.zagstore.containers.dev"' in development
info_plist = plistlib.loads((root / "Feather/Resources/Info.plist").read_bytes())
assert info_plist.get("ZagRuntimeAppGroup") == "$(APP_GROUP_ZAG_RUNTIME)"
provisioning = read("Feather/Utilities/FreeAccount/ZagFreeAccountProvisioning.swift")
assert 'enum ZagEmbeddedRuntimeAppGroupRequest' in provisioning
assert 'group.app.zagstore.runtime' in provisioning
assert 'mappedHostIdentifier == runningHostIdentifier' in provisioning
assert 'profileAndResolvedEntitlementsGrantOnlyRuntimeGroup' in provisioning
native_install = read("Feather/Utilities/ZagNativeAccountInstall.swift")
assert 'ZagEmbeddedRuntimeAppGroupRequest.shouldRequest' in native_install
assert 'ZagEmbeddedRuntimeAppGroupRequest.addingRequest(to: main.entitlements)' in native_install
assert 'ZagEmbeddedRuntimeAppGroupRequest.addingRequest(to: component.entitlements)' in native_install
assert 'maxRequests: 26 + 8 * components.count + groupCount' in native_install
provisioner = read("Feather/Utilities/FreeAccount/ZagFreeAccountProvisioner.swift")
assert 'The integrated runtime requires Apple-authorized App Groups' in provisioner
signing_adapter = read("Feather/Utilities/FreeAccount/ZagFreeAccountSigningAdapter.swift")
assert 'the selected Apple team did not authorize the fixed runtime App Group' in signing_adapter
assert signing_adapter.index('the selected Apple team did not authorize the fixed runtime App Group') < signing_adapter.index('beforeSigning()')
integrated_view = (runtime / "LiveContainerSwiftUI/Zag/ZagIntegratedContainersView.swift").read_text()
assert "public struct ZagIntegratedContainersView: View" in integrated_view
assert "ZagIntegratedRuntimeBootstrap.loadInventory()" in integrated_view
assert "LCPath.bundlePath" in integrated_view and "LCPath.lcGroupBundlePath" not in integrated_view
library = read("Feather/Views/Library/LibraryView.swift")
assert 'accessibilityIdentifier("zag-containers-entry")' in library
assert "ZagIntegratedContainersView(pushed: true," in library and "ZagContainersPage()" in library
guest_probe = (root / "ZagContainers/TestGuest/ZagGuestProbe.swift").read_text()
assert "ZagSyntheticStoreKeychainGroup" in guest_probe
assert "errSecMissingEntitlement" in guest_probe
assert 'url(forResource: "ZagGuestResource", withExtension: "txt")' in guest_probe
assert "ZagGuestResource.txt" in (root / "ZagContainers/TestGuest/build.sh").read_text()
liveprocess = (runtime / "LiveProcess/LivePlugIn.m").read_text()
# Build 66: the old malformed-IPC fixture (guest-extension entry point, never
# run for apps; its result was a guest-readable flag) is replaced by B2 I1-I5.
assert "ZagLab." not in liveprocess and "LCScheduleMalformedIPCProbe" not in liveprocess

print("PASS: XPC schema/class bounds, credential gate, entitlement split, signed-package handoff, no validation bypass")

# RemotePairing host identity: the Rust core derives the host identifier as
# UUIDv3(DNS, hostName). Side-by-side installs must not share "Zag Store".
rp_core = read("Feather/RPPairing/ZagRPPairingCore.swift")
rp_file = read("IDeviceKitten/idevice/src/remote_pairing/rp_pairing_file.rs")
assert 'Uuid::new_v3(&uuid::Uuid::NAMESPACE_DNS, sending_host.as_bytes())' in rp_file
assert 'nativePairingHostName' not in rp_core
resolver = rp_core[rp_core.index('private static func resolvePairingHostName'):rp_core.index('private static let fallbackSessionHostName')]
# Saved name first, then legacy name for any pre-existing record, then a new
# random per-install name persisted without overwriting.
assert resolver.index('contentsOf: hostNameURL') < resolver.index('fileExists(atPath: pairingFileURL.path)') < resolver.index('SecRandomCopyBytes')
assert 'return legacyPairingHostName' in resolver and '.withoutOverwriting' in resolver
assert 'removeItem' not in resolver and 'bundleIdentifier' not in resolver
assert 'Self.resolvePairingHostName().withCString' in rp_core
print("PASS: per-install RemotePairing host identity")

# Guest probe: Keychain checks must bypass LiveContainer's SecItem rebinding
# (otherwise every query is confined to its shared group: a false pass), must
# not depend on the retired Build 47 runner-lab identifier, and an absent host
# IPC fixture must read "NOT TESTED", never pass or fail.
guest_probe = (root / "ZagContainers/TestGuest/ZagGuestProbe.swift").read_text()
assert 'app.zagstore.runnerlab.' not in guest_probe
assert 'dlsym(handle, "SecItemCopyMatching")' in guest_probe
assert 'case errSecItemNotFound: verdicts.append("ENTITLED (failure)")' in guest_probe
assert 'case errSecMissingEntitlement: verdicts.append("DENIED")' in guest_probe
assert 'kSecReturnData' not in guest_probe
assert '"/LiveProcess.appex/"' in guest_probe
assert 'NOT TESTED (host lab fixture not present in this build)' in guest_probe
assert 'NOT CONFIRMED' not in guest_probe
print("PASS: guest probe measures the real credential boundary")

# Route A laboratory import: compiled only by the Lab build script, inert
# outside the exact Lab identity, and only for packages sealed by this
# install's own signing certificate. Signature, integrity and team checks stay.
import subprocess
flag = "ZAG_RUNTIME_LAB_LEGACY_IMPORT"
tracked = [p for p in subprocess.run(["git", "-C", str(root), "grep", "-l", flag], capture_output=True, text=True).stdout.split()
           if not (p.startswith("docs/") and p.endswith(".md"))]   # documentation names the flag; it can't compile it in
untracked = [p for p in ("scripts/build-runtime-lab-candidate.sh",) if flag in read(p)]
allowed = {"scripts/build-runtime-lab-candidate.sh", "scripts/test_runtime_security.py", "Feather/FeatherApp.swift",
           "Feather/Utilities/ZagContainers/ZagContainerInstallAction.swift",
           # Build 66: laboratory presentation switch, and the gate that names the flag.
           "Feather/Utilities/ZagContainers/ZagRuntimeText.swift", "scripts/zag-check-production-exclusions.py",
           "ZagContainers/LiveContainer/LiveContainerSwiftUI/Zag/ZagContainerDiagnostics.swift",
           "ZagContainers/LiveContainer/LiveContainerSwiftUI/Zag/ZagHostLibrary.swift",
           "ZagContainers/LiveContainer/LiveContainerSwiftUI/Zag/ZagContainersView.swift",
           "ZagContainers/LiveContainer/LiveContainerSwiftUI/Zag/ZagIntegratedContainersView.swift"}
assert set(tracked) <= allowed, set(tracked) - allowed
for production in ("Feather.xcodeproj/project.pbxproj", "Makefile", "Feather.xcconfig", "scripts/zag-build-release-candidate.sh", "scripts/publish-zag-release.zsh"):
    assert flag not in read(production), production
installer = read("ZagContainers/LiveContainer/LiveContainerSwiftUI/Zag/ZagGuestInstaller.swift")
assert 'var legacyTarget: LegacyTarget? = nil' in installer
legacy_rule = installer[installer.index('let sealedForLegacyTarget'):installer.index('if manifest.teamIdentifier != teamIdentifier')]
assert 'manifest.hostIdentifier == $0.hostIdentifier &&' in legacy_rule and 'SecKeyVerifySignature($0.signerKey' in legacy_rule
assert 'guard manifest.hostIdentifier == hostIdentifier || sealedForLegacyTarget' in legacy_rule
# The profile-key seal check still precedes the legacy rule.
assert installer.index('trustedKeys.contains(where:') < installer.index('let sealedForLegacyTarget')
host_lib = read("ZagContainers/LiveContainer/LiveContainerSwiftUI/Zag/ZagHostLibrary.swift")
enable = host_lib[host_lib.index('public static func enable(hostSignerCertificate'):host_lib.index('public static var isEnabled')]
for needed in ('Bundle.main.bundleIdentifier == labHostIdentifier', 'ZagHostIdentity.teamIdentifier == labTeam',
               'ZagHostIdentity.developerCertificates.contains(der)'):
    assert needed in enable
assert 'labHostIdentifier = "com.cwd43.gu29.FTB8PRW638"' in host_lib and 'legacyHostIdentifier = "app.zagstore.containers.dev"' in host_lib
assert 'LABORATORY IMPORT' in read("ZagContainers/LiveContainer/LiveContainerSwiftUI/Zag/ZagContainersView.swift")
print("PASS: laboratory legacy import confined to the isolated Runtime Lab")

# Build 56 crash: the Runtime Lab (com.cwd43.gu29.FTB8PRW638) was not detected
# as the integrated Store, so runApp took LiveContainer's classic path, which
# relaunches the containing app to run the guest in-process, and passed a nil
# lcMainBundle identifier to LSApplicationWorkspace (NSParameterAssert).
lc = runtime
shared_utils = (lc / "LiveContainer/LCSharedUtils.m").read_text()
detector = shared_utils[shared_utils.index('+ (BOOL)isIntegratedZagStore {'):shared_utils.index('+ (BOOL)prepareIntegratedHostRuntime')]
assert 'if (self.isExtensionProcess || !zagOriginalInfo) return NO;' in detector
assert 'return ZagInfoDeclaresIntegratedStore(zagOriginalInfo);' in detector
declares = shared_utils[shared_utils.index('static BOOL ZagInfoDeclaresIntegratedStore('):shared_utils.index('+ (BOOL)isExtensionProcess {')]
assert 'info[@"ZagRuntimeAppGroup"] != nil' in declares
classic = shared_utils[shared_utils.index('+ (BOOL)launchToGuestAppWithClassicMode:'):shared_utils.index('+ (BOOL)launchToGuestAppWithURL:')]
assert classic.index('if (self.isIntegratedZagStore)') < classic.index('openApplicationWithBundleIdentifier')
assert 'if (!NSUserDefaults.lcMainBundle.bundleIdentifier) return NO;' in classic
bootstrap = (lc / "LiveContainer/LCBootstrap.m").read_text()
prep = bootstrap[bootstrap.index('BOOL LCPrepareIntegratedHostRuntime(void)'):bootstrap.index('int LiveContainerMain(')]
assert '[candidate hasPrefix:@"zagstore-"]' in prep and 'lcAppUrlScheme = scheme;' in prep and 'isLiveProcess = false;' in prep
assert 'appMain' not in prep and 'dlopen' not in prep and 'selected' not in prep   # never runs a guest
app_model = (lc / "LiveContainerSwiftUI/Models/LCAppModel.swift").read_text()
assert 'let integrated = LCSharedUtils.isIntegratedZagStore()' in app_model
gate = app_model[app_model.index('let integrated = LCSharedUtils.isIntegratedZagStore()'):app_model.index('if !integrated, MultitaskManager.isMultitasking() || multitask,')]
assert 'guard classicMode == 0, !(appInfo.isJITNeeded || appInfo.is32bit), forceJIT != true' in gate and 'multitask = true' in gate
assert 'LCSharedUtils.prepareIntegratedHostRuntime()' in gate
scene = (lc / "LiveContainerSwiftUI/MultitaskSupport/AppSceneViewController.m").read_text()
assert scene.index('if (!NSUserDefaults.lcAppUrlScheme || !bundleId || !dataUUID)') < scene.index('@"hostUrlScheme": NSUserDefaults.lcAppUrlScheme')
assert 'The guest app bundle could not be found.' in scene
decorated = (lc / "LiveContainerSwiftUI/MultitaskSupport/DecoratedAppSceneViewController.m").read_text()
assert 'handler(nil, error);' in decorated
# Store-prepared guests must not be re-patched (that would void their signature).
assert 'int currentPatchRev = 7;' in (lc / "LiveContainerSwiftUI/Models/LCAppInfo.m").read_text()
assert 'info["LCPatchRevision"] = 7' in read("ZagContainers/LiveContainer/LiveContainerSwiftUI/Zag/ZagGuestInstaller.swift")
print("PASS: integrated Store launches guests only through LiveProcess")

# Build 57 crash: LiveProcess spawned (the request completion carries its pid),
# then exited before the asynchronously scheduled presenter ran. The ignored-
# error RBS lookup returned nil and FrontBoard trapped on a nil identity.
scene = (lc / "LiveContainerSwiftUI/MultitaskSupport/AppSceneViewController.m").read_text()
presenter = scene[scene.index('- (void)setUpAppPresenter {'):]
assert presenter.index('if (!processHandle || !processHandle.identity)') < presenter.index('initWithProcessIdentity:processHandle.identity')
assert presenter.index('if (!processHandle || !processHandle.identity)') < presenter.index('registerProcessForAuditToken')
assert 'handleForPredicate:predicate error:nil' not in scene
decorated = (lc / "LiveContainerSwiftUI/MultitaskSupport/DecoratedAppSceneViewController.m").read_text()
assert decorated.count('self.pidAvailableHandler = nil;') == 2 and 'self.pidAvailableHandler(' not in decorated
print("PASS: scene hosting requires a live LiveProcess identity; launch completion is one-shot")

# Build 57 LiveProcess crash: rejections returned into libxpc's
# _xpc_objc_uimain ("not supposed to return"). Every early exit must go
# through the terminal failure path, with a specific reason.
import subprocess, tempfile, os as _os
lp_main = (lc / "LiveProcess/main.m").read_text()
lp_body = lp_main[lp_main.index('int LiveProcessMain('):lp_main.index('return LiveContainerMain(argc, argv);')]
assert 'return 1;' not in lp_body and 'cancelRequestWithError' not in lp_body
for code in ('failLaunchWithCode:3', 'failLaunchWithCode:4', 'failLaunchWithCode:5'):
    assert code in lp_body, code
assert 'LCRuntimeLaunchInfoRejection(appInfo)' in lp_body
fail = lp_main[lp_main.index('+ (void)failLaunchWithCode:(NSInteger)code reason:(NSString *)reason {'):]
fail = fail[:fail.index('\n}\n')]
assert fail.index('cancelRequestWithError') < fail.index('CFRunLoopRunInMode') < fail.index('exit(1);')
assert 'LiveProcessLaunchDiagnostic.plist' in fail and '__attribute__((noreturn))' in lp_main
boot = (lc / "LiveContainer/LCBootstrap.m").read_text()
assert 'LCFailLiveProcessLaunch(1, [@"Guest initialisation failed: "' in boot
lcui = boot[boot.index('NSLog(@"LiveProcess should not launch lcui!");'):]
assert lcui.index('LCFailLiveProcessLaunch(6,') < lcui.index('}')
validator_src = (lc / "LiveProcess/RuntimeLaunchValidator.m").read_text()
assert 'return LCRuntimeLaunchInfoRejection(value) == nil;' in validator_src
with tempfile.TemporaryDirectory() as tmp:
    exe = _os.path.join(tmp, "validator-test")
    subprocess.run(["clang", "-fobjc-arc", "-framework", "Foundation", "-I", str(lc / "LiveProcess"),
                    str(root / "scripts/runtime_launch_validator_test.m"), str(lc / "LiveProcess/RuntimeLaunchValidator.m"),
                    "-o", exe], check=True, capture_output=True)
    run = subprocess.run([exe], capture_output=True, text=True)
    assert run.returncode == 0 and "RESULT PASS" in run.stdout, run.stdout
# Host: one failure report per launch; diagnostics accepted only for the exact pid.
scene = (lc / "LiveContainerSwiftUI/MultitaskSupport/AppSceneViewController.m").read_text()
assert 'recordPid.intValue != pid' in scene and 'data.length > 16384' in scene
assert 'if (self.launchFailureReported) return;' in scene and '[weakSelf reportLaunchFailure:clean];' in scene
# Mapped App Group: the Store purges the entitled group LiveProcess uses.
boundary = read("Feather/Utilities/ZagContainers/ZagRuntimeCredentialBoundary.swift")
assert 'return ZagRuntimeSharedStorage.purgeSigningMaterial()' in boundary
hostlib = read("ZagContainers/LiveContainer/LiveContainerSwiftUI/Zag/ZagHostLibrary.swift")
assert 'containerURL(forSecurityApplicationGroupIdentifier: group) != nil' in hostlib and 'group != "Unknown"' in hostlib
print("PASS: LiveProcess failures terminate cleanly with specific, visible reasons")

# Build 59: every launch attempt records persistent checkpoints and a report.
shared_h = (lc / "LiveContainer/LCSharedUtils.h").read_text()
shared_m = (lc / "LiveContainer/LCSharedUtils.m").read_text()
assert 'void LCRuntimeCheckpointC(const char *stage, const char *detail);' in shared_h
writer = shared_m[shared_m.index('void LCRuntimeCheckpointC('):shared_m.index('void LCRuntimeCheckpoint(NSString')]
assert 'O_APPEND' in writer and 'NSString' not in writer and 'malloc' not in writer   # lock-free C writer
assert 'second < 120' in shared_m and 'samples < 4' in shared_m                       # bounded watchdog
lp = (lc / "LiveProcess/main.m").read_text()
for stage in ('extension-main', 'request-received', 'launch-validated', 'signing-gate-passed', 'bookmarks-opened', 'launch-failed'):
    assert f'LCRuntimeCheckpoint(@"{stage}"' in lp, stage
assert lp.index('LCRuntimeCheckpointStartWatchdog();') < lp.index('bootstrap_look_up(bootstrap_port, service.UTF8String')
boot = (lc / "LiveContainer/LCBootstrap.m").read_text()
for stage in ('runtime-selection', 'guest-preparing', 'dyld-hooks-installed', 'guest-executable-loading', 'guest-bundle-loaded', 'guest-main-called', 'uncaught-exception'):
    assert f'@"{stage}"' in boot, stage
for note in ('UIApplicationDidFinishLaunchingNotification', 'UISceneWillConnectNotification', 'UISceneDidActivateNotification', 'UIWindowDidBecomeVisibleNotification'):
    assert note in boot
assert boot.index('LCObserveGuestLifecycle();') < boot.index('LCStage(@"guest-main-called"') < boot.index('ret = appMain(argc, argv, environ);')
# Still no sandbox mmap workaround for credential-free LiveProcess (needs explicit approval).
assert 'BOOL hookDlopen = !isSideStore && !isSharedBundle && LCSharedUtils.certificatePassword && isLiveProcess;' in boot
assert "if (self.isExtensionProcess || self.isIntegratedZagStore) return nil;" in shared_m
utils = (lc / "LiveContainerSwiftUI/Utilities/LCUtils.m").read_text()
diag = utils[utils.index('@implementation LCLaunchDiagnostics'):]
assert 'const off_t budget = 65536;' in diag
assert 'pread(' in diag
assert 'O_NOFOLLOW' in diag
assert 'S_ISREG' in diag
assert '[fields[1] isEqualToString:pidText]' in diag
assert 'lines.count < 400' in diag
assert 'dataWithContentsOfURL' not in diag
assert 'ZagRuntimeDiagnostics' in diag and 'latest.txt' in diag
scene = (lc / "LiveContainerSwiftUI/MultitaskSupport/AppSceneViewController.m").read_text()
monitor = scene[scene.index('- (void)checkLaunchProgress {'):scene.index('// One report per launch')]
assert 'guestLaunchCompleted' in monitor and 'elapsed >= 15' in monitor and 'elapsed >= 20' in monitor and '"ended"' in monitor
assert '[self startLaunchMonitor];' in scene and 'Copy Launch Report' in scene
model = (lc / "LiveContainerSwiftUI/Models/LCAppModel.swift").read_text()
assert 'LCLaunchDiagnostics.beginAttempt(forBundle:' in model and 'LCLaunchDiagnostics.record("launch-dispatched"' in model
print("PASS: every launch attempt is checkpointed and reported")

# Build 59 device result: code 3, unexpected key NSExtensionItemAttachmentsKey.
# The extension transport adds NSExtensionItem's (empty) attachments envelope
# field; only that, and only empty, is accepted. Payload rules are unchanged.
validator_src = (lc / "LiveProcess/RuntimeLaunchValidator.m").read_text()
envelope = validator_src[validator_src.index('if ([key isEqualToString:NSExtensionItemAttachmentsKey]) {'):]
envelope = envelope[:envelope.index('continue;')]
assert 'isKindOfClass:NSArray.class' in envelope and '[attachments count] != 0' in envelope
assert validator_src.count('continue;') == 1          # no other key bypasses the allow-list
harness = read("scripts/runtime_launch_validator_test.m")
assert 'received six-key request (empty attachments envelope)' in harness and 'd.count != 6' in harness
print("PASS: NSExtensionItem attachments envelope accepted only when empty")

# Build 60 device crash: litehook restored rebound symbol-pointer slots with
# R|X; data segments' max protection is rw-, so vm_protect failed and the
# fail-closed branch aborted. Restore the original protection instead.
lh = (lc / "litehook/src/litehook.c").read_text()
rebind = lh[lh.index('void _litehook_rebind_symbol_in_section('):lh.index('uint32_t gRebindCount = 0;')]
assert 'litehook_protect(' not in rebind and 'VM_PROT_EXECUTE' not in rebind
assert '_litehook_query_protection((vm_address_t)&symbolPointers[i], &originalProtection)' in rebind
assert 'originalProtection & (VM_PROT_READ | VM_PROT_WRITE)' in rebind
assert rebind.index('originalProtection & (VM_PROT_READ | VM_PROT_WRITE)') < rebind.index('abort();')   # still fail closed
assert rebind.count('_litehook_record_denied_update(') == 2 and 'tpro' not in rebind.lower().replace('tpro-protected', '')
assert 'os_thread_self_restrict_tpro_to_rw' not in lh                      # TPRO is never bypassed
boot = (lc / "LiveContainer/LCBootstrap.m").read_text()
assert boot.index('LCRequiredHookFailure(@"while preparing the runtime")') < boot.index('LCStage(@"guest-executable-loading", nil);')
assert boot.index('LCRequiredHookFailure(@"in the guest\'s images")') < boot.index('LCStage(@"guest-main-called", nil);')
assert 'litehook_set_denied_update_handler(LCRequiredHookDeniedAfterLaunch)' in boot
after = boot[boot.index('static void LCRequiredHookDeniedAfterLaunch('):boot.index('static NSString* invokeAppMain(')]
assert after.index('LCRuntimeCheckpointC("required-hook-denied"') < after.index('abort();')
with tempfile.TemporaryDirectory() as tmp:
    exe = _os.path.join(tmp, "protection-test")
    subprocess.run(["clang", str(root / "scripts/litehook_protection_test.c"), "-o", exe], check=True, capture_output=True)
    run = subprocess.run([exe], capture_output=True, text=True)
    assert run.returncode == 0 and ("RESULT PASS" in run.stdout or "SKIP" in run.stdout), run.stdout
print("PASS: rebound symbol pointers keep their original data protection; denied hooks stop the launch")

# Build 62: sealed guest bundles in the runtime App Group; data stays private.
boot = (lc / "LiveContainer/LCBootstrap.m").read_text()
inv = boot[boot.index('static NSString* invokeAppMain('):]
assert 'BOOL zagSealedBundle = isLiveProcess && !isSideStore && LCSharedUtils.isServingIntegratedZagStore;' in inv
sealed = inv[inv.index('    if (zagSealedBundle) {'):inv.index('} else if(!isSideStore) {')]
assert 'LCSharedUtils.zagRuntimeGuestBundleRoot' in sealed and 'docPath' not in sealed          # App Group copy only
assert sealed.index('ZagGuestBundleInventory(bundlePath') < sealed.index('dictionaryWithContentsOfFile')  # verify before reading
assert "isEqualToString:lcExpectedGuestBundleDigest" in sealed and 'if (!lcExpectedGuestBundleDigest) return' in sealed
assert 'if(!guestAppInfo && !zagSealedBundle) {' in inv                                          # no fallback lookup
assert inv.index('if (zagSealedBundle && [guestAppInfo[@"doUseLCBundleId"] boolValue])') < inv.index('writeBinToFile')
assert 'if (zagSealedBundle && bookmarkData) {' in inv                                          # no external data redirection
assert 'if (zagSealedBundle && (![dataUUID isKindOfClass:NSString.class] || ![[NSUUID alloc] initWithUUIDString:dataUUID]))' in inv
home = inv[inv.index('} else if (zagSealedBundle) {'):inv.index('} else if (bookmarkURL) {')]
assert 'docPath, dataUUID' in home and 'appGroupFolder' not in home                             # data stays private
assert inv.index('} else if (zagSealedBundle) {') < inv.index('} else if (bookmarkURL) {')
assert 'BOOL hookDlopen = !isSideStore && !isSharedBundle && LCSharedUtils.certificatePassword && isLiveProcess;' in boot  # mmap workaround stays off
main_src = (lc / "LiveProcess/main.m").read_text()
gate = main_src[main_src.index('if (LCSharedUtils.isServingIntegratedZagStore) {'):]
assert gate.index('failLaunchWithCode:3') < gate.index('LCSetExpectedGuestBundleDigest(appInfo[@"bundleDigest"])')
utils = (lc / "LiveContainer/LCSharedUtils.m").read_text()
root_fn = utils[utils.index('+ (NSURL *)zagRuntimeGuestBundleRoot {'):utils.index('+ (NSDictionary *)zagGuestBundleInventoryAtPath')]
assert '[group isEqual:@"Unknown"]' in root_fn and 'SideStore' not in root_fn and 'NSDocumentDirectory' not in root_fn
reg = utils[utils.index('+ (NSDictionary<NSString *, NSString *> *)zagRunningGuests {'):utils.index('+ (BOOL)prepareIntegratedHostRuntime {')]
assert 'NSUserDefaults.standardUserDefaults' in reg and 'lcSharedDefaults' not in reg and 'errno != ESRCH' in reg
serving = utils[utils.index('+ (BOOL)isServingIntegratedZagStore {'):utils.index('+ (NSURL *)zagRuntimeGuestBundleRoot {')]
assert 'if (!self.isExtensionProcess || !zagContainingAppInfo) return NO;' in serving and 'NSBundle.mainBundle' not in serving

scene = (lc / "LiveContainerSwiftUI/MultitaskSupport/AppSceneViewController.m").read_text()
branch = scene[scene.index('if (LCSharedUtils.isIntegratedZagStore) {'):scene.index('} else if ([NSUserDefaults.standardUserDefaults boolForKey:@"LCSharePrivateDataWithLiveProcess"]) {')]
assert 'removeObjectForKey:@"LCSharePrivateDataWithLiveProcess"' in branch                     # refused permanently
assert '[docURL bookmarkDataWithOptions' not in branch and 'bundle.bundleURL' not in branch      # never the whole Documents or the private bundle
assert branch.count('[bookmarks addObject:') == 1 and 'Data/Application/%@' in branch
assert branch.index('zagTakePreparedGuestDigestForBundle') < branch.index('userInfo[@"bundleDigest"] = digest')
assert 'code:12' in branch
assert scene.index('if (LCSharedUtils.isIntegratedZagStore) {') < scene.index('boolForKey:@"LCSharePrivateDataWithLiveProcess"')
assert '[LCSharedUtils zagRegisterRunningGuestPID:self.pid bundle:self.bundleId]' in scene

model = (lc / "LiveContainerSwiftUI/Models/LCAppModel.swift").read_text()
assert model.index('ZagGuestLaunchCopy.prepareForLaunch(bundleName:') < model.index('try await LCUtils.launchMultitaskGuestApp(appInfo.displayName())')
host = (lc / "LiveContainerSwiftUI/Zag/ZagHostLibrary.swift").read_text()
removal = host[host.index('static func remove(_ model: LCAppModel, keepData: Bool) throws {'):host.index('// MARK: Backup')]
assert removal.index('zagRunningGuests') < removal.index('removeLaunchCopy(relative)') < removal.index('FileManager.default.removeItem(at: bundle)')
launch = host[host.index('@MainActor static func prepareForLaunch'):]
assert launch.count('try ZagGuestSwitch.requireAdmission(bundle: bundleName)') == 2                                         # before and after preparing
installer_src = (lc / "LiveContainerSwiftUI/Zag/ZagGuestInstaller.swift").read_text()
assert 'info[ZagGuestLaunchCopy.recordMarker] = true' in installer_src
assert installer_src.index('renamex_np(bundle.path, destination.path') < installer_src.index('rename(pendingRecord.path, record.path)')
assert 'backup' in host and 'LCPath.dataPath.appendingPathComponent(container.folderName)' in host   # backups stay data-only, private

with tempfile.TemporaryDirectory() as tmp:
    seal_dir = lc / "LiveContainer/Tweaks"
    exe = _os.path.join(tmp, "seal-test")
    build = subprocess.run(["clang", "-fobjc-arc", "-framework", "Foundation", "-I", str(seal_dir),
                            str(root / "scripts/guest_bundle_seal_test.m"), str(seal_dir / "ZagGuestBundleSeal.m"), "-o", exe],
                           capture_output=True, text=True)
    assert build.returncode == 0, build.stderr
    run = subprocess.run([exe], capture_output=True, text=True)
    assert run.returncode == 0 and "RESULT PASS" in run.stdout, run.stdout

    # Real ZagGuestLaunchCopy + real path rule + shims, compiled together.
    copy_src = host[host.index('public enum ZagRuntimeTextBridge {'):host.index('private enum ZagRuntimeInstalledEntitlements {')] \
        + host[host.index('enum ZagGuestLaunchCopy {'):]
    m = re.search(r'\tstatic func isSafeRelativePath\(_ path: String\) -> Bool \{.*?\n\t\}\n', installer_src, re.S)
    assert m
    combined = _os.path.join(tmp, "main.swift")
    with open(combined, "w") as f:
        f.write((root / "scripts/guest_launch_copy_shims.swift").read_text())
        f.write("\nenum ZagGuestInstaller {\n" + m.group(0) + "}\n\n")
        f.write(copy_src + "\n")
        f.write((root / "scripts/guest_launch_copy_test.swift").read_text().replace("import Foundation\n", "", 1))
    obj = _os.path.join(tmp, "seal.o")
    subprocess.run(["clang", "-fobjc-arc", "-c", str(seal_dir / "ZagGuestBundleSeal.m"), "-o", obj], check=True, capture_output=True)
    swift_exe = _os.path.join(tmp, "launch-copy-test")
    build = subprocess.run(["xcrun", "swiftc", "-import-objc-header", str(seal_dir / "ZagGuestBundleSeal.h"), combined, obj, "-o", swift_exe],
                           capture_output=True, text=True)
    assert build.returncode == 0, build.stderr[-3000:]
    run = subprocess.run([swift_exe], capture_output=True, text=True)
    assert run.returncode == 0 and "RESULT PASS" in run.stdout, run.stdout + run.stderr
print("PASS: sealed App Group launch copies, private data, default exclusive execution, opt-in admission and reversible migration")

# Build 63: the presigned check reads only the verified launch copy; guest App
# Group data is redirected into the guest's private data folder by default.
boot = (lc / "LiveContainer/LCBootstrap.m").read_text()
inv = boot[boot.index('static NSString* invokeAppMain('):boot.index('int LiveContainerMain(')]
gate = 'if (!zagSealedBundle && !LCSharedUtils.certificatePassword && !isSideStore && !ZagIsPresignedGuest(selectedApp)) {'
assert gate in inv and inv.count('ZagIsPresignedGuest(') == 1          # private-path check never runs for sealed guests
assert inv.index('BOOL zagSealedBundle =') < inv.index(gate)
sealed = inv[inv.index('    if (zagSealedBundle) {'):inv.index('} else if(!isSideStore) {')]
order = ['if (!lcExpectedGuestBundleDigest) return', 'ZagGuestBundleInventory(bundlePath',
         "isEqualToString:lcExpectedGuestBundleDigest", 'LCStage(@"guest-bundle-verified"',
         'guestAppInfo = [NSDictionary dictionaryWithContentsOfFile:[bundlePath stringByAppendingPathComponent:ZagGuestSettingsFile]]',
         '![guestAppInfo[@"ZagPresigned"] boolValue] || ![guestAppInfo[@"dontSign"] boolValue]']
positions = [sealed.index(a) for a in order]
assert positions == sorted(positions)                                     # seal first, flags second
assert 'This app needs a signed update' in sealed
assert 'Documents/Applications' not in sealed and 'LC_HOME_PATH' not in sealed
# Whole sealed launch, in order, through the guest's main().
path = ['BOOL zagSealedBundle =', 'if (zagSealedBundle) {', '![guestAppInfo[@"ZagPresigned"] boolValue]',
        'if (zagSealedBundle && [guestAppInfo[@"doUseLCBundleId"] boolValue])', 'if (zagSealedBundle && (![dataUUID isKindOfClass',
        '} else if (zagSealedBundle) {', 'setContainerUsingByLC:lcAppUrlScheme', 'overwriteMainNSBundle(appBundle)',
        'NSFMGuestHooksInit();', 'LCStage(@"guest-app-group-data"', 'DyldHooksInit(', 'LCRequiredHookFailure(@"while preparing the runtime")',
        'LCStage(@"guest-executable-loading"', 'dlopenBlock();', 'LCRequiredHookFailure(@"in the guest\'s images")',
        'LCStage(@"guest-main-called"']
idx = [inv.index(a) for a in path]
assert idx == sorted(idx), [a for a, i in zip(path, idx)]
assert 'BOOL hookDlopen = !isSideStore && !isSharedBundle && LCSharedUtils.certificatePassword && isLiveProcess;' in inv
fmh = (lc / "LiveContainer/Tweaks/NSFileManager+GuestHooks.m").read_text()
sep = fmh[fmh.index("// Where a guest's own App Group requests"):fmh.index('void NSFMGuestExtensionHooksInit(')]
assert 'NSUserDefaults.isLiveProcess && LCSharedUtils.isServingIntegratedZagStore' in sep
assert 'return ![containerInfo[@"ZagSharedAppGroupData"] boolValue];' in sep   # separated unless explicitly shared
assert 'not OS-enforced isolation' in sep
assert fmh.count('isolateAppGroup = LCGuestAppGroupDataSeparated(') == 2
assert '[infoDict[@"isolateAppGroup"] boolValue]' not in fmh
hook = fmh[fmh.index('hook_containerURLForSecurityApplicationGroupIdentifier:(NSString *)groupIdentifier {'):]
iso = hook[hook.index('if(isolateAppGroup) {'):hook.index('} else if (NSUserDefaults.lcAppGroupPath){')]
assert 'extensionParentContainerPath ?: @(getenv("HOME"))' in iso and '/LCAppGroup/' in iso   # inside the guest's data folder
print("PASS: presigned check reads only the verified launch copy; guest App Group data separated by default")

# Build 64: process identity is captured at load and survives the guest bundle
# swap; guest windows are hosted in the active key window; three-stage outcome.
utils = (lc / "LiveContainer/LCSharedUtils.m").read_text()
identity = utils[utils.index("// The process's own identity"):utils.index("// Pure signed-entitlement policy")]
assert '__attribute__((constructor)) static void ZagCaptureOriginalProcessIdentity' in identity
after_capture = identity[identity.index('static BOOL ZagInfoDeclaresIntegratedStore('):]
assert 'NSBundle.mainBundle' not in after_capture          # no decision reads the live (swappable) main bundle
with tempfile.TemporaryDirectory() as tmp:
    src = _os.path.join(tmp, "identity.m")
    with open(src, "w") as f:
        f.write('#import <Foundation/Foundation.h>\n@interface LCSharedUtils : NSObject\n+ (BOOL)isExtensionProcess;\n+ (BOOL)isIntegratedZagStore;\n@end\n@implementation LCSharedUtils\n')
        f.write(identity)
        f.write('@end\n')
    exe = _os.path.join(tmp, "identity-test")
    build = subprocess.run(["clang", "-fobjc-arc", "-framework", "Foundation", src, str(root / "scripts/process_identity_test.m"), "-o", exe],
                           capture_output=True, text=True)
    assert build.returncode == 0, build.stderr[-3000:]
    guest = _os.path.join(tmp, "Guest/app.zagstore.ios.guest.app")
    _os.makedirs(guest)
    with open(_os.path.join(guest, "Info.plist"), "wb") as f:   # a guest claiming to be the Store
        plistlib.dump({"CFBundleIdentifier": "app.zagstore.ios.guest", "ZagRuntimeAppGroup": "group.app.zagstore.runtime"}, f)
    def layout(name, host_info, appex):
        host = _os.path.join(tmp, name, "Host.app")
        target = _os.path.join(host, "PlugIns/LiveProcess.appex") if appex else host
        _os.makedirs(target)
        with open(_os.path.join(host, "Info.plist"), "wb") as f: plistlib.dump(host_info, f)
        if appex:
            with open(_os.path.join(target, "Info.plist"), "wb") as f:
                plistlib.dump({"CFBundleIdentifier": "com.cwd43.gu29.LiveProcess", "CFBundleExecutable": "LiveProcess"}, f)
        binary = _os.path.join(target, "LiveProcess" if appex else "Host")
        import shutil; shutil.copy(exe, binary)
        return binary
    integrated = {"CFBundleIdentifier": "com.cwd43.gu29", "CFBundleExecutable": "Host", "ZagRuntimeAppGroup": "group.app.zagstore.runtime"}
    runs = [(layout("lp", integrated, True), "liveprocess"), (layout("store", integrated, False), "store"),
            (layout("plain", {"CFBundleIdentifier": "com.example.livecontainer", "CFBundleExecutable": "Host"}, False), "standalone")]
    runs.append((layout("provider-store", {"CFBundleIdentifier": "com.vendor.store", "CFBundleExecutable": "Host", "ZagRuntimeAppGroup": "group.provider.runtime"}, False), "store"))
    runs.append((layout("provider-runtime", {"CFBundleIdentifier": "com.vendor.store", "CFBundleExecutable": "Host", "ZagRuntimeAppGroup": "group.provider.runtime"}, True), "liveprocess"))
    for binary, role in runs:
        run = subprocess.run([binary, role, guest, "-LCCertificatePassword", "standalone-secret"], capture_output=True, text=True)
        assert run.returncode == 0 and "RESULT PASS" in run.stdout, run.stdout + run.stderr
fmh = (lc / "LiveContainer/Tweaks/NSFileManager+GuestHooks.m").read_text()
assert 'NSUserDefaults.isLiveProcess && LCSharedUtils.isServingIntegratedZagStore' in fmh   # now swap-independent (tested above)

dock = (lc / "LiveContainerSwiftUI/MultitaskSupport/MultitaskDockView.swift").read_text()
attach = dock[dock.index('@objc public func attachWindowHost() {'):dock.index('override init() {')]
assert 'guard isIntegratedHost, let window = keyWindow else { return }' in attach
assert 'window.addSubview(windowHostingView)' in attach and 'windowHostingView.frame = window.bounds' in attach
assert '[.flexibleWidth, .flexibleHeight]' in attach                                     # follows resizing
assert attach.index('window.bringSubviewToFront(windowHostingView)') < attach.index('window.bringSubviewToFront(dock)')  # dock stays on top
assert 'subviews.first' not in attach and 'rootViewController' not in attach             # no SwiftUI internals
active = dock[dock.index('@objc public static func activeKeyWindow()'):dock.index('@objc public func attachWindowHost()')]
assert '.foregroundActive' in active and 'isKeyWindow' in active
init = dock[dock.index('override init() {'):dock.index('setupDockView()', dock.index('override init() {'))]
assert 'if isIntegratedHost {\n            attachWindowHost()\n        } else {\n            keyWindow!.rootViewController!.view.subviews.first!.addSubview(self.windowHostingView)' in init  # upstream kept
key = dock[dock.index('public var keyWindow: UIWindow? {'):dock.index('var isIntegratedHost: Bool')]
assert 'if isIntegratedHost { return Self.activeKeyWindow() }' in key
assert 'return (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.windows.first' in key
front = dock[dock.index('func bringMultitaskViewToFront('):dock.index('private func passURLSchemeToView(')]
assert front.index('attachWindowHost()') < front.index('animateViewAppearance(targetView')
decorated = (lc / "LiveContainerSwiftUI/MultitaskSupport/DecoratedAppSceneViewController.m").read_text()
assert decorated.index('[MultitaskDockManager.shared.windowHostingView addSubview:self.view];') < decorated.index('[MultitaskDockManager.shared attachWindowHost];')
host_view = (lc / "LiveContainerSwiftUI/MultitaskSupport/VirtualWindowsHostView.m").read_text()
assert 'if(hitView == self) {' in host_view and 'return nil;' in host_view                # empty host never takes touches

scene = (lc / "LiveContainerSwiftUI/MultitaskSupport/AppSceneViewController.m").read_text()
assert 'guest-window-shown' not in scene and 'succeeded:' not in scene                   # no success from callbacks
monitor = scene[scene.index('- (void)checkLaunchProgress {'):scene.index('// Host-side presentation check')]
assert monitor.index('zagRecord:@"guest-initialized"') < monitor.index('hostPresentationProblem:&geometry') < monitor.index('zagFinish:@"presented:')
assert monitor.index('[self.launchStatusView removeFromSuperview]') < monitor.index('hostPresentationProblem:&geometry')
check_fn = scene[scene.index('static BOOL LCViewDrawsAt('):scene.index('- (void)presentHostAlert:')]
for rule in ['if (!window) return', 'v.hidden', 'v.alpha < 0.01', 'v.clipsToBounds', 'visible.size.width < 44',
             'LCViewCovering(content, window, centre)', 'isDescendantOfView:self.launchStatusView']:
    assert rule in check_fn, rule
# Build 65: the Store-side hit test is information only (hosted scenes get touches from the system).
assert 'isDescendantOfView:content' not in check_fn and 'if (!hit)' not in check_fn
diag = (lc / "LiveContainerSwiftUI/Utilities/LCUtils.m").read_text()
assert diag.count('confirmed: guest visible and responding') == 1
visual = diag[diag.index('+ (void)recordVisualConfirmation:'):diag.index('+ (NSString *)latestStoreDetailForStage:')]
assert 'if (visibleAndResponding && presented)' in visual
assert '1. Guest initialised (LiveProcess lifecycle)' in diag and '2. Presented by Zag Store' in diag and '3. Visually confirmed interactive' in diag
assert 'Guest window shown' not in diag
reports_ui = (lc / "LiveContainerSwiftUI/Zag/ZagIntegratedContainersView.swift").read_text()
assert 'LCLaunchDiagnostics.recordVisualConfirmation(true)' in reports_ui and 'LCLaunchDiagnostics.recordVisualConfirmation(false)' in reports_ui
print("PASS: identity survives the guest bundle swap; guest windows hosted in the active key window; three-stage launch outcome")

# Build 65: generated icon caches outside the protected bundles; stale caches
# from earlier builds removed narrowly; presentation check without the
# meaningless Store-side hit test. UIKit-level tests run on the booted simulator.
appinfo = (lc / "LiveContainerSwiftUI/Models/LCAppInfo.m").read_text()
icon = appinfo[appinfo.index('- (UIImage*)iconIsDarkIcon:(BOOL)isDarkIcon {'):appinfo.index('- (UIImage *)generateLiveContainerWrappedIconWithStyle:')]
assert 'NSString* cachedIconPath = [self cachedIconPathDark:isDarkIcon];' in icon
path_fn = icon[icon.index('- (NSString *)cachedIconPathDark:'):icon.index('- (void)clearIconCache {')]
assert path_fn.index('if (LCSharedUtils.isIntegratedZagStore) {') < path_fn.index('[ZagGuestIconCache pathForBundlePath:_bundlePath dark:isDarkIcon]') < path_fn.index('_bundlePath stringByAppendingPathComponent')
clear = icon[icon.index('- (void)clearIconCache {'):]
assert clear.index('[ZagGuestIconCache removeCacheForBundleName:') < clear.index('return;') < clear.index('removeItemAtPath:lightModeIconPath')
host65 = (lc / "LiveContainerSwiftUI/Zag/ZagHostLibrary.swift").read_text()
assert 'static let iconCacheNames = ["LCAppIconLight.png", "LCAppIconDark.png"]' in host65
stale = host65[host65.index('static func removeUnrecordedIconCaches('):host65.index('private static func prepareVerified(')]
for rule in ['where recorded[name] == nil', '(info.st_mode & S_IFMT) == S_IFREG', 'info.st_nlink == 1', 'O_RDONLY | O_NOFOLLOW', '0x89, 0x50, 0x4E, 0x47']:
    assert rule in stale, rule
prep65 = host65[host65.index('static func prepare(bundleName: String'):host65.index('static let iconCacheNames')]
assert prep65.index('removeUnrecordedIconCaches(in: source, recorded: record.files)') < prep65.index('prepareVerified(')
verified = host65[host65.index('private static func prepareVerified('):host65.index('private static func publish(')]
assert verified.index('zagGuestBundleRecordMismatch(forFiles: files, recorded: record)') < verified.index('return try publish(')
assert 'ZagGuestIconCache.removeCache(bundleName: relative)' in host65
assert 'ZagGuestIconCache.removeCache(bundleName: manifest.bundleName)' in (lc / "LiveContainerSwiftUI/Zag/ZagGuestInstaller.swift").read_text()
import sys; sys.dont_write_bytecode = True; sys.path.insert(0, str(root / "scripts"))
import sim_ui_tests
if sim_ui_tests.booted():
    with tempfile.TemporaryDirectory() as tmp:
        for name, (ok, out) in sim_ui_tests.run(tmp).items():
            assert ok, name + "\n" + out
    print("PASS: icon caches outside protected bundles (light and dark, simulator); presentation check verified on the decorated layout; Store and runtime icon hooks compose in both orders")
else:
    print("SKIPPED: UIKit simulator tests (no booted iOS simulator); static Build 65 checks passed")

# Build 66: every guest-controlled shared-storage value is untrusted. The
# integrated Store reads its own LiveContainer preferences from a private suite,
# never mutates or adopts runtime-group values, and clamps geometry inputs.
boot66 = (lc / "LiveContainer/LCBootstrap.m").read_text()
make = boot66[boot66.index('static NSUserDefaults *LCMakeSharedDefaults(void) {'):boot66.index('+ (instancetype)lcSharedDefaults {')]
assert 'if (LCSharedUtils.isIntegratedZagStore) return [[NSUserDefaults alloc] initWithSuiteName:LCZagStorePreferencesSuite];' in make
assert '@"app.zagstore.runtime.store-preferences"' in boot66
getter = boot66[boot66.index('+ (instancetype)lcSharedDefaults {'):boot66.index('+ (NSString *)lcAppGroupPath {')]
assert 'lcSharedDefaults = LCMakeSharedDefaults();' in getter and 'initWithSuiteName' not in getter
prep66 = boot66[boot66.index('BOOL LCPrepareIntegratedHostRuntime(void)'):boot66.index('int LiveContainerMain(')]
assert 'lcSharedDefaults = LCMakeSharedDefaults();' in prep66 and 'lcSharedDefaults = [[NSUserDefaults alloc]' not in prep66
ext66 = (lc / "LiveContainerSwiftUI/Utilities/LCUtilsExtensions.swift").read_text()
assert 'public static let appGroupUserDefault = LCSharedUtils.isIntegratedZagStore()\n        ? (UserDefaults.lcShared() ?? UserDefaults.standard)' in ext66
# LiveProcess's code-5 gate still reads the real runtime group.
assert 'initWithSuiteName:LCSharedUtils.appGroupID' in (lc / "LiveProcess/main.m").read_text()
zag66 = "".join(f.read_text() for f in (lc / "LiveContainerSwiftUI/Zag").glob("*.swift"))
assert 'mutableArrayValue(forKey: "LCGuestURLSchemes")' not in zag66
host66 = (lc / "LiveContainerSwiftUI/Zag/ZagHostLibrary.swift").read_text()
purge66 = host66[host66.index('static func purgeSigningMaterial() -> Bool {'):host66.index('/// Data folders that no installed guest uses')]
assert 'return ZagSharedStorageGuard.discardSigningMaterial(in: shared)' in purge66 and '.set(' not in purge66
discard = host66[host66.index('static func discardSigningMaterial('):host66.index('static func guestURLSchemes(')]
assert '.set(' not in discard and 'UserDefaults.standard' not in discard
boundary66 = (root / "Feather/Utilities/ZagContainers/ZagRuntimeCredentialBoundary.swift").read_text()
fallback = boundary66[boundary66.index('#else', boundary66.index('static func purgeLegacySharedSigningMaterial')):]
assert 'local.set' not in fallback and 'UserDefaults.standard' not in fallback
dock66 = (lc / "LiveContainerSwiftUI/MultitaskSupport/MultitaskDockView.swift").read_text()
assert dock66.count('ZagSharedStorageGuard.dockWidth(LCUtils.appGroupUserDefault.double(forKey: "LCDockWidth")') == 3
assert 'appGroupUserDefault.double(forKey: "LCDockWidth")\n' not in dock66
print("PASS: guest-controlled shared storage untrusted: private Store preferences, no adoption, no in-place mutation, clamped geometry")

import json, shutil
# Build 66: clean Release packages. No Xcode debug or Previews leftovers, no
# unloaded binaries, local symbols stripped only where a matching dSYM is kept.
lab_build = read("scripts/build-runtime-lab-candidate.sh")
assert '[[ ! -e "$3" ]]' in lab_build and 'DSTROOT="$3/dstroot"' in lab_build
assert 'ENABLE_DEBUG_DYLIB=NO' in lab_build and 'DEBUG_INFORMATION_FORMAT=dwarf-with-dsym' in lab_build
assert '"$3/dstroot/Applications/Feather.app"' in lab_build
lab_pkg = read("scripts/package-runtime-lab-candidate.sh")
assert lab_pkg.index('zag-strip-embedded-binaries.py') < lab_pkg.index('zag-check-bundle-contents.sh') < lab_pkg.index('ditto -c -k')
check_sh = read("scripts/zag-check-bundle-contents.sh")
assert "'*.debug.dylib' '__preview.dylib'" in check_sh and 'zag-check-bundle-machos.py' in check_sh
for production in ("Makefile", "scripts/zag-build-release-candidate.sh"):
    assert 'zag-check-bundle-contents.sh' in read(production), production
pbx = read("Feather.xcodeproj/project.pbxproj")
release = pbx[pbx.index('DEPLOYMENT_POSTPROCESSING = YES;') - 2000:pbx.index('name = Release;', pbx.index('DEPLOYMENT_POSTPROCESSING = YES;'))]
assert 'ENABLE_DEBUG_DYLIB = NO;' in release
with tempfile.TemporaryDirectory() as tmp:
    t = Path(tmp)
    (t / "lib.c").write_text("int zag_exported(void) { return 1; }\nstatic int zag_local(void) { return 2; }\nint (*keep)(void) = zag_local;\n")
    (t / "main.c").write_text("int zag_exported(void);\nint main(void) { return zag_exported() - 1; }\n")
    app = t / "Probe.app"; (app / "Frameworks").mkdir(parents=True)
    cc = ["xcrun", "clang", "-g"]
    subprocess.run(cc + ["-dynamiclib", str(t / "lib.c"), "-install_name", "@rpath/libZag.dylib", "-o", str(t / "libZag.dylib")], check=True)
    # Link outside the bundle: clang -g writes a .dSYM next to its output.
    subprocess.run(cc + [str(t / "main.c"), str(t / "libZag.dylib"), "-Wl,-rpath,@executable_path/Frameworks", "-o", str(t / "Probe")], check=True)
    subprocess.run(["cp", str(t / "Probe"), str(app / "Probe")], check=True)
    subprocess.run(["cp", str(t / "libZag.dylib"), str(app / "Frameworks/libZag.dylib")], check=True)
    (t / "dsyms").mkdir()
    # clang -g compiles and links in one step and writes the dSYMs (with DWARF) itself.
    shutil.copytree(t / "libZag.dylib.dSYM", t / "dsyms/libZag.dylib.dSYM")
    shutil.copytree(t / "Probe.dSYM", t / "dsyms/Probe.dSYM")
    (app / "Info.plist").write_bytes(plistlib.dumps({"CFBundleExecutable": "Probe", "CFBundleIdentifier": "app.zagstore.test.probe"}))
    machos = [sys.executable, "-I", str(root / "scripts/zag-check-bundle-machos.py"), str(app)]
    assert subprocess.run(machos, capture_output=True).returncode == 0, "clean bundle refused"
    for name in ("Feather.debug.dylib", "__preview.dylib", "stray.dylib"):
        subprocess.run(["cp", str(t / "libZag.dylib"), str(app / name)], check=True)
        r = subprocess.run(machos, capture_output=True, text=True)
        assert r.returncode == 1 and name in r.stderr, name
        (app / name).unlink()
    (app / "Frameworks/libZag.dylib.dSYM").mkdir()
    assert subprocess.run(machos, capture_output=True).returncode == 1, "embedded dSYM accepted"
    (app / "Frameworks/libZag.dylib.dSYM").rmdir()
    # A separate binary (its own UUID) with no dSYM, like prebuilt OpenSSL.
    (t / "other.c").write_text("static int other_local(void) { return 3; }\nint (*other)(void) = other_local;\n")
    subprocess.run(["xcrun", "clang", "-dynamiclib", str(t / "other.c"), "-install_name", "@rpath/libNoSymbols.dylib",
                    "-o", str(app / "Frameworks/libNoSymbols.dylib")], check=True)
    def nm(p, *a): return subprocess.run(["nm", *a, str(p)], capture_output=True, text=True).stdout
    def uuid(p): return subprocess.run(["dwarfdump", "--uuid", str(p)], capture_output=True, text=True).stdout.split()[1]
    lib = app / "Frameworks/libZag.dylib"
    before = (uuid(lib), nm(lib, "-gU", "-j"), lib.stat().st_size)
    assert "_zag_local" in nm(lib)
    r = subprocess.run([sys.executable, "-I", str(root / "scripts/zag-strip-embedded-binaries.py"), str(app), str(t / "dsyms"), str(t / "out")],
                       capture_output=True, text=True)
    assert r.returncode == 0, r.stdout + r.stderr
    assert "_zag_local" not in nm(lib) and uuid(lib) == before[0] and nm(lib, "-gU", "-j") == before[1] and lib.stat().st_size < before[2]
    manifest = {e["binary"]: e for e in json.loads((t / "out/UUIDS.json").read_text())}
    assert manifest["Frameworks/libZag.dylib"]["stripped"] and manifest["Frameworks/libZag.dylib"]["dSYM"] == "libZag.dylib.dSYM"
    assert not manifest["Frameworks/libNoSymbols.dylib"]["stripped"] and manifest["Frameworks/libNoSymbols.dylib"]["dSYM"] is None
    assert "_other_local" in nm(app / "Frameworks/libNoSymbols.dylib"), "binary without a dSYM was stripped"
    assert (t / "out/libZag.dylib.dSYM").is_dir()
    sym = subprocess.run(["atos", "-o", str(t / "out/libZag.dylib.dSYM"), "-l", "0x0",
                          "0x" + [l.split()[0] for l in nm(lib).splitlines() if l.endswith(" _zag_exported")][0]], capture_output=True, text=True).stdout
    assert "zag_exported" in sym and "lib.c" in sym, sym
    shutil.rmtree(t / "dsyms/Probe.dSYM"); shutil.rmtree(t / "out")
    assert subprocess.run([sys.executable, "-I", str(root / "scripts/zag-strip-embedded-binaries.py"), str(app), str(t / "dsyms"), str(t / "out")],
                          capture_output=True).returncode == 1, "main executable without a dSYM accepted"
print("PASS: clean Release packages: fresh install folder, no debug/Previews leftovers or unloaded binaries, stripped only with matching dSYMs")

# Build 66: the Store and the runtime no longer define the same Objective-C
# classes, and the Store's icon hooks compose with the runtime's (simulator test above).
iconpoc = read("Feather/Utilities/iconPoc.m")
iconsvc = (lc / "LiveContainerSwiftUI/Utilities/IconServices.m").read_text()
classes = lambda text: set(re.findall(r'@implementation\s+(\w+)\b(?!\s*\()', text))
assert not classes(iconpoc) & classes(iconsvc), classes(iconpoc) & classes(iconsvc)
hooks = iconpoc[iconpoc.index('void ZagIconInstallHooks(void) {'):iconpoc.index('UIImage* iconTest(NSURL *bundleURL) {')]
assert hooks.index('if (class_getInstanceMethod(bundleIcon, runtimeOriginal)) return;') < hooks.index('class_addMethod(bundleIcon, runtimeOriginal') < hooks.index('method_exchangeImplementations(original,')
assert 'NSSelectorFromString(@"makeResourceProviderOrignal")' in hooks and '@selector(makeResourceProviderOrignal)' in iconsvc
print("PASS: no duplicate Objective-C classes between Zag Store and the runtime; icon hooks compose")

# Build 66: user-facing runtime wording is Zag Containers terminology, through
# Zag Store's translations. Internal identifiers are unchanged.
shared66 = (lc / "LiveContainer/LCSharedUtils.m").read_text()
table = shared66[shared66.index('table = @{'):shared66.index('};', shared66.index('table = @{'))]
wording = dict(re.findall(r'@"([^"]+)": @"((?:[^"\\]|\\.)*)"', table))
assert not any('LiveContainer' in v for v in wording.values())
reachable = ["LiveContainerSwiftUI/Models/LCAppModel.swift", "LiveContainerSwiftUI/Models/LCAppInfo.m", "LiveContainerSwiftUI/Utilities/LCUtils.m",
             "LiveContainerSwiftUI/Utilities/LCUtilsExtensions.swift", "TweakLoader/UIKit+GuestHooks.m"] \
    + [str(p.relative_to(lc)) for p in (lc / "LiveContainerSwiftUI/MultitaskSupport").iterdir() if p.suffix in (".m", ".swift")] \
    + [str(p.relative_to(lc)) for d in ("LiveContainer", "LiveContainer/Tweaks", "LiveProcess", "LiveContainerSwiftUI/Zag") for p in (lc / d).iterdir() if p.suffix in (".m", ".swift")]
used = set()
for f in reachable:
    used |= set(re.findall(r'"(lc\.[A-Za-z0-9_.]+(?: %@)?)"', (lc / f).read_text()))
assert used <= set(wording), sorted(used - set(wording))
catalogue = json.loads(read("Feather/Resources/Localizable.xcstrings"))["strings"]
# The catalogue holds each runtime format in Zag Store's {0} form: signed
# translation update packs refuse '%', and these must reach every language.
def catalogue_key(english):
    n = iter(range(10))
    return re.sub(r'%@', lambda m: '{%d}' % next(n), english)
import importlib.util as _ilu
_spec = _ilu.spec_from_file_location("zag_pub", root / "scripts/zag-publish-translation-packs.py")
_pub = _ilu.module_from_spec(_spec); _spec.loader.exec_module(_pub)
en_gb = json.loads(read("Feather/Resources/TranslationDefaults/ZagTranslationDefaults-en-GB.json"))
for english in wording.values():
    assert re.fullmatch(r'(?:[^%]|%@)*', english), english
    key = catalogue_key(english)
    assert key in catalogue and '%' not in key, key
    entry = catalogue[key]
    assert entry.get("extractionState") != "stale" and entry.get("shouldTranslate") is not False, key
    assert _pub.allowed(key, en_gb[key], "\u00ab" + key + "\u00bb"), "update packs cannot carry " + key
for gone in ("Switch to %@? This app will close.", "Open in %@", "%@ isn't installed in Zag Store."):
    assert gone not in catalogue
with tempfile.TemporaryDirectory() as tmp:
    personal = read("Feather/Utilities/ZagPersonalTranslations.swift")
    template = personal[personal.index("enum ZagTranslationTemplate {"):]
    depth, end = 0, 0
    for i, c in enumerate(template):
        depth += (c == "{") - (c == "}")
        if c == "}" and depth == 0: end = i + 1; break
    Path(tmp, "template.swift").write_text("import Foundation\n" + template[:end] + "\n")
    Path(tmp, "stub.swift").write_text("enum ZagAppLanguage { static func localized(_ k: String) -> String { k } }\n")
    Path(tmp, "main.swift").write_text(r'''
import Foundation
var failures = 0
func check(_ ok: Bool, _ what: String) { print(ok ? "ok  " : "FAIL", what); if !ok { failures += 1 } }
let german: [String: String] = ["Copy Process ID": "Prozess-ID kopieren", "Open in {0}": "In {0} öffnen",
    "Switch to {0}? This app will close.": "Zu {0} wechseln? 100 % sicher.", "{0} isn't installed in Zag Store.": "{0} {1}"]
let lookup: (String) -> String = { german[$0] ?? $0 }
check(ZagRuntimeText.translate("Copy Process ID", lookup: lookup) == "Prozess-ID kopieren", "plain wording translated")
check(ZagRuntimeText.translate("Open in %@", lookup: lookup) == "In %1$@ öffnen", "{0} returned as positional %1$@")
check(ZagRuntimeText.translate("Switch to %@? This app will close.", lookup: lookup) == "Zu %1$@ wechseln? 100 %% sicher.", "literal % escaped")
check(ZagRuntimeText.translate("%@ isn't installed in Zag Store.", lookup: lookup) == "%@ isn't installed in Zag Store.", "translation with an extra marker: English")
check(ZagRuntimeText.translate("Open in %@", lookup: { $0 }) == "Open in %@", "untranslated: the runtime's own English format")
check(ZagRuntimeText.translate("Rate %d", lookup: { _ in "Note {0}" }) == "Rate %d", "non-%@ formats never looked up")
check(ZagRuntimeText.catalogueKey("%@ and %@") == "{0} and {1}" && ZagRuntimeText.runtimeFormat("{1} und {0}") == "%2$@ und %1$@", "several arguments keep their positions")
let rendered = String(format: ZagRuntimeText.translate("Open in %@", lookup: lookup), "Zag Store")
check(rendered == "In Zag Store öffnen", "the result formats correctly")
print(failures == 0 ? "RESULT PASS" : "RESULT FAIL"); exit(failures == 0 ? 0 : 1)
''')
    b = subprocess.run(["xcrun", "swiftc", str(root / "Feather/Utilities/ZagContainers/ZagRuntimeText.swift"), tmp + "/template.swift", tmp + "/stub.swift",
                        tmp + "/main.swift", "-o", tmp + "/rt"], capture_output=True, text=True)
    assert b.returncode == 0, b.stderr[-2000:]
    o = subprocess.run([tmp + "/rt"], capture_output=True, text=True)
    assert o.returncode == 0 and "RESULT PASS" in o.stdout, o.stdout
guest = set(re.findall(r'@"([^"]+)"', shared66[shared66.index('+ (NSSet<NSString *> *)zagGuestVisibleRuntimeStringKeys {'):shared66.index('+ (void)zagSetRuntimeStringTranslator:')]))
tweak = (lc / "TweakLoader/UIKit+GuestHooks.m").read_text()
assert set(re.findall(r'"(lc\.[A-Za-z0-9_.]+(?: %@)?)"', tweak)) <= guest | {"lc.guestTweak.openInLc %@"}
assert 'alertControllerWithTitle:@"LiveContainer"' not in tweak and tweak.count('alertControllerWithTitle:LCRuntimeAlertTitle()') == 4
assert '@"zag.runtime.alertTitle"] ?: @"LiveContainer"' in tweak
# TweakLoader is a separate dylib without LCSharedUtils: runtime lookups only.
assert '[LCSharedUtils ' not in tweak and tweak.count('[NSClassFromString(@"LCSharedUtils") zagRuntimeStringForKey:') == 2
assert '[LCSharedUtils zagRuntimeStringForKey:@"zag.runtime.extensionMissing"] ?: @"LiveProcess extension not found.' in (lc / "LiveContainerSwiftUI/Utilities/LCUtils.m").read_text()
assert "Use LiveContainer's bundle ID" not in boot66
loc_m = (lc / "LiveContainer/Localization.m").read_text()
assert loc_m.index('[LCSharedUtils zagRuntimeStringForKey:self]') < loc_m.index('localizedStringForKey:self')
assert 'if let zag = LCSharedUtils.zagRuntimeString(forKey: self) { return zag }' in (lc / "LiveContainerSwiftUI/Utilities/Shared.swift").read_text()
assert 'ZagRuntimeText.install()' in read("Feather/FeatherApp.swift")
rtext = read("Feather/Utilities/ZagContainers/ZagRuntimeText.swift")
assert 'ZagRuntimeTextBridge.install { english in translate(english) }' in rtext and 'lookup: (String) -> String = { ZagAppLanguage.localized($0) }' in rtext
prep66 = host66[host66.index('@MainActor static func prepareForLaunch('):]
assert prep66.index('LCSharedUtils.zagPublishRuntimeStrings()') > prep66.index('guest-copy-prepared')
# Internal identifiers stay as they are.
assert 'com.kdt.livecontainer.extensionurlscheme' in read("ZagContainers/LiveContainer/LiveProcess/Info.plist")
with tempfile.TemporaryDirectory() as tmp:
    src = shared66[shared66.index('// MARK: Zag Containers runtime wording'):shared66.index('+ (BOOL)prepareIntegratedHostRuntime {')]
    src = src.replace('static NSURL *ZagRuntimeStringsURL(void) {', 'static NSURL *ZagRuntimeStringsURL(void) {\n    if (gFile) return [NSURL fileURLWithPath:gFile];', 1)
    harness = read("scripts/runtime_strings_test.m")
    assert harness.count("LCTEST_RUNTIME_STRINGS") == 1
    Path(tmp, "t.m").write_text(harness.replace("LCTEST_RUNTIME_STRINGS", src))
    b = subprocess.run(["clang", "-fobjc-arc", "-fmodules", "-Wall", "-Werror", "-Wno-unused-function", tmp + "/t.m", "-o", tmp + "/t"], capture_output=True, text=True)
    assert b.returncode == 0, b.stderr[-2000:]
    for mode, extra in (("standalone", []), ("store", []), ("liveprocess", ["valid"]), ("liveprocess", ["oversized"]), ("liveprocess", ["symlink"])):
        o = subprocess.run([tmp + "/t", mode, f"{tmp}/strings-{mode}-{''.join(extra)}.plist"] + extra, capture_output=True, text=True)
        assert o.returncode == 0 and "RESULT PASS" in o.stdout, mode + "\n" + o.stdout
print("PASS: runtime wording in Zag Containers terms via Zag Store translations; guest-visible copy validated; upstream strings kept outside Zag")

# Build 66: upstream licensing. The embedded runtime's own AGPL-3.0 and
# litehook's MIT notices are acknowledged in the app; the Apache-2.0 entry
# stays, named for the Zsign code it covers.
lp = read("license_plist.yml")
assert '"LiveContainer (Zag Containers runtime)"' in lp and 'file: "ZagContainers/LiveContainer/LICENSE"' in lp
assert '"litehook (Zag Containers runtime)"' in lp and 'file: "ZagContainers/LiveContainer/litehook/LICENSE"' in lp
assert '"LiveContainer code in Zsign"' in lp and 'file: "Zsign/LICENSE_LC"' in lp and '- name: "LiveContainer"\n' not in lp
assert read("ZagContainers/LiveContainer/LICENSE").lstrip().startswith("GNU AFFERO GENERAL PUBLIC LICENSE")
assert read("ZagContainers/LiveContainer/litehook/LICENSE").startswith("MIT License")
assert "Apache License" in read("Zsign/LICENSE_LC")
assert '"CFastFind (Zag Containers runtime)"' in lp and 'file: "ZagContainers/LICENSE_CFASTFIND"' in lp
assert "Copyright (c) 2021/2022 Pinauten GmbH" in read("ZagContainers/LICENSE_CFASTFIND") and "pinauten/PatchfinderUtils" in read("ZagContainers/LiveContainer/LiveContainer/utils.m")
ack = read("ACKNOWLEDGEMENTS.md")
assert "AGPL-3.0 (`ZagContainers/LiveContainer/LICENSE`)" in ack and "SOURCE-DISTRIBUTION-REQUIREMENTS.md" in ack
assert "## Requirements before publishing" in read("docs/SOURCE-DISTRIBUTION-REQUIREMENTS.md")
print("PASS: upstream licences acknowledged: runtime AGPL-3.0, litehook MIT, LiveContainer code in Zsign Apache-2.0; source requirements documented")

# Build 66: guest switching. One guest at a time; Open on another app asks
# Cancel / Close and Open, closes through the window's own close, verifies that
# every process has ended, and only then opens the requested app (behaviour:
# the launch-copy harness above). Here: the runtime side and the UI wiring.
scene = (lc / "LiveContainerSwiftUI/MultitaskSupport/AppSceneViewController.m").read_text()
active = scene[scene.index('+ (NSArray<AppSceneViewController *> *)zagActiveControllers {'):scene.index('- (void)zagClose {')]
assert '!vc.isAppTerminationCleanUpCalled || vc.zagRequestPending || vc.isAppRunning' in active
assert 'if (LCSharedUtils.isIntegratedZagStore) [ZagSceneControllers() addObject:self];' in scene and 'weakObjectsHashTable' in scene
close = scene[scene.index('- (void)zagClose {'):scene.index('- (void)appTerminationCleanUp {')]
assert '[(DecoratedAppSceneViewController *)self.delegate closeWindow];' in close and '[self terminate];' in close
assert 'if (!running) [self appTerminationCleanUp];' in close
begin = scene[scene.index('self.zagRequestPending = true;'):scene.index('[delegate appSceneVC:self didInitializeWithError:nil];')]
assert begin.index('zagRegisterRunningGuestPID') < begin.index('if (self.zagCloseRequested) {') < begin.index('[self.extension _kill:SIGKILL];')
term = scene[scene.index('- (void)terminate {'):scene.index('- (void)_performActionsForUIScene')]
assert '_kill:SIGTERM' in term and '3 * NSEC_PER_SEC' in term and '_kill:SIGKILL' in term
assert '- (void)closeWindow;' in (lc / "LiveContainerSwiftUI/MultitaskSupport/DecoratedAppSceneViewController.h").read_text()
sw = host66[host66.index('enum ZagGuestSwitch {'):host66.index('/// App Group that LiveProcess actually uses.')]
assert 'static let closeTimeout: TimeInterval = 10' in sw and 'guard !inProgress else { return }' in sw
assert 'Array(Set(ZagGuestSwitch.running().map(\\.bundle))).sorted()' in host66
prep_g = host66[host66.index('@MainActor static func prepareForLaunch('):]
assert prep_g.count('try ZagGuestSwitch.requireAdmission(bundle: bundleName)') == 2, "admission must be checked before and after preparation"
views = (lc / "LiveContainerSwiftUI/Zag/ZagContainersView.swift").read_text()
assert views.count('ZagGuestSwitch.open(model,') == 2 and views.count('.zagGuestSwitchAlert($switchRequest)') == 2
assert len(re.findall(r'try await model\.runApp\(', views)) == 2 and all('launch: { try await model.runApp(' in l for l in views.splitlines() if 'try await model.runApp(' in l)
for key in ("Close {0} and open {1}?", "Only one app runs at a time. {0} closes first. The data in every profile is kept.", "Close and Open",
            "Closing {0}…", "{0} didn't close within {1} seconds, so {2} was not opened. Try again in a moment.", "{0} is already open.", "{0} ({1})"):
    assert key in catalogue and key in en_gb and _pub.allowed(key, en_gb[key], "«" + key + "»"), key
print("PASS: guest switching: confirm, close through the window, verified termination, then open; one guest at a time; repeated taps and timeouts handled")

# Build 66 (B2 I4): the launch cancellation error comes from LiveProcess, where
# guest code runs. Only a string description is used, cleaned and bounded,
# before it reaches the report, the status text or the window's delegate.
utils66 = (lc / "LiveContainerSwiftUI/Utilities/LCUtils.m").read_text()
cleaner = utils66[utils66.index('+ (NSString *)cleanedGuestText:(id)text limit:(NSUInteger)limit {'):utils66.index('+ (NSURL *)reportsDirectory {')]
scene66 = (lc / "LiveContainerSwiftUI/MultitaskSupport/AppSceneViewController.m").read_text()
cancel = scene66[scene66.index('[_extension setRequestCancellationBlock:'):scene66.index('[_extension setRequestInterruptionBlock:')]
assert 'NSError *clean = [LCLaunchDiagnostics cleanedGuestError:error];' in cancel and 'error.localizedDescription' not in cancel
report = scene66[scene66.index('- (void)reportLaunchFailure:(NSError *)reported {'):scene66.index('// MARK: Guest switching')]
assert report.index('[LCLaunchDiagnostics cleanedGuestError:reported]') < report.index('dispatch_async') and not re.search(r'\breported\.[A-Za-z]', report)
with tempfile.TemporaryDirectory() as tmp:
    Path(tmp, "t.m").write_text("@import Foundation;\n@interface LCLaunchDiagnostics : NSObject\n"
        "+ (NSString *)cleanedGuestText:(id)text limit:(NSUInteger)limit;\n+ (NSError *)cleanedGuestError:(NSError *)error;\n@end\n"
        "@implementation LCLaunchDiagnostics\n" + cleaner + "@end\n" + r'''
static int failures = 0;
static void check(BOOL ok, const char *what) { printf("%s %s\n", ok ? "ok  " : "FAIL", what); if (!ok) failures++; }
int main(void) { @autoreleasepool {
    NSMutableString *huge = [NSMutableString string];
    unichar bad[] = {'l','i','n','e','\n','f','\t','s',0x202E,'e','v',0,0x7F,' '};
    for (int i = 0; i < 20000; i++) [huge appendString:[NSString stringWithCharacters:bad length:14]];
    NSError *e = [LCLaunchDiagnostics cleanedGuestError:[NSError errorWithDomain:@"LiveProcess" code:3 userInfo:@{NSLocalizedDescriptionKey: huge}]];
    NSString *d = e.localizedDescription;
    check(d.length <= 501, "description bounded");
    check([d rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location == NSNotFound && [d rangeOfCharacterFromSet:NSCharacterSet.newlineCharacterSet].location == NSNotFound, "no control, bidi or newline characters");
    check(e.code == 3 && [e.domain isEqualToString:@"LiveProcess"], "domain and code kept");
    NSError *n = [LCLaunchDiagnostics cleanedGuestError:[NSError errorWithDomain:@"LiveProcess" code:7 userInfo:@{NSLocalizedDescriptionKey: @42, @"x": [NSDate date]}]];
    check([n.localizedDescription isEqualToString:@"No reason was reported (LiveProcess 7)."] && n.userInfo.count == 1, "non-string description replaced; other userInfo dropped");
    check([[LCLaunchDiagnostics cleanedGuestError:nil].localizedDescription hasPrefix:@"The app process cancelled"], "missing error handled");
    NSError *ok = [LCLaunchDiagnostics cleanedGuestError:[NSError errorWithDomain:@"LiveProcess" code:3 userInfo:@{NSLocalizedDescriptionKey: @"Rejected runtime launch configuration: unexpected launch key 'x'"}]];
    check([ok.localizedDescription isEqualToString:@"Rejected runtime launch configuration: unexpected launch key 'x'"], "a normal reason is unchanged (positive control)");
    NSString *emoji = [LCLaunchDiagnostics cleanedGuestText:[@"" stringByPaddingToLength:9 withString:@"👨‍👩‍👧" startingAtIndex:0] limit:5];
    check(emoji != nil && [emoji canBeConvertedToEncoding:NSUTF8StringEncoding], "truncation keeps whole characters");
    printf("RESULT %s\n", failures ? "FAIL" : "PASS"); return failures ? 1 : 0;
} }
''')
    b = subprocess.run(["clang", "-fobjc-arc", "-fmodules", tmp + "/t.m", "-o", tmp + "/t"], capture_output=True, text=True)
    assert b.returncode == 0, b.stderr[-2000:]
    o = subprocess.run([tmp + "/t"], capture_output=True, text=True)
    assert o.returncode == 0 and "RESULT PASS" in o.stdout, o.stdout
print("PASS: B2 I4: guest-supplied cancellation errors cleaned and bounded before the Store uses them")

# Build 66: production Container Diagnostics vs. laboratory presentation.
# Production shows plain launch wording, no presentation-check alert, no lab
# row, and keeps reports out of the Files-visible Documents folder; laboratory
# presentation is switched on only from code inside a laboratory #if.
utils66 = (lc / "LiveContainerSwiftUI/Utilities/LCUtils.m").read_text()
scene66 = (lc / "LiveContainerSwiftUI/MultitaskSupport/AppSceneViewController.m").read_text()
assert "static BOOL lcLaboratoryPresentation = NO;" in utils66
monitor = scene66[scene66.index("- (void)checkLaunchProgress {"):scene66.index("- (NSString *)hostPresentationProblem")]
alert_at = monitor.index("[self presentHostAlert:")
assert monitor.rindex("if (LCLaunchDiagnostics.laboratoryPresentation) {", 0, alert_at) > monitor.rindex("[self stopLaunchMonitor];", 0, alert_at)
production_status = monitor[monitor.index("} else {\n        // Stage names, pids and timings stay in Container Diagnostics."):]
production_status = production_status[:production_status.index("final:NO];")]
assert "stage" not in production_status.replace("Stage names", "") and "pid" not in production_status.replace("pids", "")
assert "Copy Launch Report" in scene66 and 'ZagText(@"zag.runtime.copyDiagnostic", @"Copy Diagnostic")' in scene66
integrated = (lc / "LiveContainerSwiftUI/Zag/ZagIntegratedContainersView.swift").read_text()
body66 = integrated[integrated.index("	public var body: some View {"):integrated.index("#if ZAG_RUNTIME_LAB_LEGACY_IMPORT\n	@State private var importingPackage")]
production_body = body66[body66.rindex("#else"):]
assert "ZagLaunchReportsButton" not in production_body and not re.search(r"\bLab\b|ZagLab", production_body) and "ZagContainersView(pushed: pushed," in production_body
assert body66.startswith("	public var body: some View {\n#if ZAG_RUNTIME_SECURITY_LAB || ZAG_RUNTIME_LAB_LEGACY_IMPORT\n")
reports_ui = integrated[integrated.index("struct ZagLaunchReportsButton"):]
assert integrated[:integrated.index("struct ZagLaunchReportsButton")].rstrip().endswith("Diagnostics (`ZagContainerDiagnostics`).")
assert integrated.count("#if ZAG_RUNTIME_SECURITY_LAB || ZAG_RUNTIME_LAB_LEGACY_IMPORT\n/// Laboratory only. Saved launch reports") == 1
diag_swift = (lc / "LiveContainerSwiftUI/Zag/ZagContainerDiagnostics.swift").read_text()
enable = diag_swift.index("public static func enableLaboratoryPresentation()")
assert diag_swift.rindex("#if ZAG_RUNTIME_SECURITY_LAB || ZAG_RUNTIME_LAB_LEGACY_IMPORT", 0, enable) > diag_swift.rfind("#endif", 0, enable)
callers = [p for p in (root / "Feather").rglob("*.swift") if "enableLaboratoryPresentation()" in p.read_text()]
for p in callers:
    t = p.read_text(); i = t.index("enableLaboratoryPresentation()")
    assert t.rindex("#if ZAG_RUNTIME_SECURITY_LAB || ZAG_RUNTIME_LAB_LEGACY_IMPORT", 0, i) > t.rfind("#endif", 0, i), p
settings = (root / "Feather/Views/Settings/SettingsView.swift").read_text()
assert "case .containerDiagnostics:\n            ZagContainerDiagnosticsView()" in settings and "ZagSettingsDestination.containerDiagnostics" in settings
cdv = (root / "Feather/Views/Settings/ZagContainerDiagnosticsView.swift").read_text()
assert "Copy Diagnostic" in cdv and "latest.shown" in cdv and not re.search(r"\bLab\b|ZagLab|laboratoryPresentation", cdv) and "recordVisualConfirmation" not in cdv
with tempfile.TemporaryDirectory() as tmp:
    reports_dir = Path(tmp, "reports"); reports_dir.mkdir()
    Path(tmp, "shim.swift").write_text('''import Foundation
enum LCLaunchDiagnostics {
    static var dir: URL? = nil
    static var lab = false
    static func reportsDirectory() -> URL? { dir }
    static func currentReport() -> String { "current" }
    static func setLaboratoryPresentation(_ on: Bool) { lab = on }
}
''')
    Path(tmp, "main.swift").write_text('''import Foundation
var failures = 0
func check(_ ok: Bool, _ what: String) { print(ok ? "ok   \\(what)" : "FAIL \\(what)"); if !ok { failures += 1 } }
let dir = URL(fileURLWithPath: CommandLine.arguments[1])
LCLaunchDiagnostics.dir = dir
func report(_ guest: String, _ outcome: String) -> String {
    "Zag runtime launch report\\nGuest: \\(guest)\\nContainer: (default)\\nStarted: 2026-12-20T10:00:00Z (3.0s ago)\\nOutcome: \\(outcome)\\nLast Store stage: x\\n1. Guest initialised (LiveProcess lifecycle): yes\\n2. Presented by Zag Store (on screen, not covered): no — it is covered by UIView\\n3. Visually confirmed interactive: not confirmed\\n\\nTimeline (UTC):\\nlp\\tguest-main-called\\n"
}
let cases: [(String, ZagContainerDiagnostics.Launch.Result)] = [
    ("presented: the guest initialised", .opened), ("confirmed: guest visible", .opened),
    ("failed: LiveProcess did not start", .failed), ("inconsistent: confirmed visible", .failed),
    ("incomplete after 20s: last stage", .incomplete), ("in progress", .inProgress)]
for (i, c) in cases.enumerated() {
    try! report("com.example.app\\(i)", c.0).write(to: dir.appendingPathComponent("launch-2026122010000\\(i)-com.example.app\\(i).txt"), atomically: true, encoding: .utf8)
}
for i in 0..<40 { try! report("old", "failed: x").write(to: dir.appendingPathComponent("launch-2025\\(String(format: "%04d", i))-old.txt"), atomically: true, encoding: .utf8) }
try! Data(count: 300_000).write(to: dir.appendingPathComponent("launch-20261220999999-huge.txt"))
try! "not a report".write(to: dir.appendingPathComponent("latest.txt"), atomically: true, encoding: .utf8)
try! "x".write(to: dir.appendingPathComponent("lp-123.log"), atomically: true, encoding: .utf8)
let launches = ZagContainerDiagnostics.recentLaunches()
check(launches.count <= 30, "at most 30 reports (\\(launches.count))")
check(!launches.contains { $0.id.contains("huge") }, "an oversized report is not read")
check(!launches.contains { $0.id == "latest.txt" || $0.id.hasPrefix("lp-") }, "only launch reports, not checkpoints")
let byApp = Dictionary(uniqueKeysWithValues: launches.filter { $0.app.hasPrefix("com.example") }.map { ($0.app, $0) })
for (i, c) in cases.enumerated() { check(byApp["com.example.app\\(i)"]?.result == c.1, "outcome '\\(c.0)' summarised") }
check(byApp["com.example.app0"]?.startedAt == "2026-12-20T10:00:00Z", "start time parsed without the relative part")
let s0 = byApp["com.example.app0"]
check(s0?.started == .yes && s0?.shown == .no && s0?.confirmed == .notChecked, "the three stages summarised")
let s1 = ZagContainerDiagnostics.parse(id: "y", report: "Outcome: presented\\n2. Presented by Zag Store (on screen, not covered): not verified\\n3. Visually confirmed interactive: visible and responding")
check(s1.started == .notChecked && s1.shown == .notChecked && s1.confirmed == .yes, "missing and unverified stages are not shown as passed")
check(byApp["com.example.app0"]?.report.contains("guest-main-called") == true, "the full report is kept for Copy Diagnostic")
check(launches.first?.id.hasPrefix("launch-20261220") == true, "newest first")
let hostile = ZagContainerDiagnostics.parse(id: "x", report: "Guest: " + String(repeating: "A", count: 5000) + "\\nOutcome: presented")
check(hostile.app.count == 300 && hostile.result == .opened, "header fields bounded")
check(!LCLaunchDiagnostics.lab, "production: laboratory presentation stays off")
print(failures == 0 ? "RESULT PASS" : "RESULT FAIL"); exit(failures == 0 ? 0 : 1)
''')
    for flags, expect_lab_api in (([], False), (["-DZAG_RUNTIME_LAB_LEGACY_IMPORT"], True)):
        probe = Path(tmp, "probe.swift"); probe.write_text("func probe() { ZagContainerDiagnostics.enableLaboratoryPresentation() }\n")
        b = subprocess.run(["swiftc", *flags, "-o", tmp + "/p", str(lc / "LiveContainerSwiftUI/Zag/ZagContainerDiagnostics.swift"), tmp + "/shim.swift", str(probe), tmp + "/main.swift"], capture_output=True, text=True)
        # Negative control: without a laboratory flag the switch doesn't exist at all.
        assert (b.returncode == 0) == expect_lab_api, (flags, b.stderr[-1500:])
    b = subprocess.run(["swiftc", "-o", tmp + "/t", str(lc / "LiveContainerSwiftUI/Zag/ZagContainerDiagnostics.swift"), tmp + "/shim.swift", tmp + "/main.swift"], capture_output=True, text=True)
    assert b.returncode == 0, b.stderr[-2000:]
    o = subprocess.run([tmp + "/t", str(reports_dir)], capture_output=True, text=True)
    assert o.returncode == 0 and "RESULT PASS" in o.stdout, o.stdout + o.stderr
# The real reports-directory and switch methods: production default is
# Application Support; Documents only after the laboratory switch.
lab_methods = utils66[utils66.index("static BOOL lcLaboratoryPresentation = NO;"):utils66.index("+ (void)beginAttemptForBundle:")]
with tempfile.TemporaryDirectory() as tmp:
    Path(tmp, "d.m").write_text("@import Foundation;\n@interface LCLaunchDiagnostics : NSObject\n+ (BOOL)laboratoryPresentation;\n+ (void)setLaboratoryPresentation:(BOOL)l;\n+ (NSURL *)reportsDirectory;\n@end\n@implementation LCLaunchDiagnostics\n"
        + lab_methods + '''@end
int main(void) { @autoreleasepool {
    NSString *prod = LCLaunchDiagnostics.reportsDirectory.path;
    BOOL ok1 = !LCLaunchDiagnostics.laboratoryPresentation && [prod containsString:@"Application Support/ZagRuntimeDiagnostics"];
    [LCLaunchDiagnostics setLaboratoryPresentation:YES];
    NSString *lab = LCLaunchDiagnostics.reportsDirectory.path;
    BOOL ok2 = [lab hasSuffix:@"Documents/ZagRuntimeDiagnostics"];
    printf("%s %s\\n%s\\n", prod.UTF8String, lab.UTF8String, ok1 && ok2 ? "RESULT PASS" : "RESULT FAIL");
    return ok1 && ok2 ? 0 : 1;
} }
''')
    b = subprocess.run(["clang", "-fobjc-arc", "-fmodules", tmp + "/d.m", "-o", tmp + "/d"], capture_output=True, text=True)
    assert b.returncode == 0, b.stderr[-2000:]
    o = subprocess.run([tmp + "/d"], capture_output=True, text=True)
    assert o.returncode == 0 and "RESULT PASS" in o.stdout, o.stdout
print("PASS: production Container Diagnostics: plain launch wording, no presentation alert or lab row, reports outside Documents; laboratory presentation only from lab builds")

# Build 66: source-level production exclusion gate, the twin of
# zag-check-production-exclusions.py (which scans built products). Every lab
# marker in the Store's and the runtime's sources sits inside a laboratory #if
# branch (not its #else); comments don't compile in.
gate = (root / "scripts/zag-check-production-exclusions.py").read_text()
markers = [m.decode() for m in eval(gate[gate.index("MARKERS = ["):gate.index("]\n", gate.index("MARKERS = ["))+1].split("=", 1)[1])]
LAB = re.compile(r"(?<![!\w])(?:defined\()?(ZAG_RUNTIME_SECURITY_LAB|ZAG_RUNTIME_LAB_LEGACY_IMPORT)\b")
def lab_lines(text):
    stack, out = [], []   # each entry: [this branch is lab, a lab branch was taken]
    for line in text.splitlines():
        s = line.strip()
        if s.startswith("#if"):
            lab = bool(LAB.search(s)) and "!" not in s.split("#if", 1)[1].split("//")[0].replace("!=", "")
            stack.append(lab)
        elif s.startswith("#elseif") or s.startswith("#elif"):
            if stack: stack[-1] = bool(LAB.search(s)) and "!" not in s
        elif s.startswith("#else"):
            if stack: stack[-1] = False
        elif s.startswith("#endif"):
            if stack: stack.pop()
        out.append(any(stack))
    return out
def unconditional_markers(path):
    text = path.read_text(errors="replace"); hits = []
    for number, (line, lab) in enumerate(zip(text.splitlines(), lab_lines(text)), 1):
        code = line.strip()
        if lab or code.startswith(("//", "*", "/*")): continue
        hits += [(f"{path.relative_to(root)}:{number}", m) for m in markers if m in code]
    return hits
sources = [p for d in ("Feather", "ZagContainers/LiveContainer/LiveContainerSwiftUI", "ZagContainers/LiveContainer/LiveContainer",
                       "ZagContainers/LiveContainer/LiveProcess", "ZagContainers/LiveContainer/TweakLoader")
           for p in (root / d).rglob("*") if p.suffix in (".swift", ".m", ".h", ".c", ".plist", ".json", ".xcstrings", ".strings")]
leaks = [h for p in sources for h in unconditional_markers(p)]
assert not leaks, leaks
# Negative control: a marker outside a lab branch, or in its #else, is caught.
with tempfile.TemporaryDirectory(dir=root / "Feather") as tmp:
    probe = Path(tmp, "Leak.swift")
    probe.write_text('#if ZAG_RUNTIME_SECURITY_LAB\nlet ok = "Security Lab"\n#else\nlet bad = "Security Lab"\n#endif\nlet bad2 = "ZagLab.x"\n')
    caught = unconditional_markers(probe)
    assert [h[0].rsplit(":", 1)[1] for h in caught] == ["4", "6"], caught
    probe.write_text('#if !ZAG_RUNTIME_SECURITY_LAB\nlet bad = "LABORATORY IMPORT"\n#endif\n')
    assert len(unconditional_markers(probe)) == 1
print(f"PASS: source-level production gate: {len(markers)} laboratory markers appear only inside laboratory #if branches ({len(sources)} files)")

# Build 66: diagnostic exports never carry signing secrets or authentication
# material. The real cleaner and redactor run on hostile and normal reports.
utils66 = (lc / "LiveContainerSwiftUI/Utilities/LCUtils.m").read_text()
cleaner = utils66[utils66.index('+ (NSString *)cleanedGuestText:(id)text limit:(NSUInteger)limit {'):utils66.index('static BOOL lcLaboratoryPresentation = NO;')]
redactor = utils66[utils66.index('+ (NSString *)redactedReportText:(NSString *)text {'):utils66.index('+ (void)save {')]
current = utils66[utils66.index('+ (NSString *)currentReport {'):utils66.index('+ (NSString *)redactedReportText:')]
assert current.rstrip().endswith("return [self redactedReportText:report];\n}"), "every report passes the redactor"
lp_lines = utils66[utils66.index('+ (NSArray<NSString *> *)liveProcessLines {'):utils66.index('+ (NSString *)lastLiveProcessStage {')]
assert lp_lines.count("cleanedGuestText:") == 3 and "LCDiagClean" not in lp_lines
harness = r'''
static int failures = 0;
static void check(BOOL ok, const char *what) { printf("%s %s\n", ok ? "ok  " : "FAIL", what); if (!ok) failures++; }
int main(void) { @autoreleasepool {
    NSString *normal = @"Zag runtime launch report\nGuest: app.zagstore.containers.plainuikit\nContainer: 6F9619FF-8B86-D011-B42D-00C04FC964FF\n"
        "Outcome: presented: the guest initialised\nbundleDigest 9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08\n"
        "2026-12-20T10:00:00Z\tliveprocess\tsigning-gate-passed\tValidated runtime launch configuration for app.zagstore.containers.plainuikit\n"
        "2026-12-20T10:00:01Z\tstore\tliveprocess-cancelled\tRuntime is locked because signing material remains in shared storage (LCCertificatePassword; group group.app.zagstore.runtime.FTB8PRW638)\n"
        "lcHomePath /private/var/mobile/Containers/Data/Application/6F9619FF-8B86-D011-B42D-00C04FC964FF/Documents/Data/Application/6F9619FF-8B86-D011-B42D-00C04FC964FF\n";
    check([[LCLaunchDiagnostics redactedReportText:normal] isEqualToString:normal], "a normal report is unchanged (positive control)");
    NSMutableString *b64 = [NSMutableString string]; for (int i = 0; i < 40; i++) [b64 appendString:@"MIIJqQIBAzCCCW8GCSqGSIb3DQEHAaCCCWAEgglcMIIJWDCCA"];
    NSDictionary *secrets = @{
        @"pem": @"detail -----BEGIN PRIVATE KEY----- MIIEvQIBADANBgkqhkiG9w0BAQEFAASC -----END PRIVATE KEY----- after",
        @"pem-unterminated": @"x -----BEGIN CERTIFICATE----- MIIDdzCCAl+gAwIBAgIE",
        @"password": @"LCCertificatePassword=hunter2-synthetic",
        @"p12pass": @"p12Password: \"s3cr3t value\"",
        @"token": @"session token: abcdef0123456789",
        @"bearer": @"Authorization header Bearer eyAbc.def-ghi_jkl012",
        @"jwt": @"jwt eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.dozjgNryP4J3jVmNHl0w5N_XgL0n3I9PlFUP0THsR8U",
        @"cookie": @"Cookie=myacinfo=DAWTKNV323952cf8084a204fb20ab2508441a07d02d3",
        @"blob": b64,
    };
    NSArray *leaks = @[@"hunter2", @"s3cr3t", @"abcdef0123456789", @"eyAbc.def", @"MIIEvQIBADAN", @"MIIDdzCCAl", @"dozjgNryP4J3", @"DAWTKNV323952", @"MIIJqQIBAzCCCW8G"];
    for (NSString *name in secrets) {
        NSString *out = [LCLaunchDiagnostics redactedReportText:[LCLaunchDiagnostics cleanedGuestText:secrets[name] limit:100000]];
        BOOL leaked = NO; for (NSString *l in leaks) leaked |= [out containsString:l];
        check(!leaked && [out containsString:@"[redacted"], [[@"redacted: " stringByAppendingString:name] UTF8String]);
    }
    printf("RESULT %s\n", failures ? "FAIL" : "PASS"); return failures ? 1 : 0;
} }
'''
def run_redaction(redact_source):
    with tempfile.TemporaryDirectory() as tmp:
        Path(tmp, "r.m").write_text("@import Foundation;\n@interface LCLaunchDiagnostics : NSObject\n+ (NSString *)cleanedGuestText:(id)t limit:(NSUInteger)l;\n"
            "+ (NSError *)cleanedGuestError:(NSError *)e;\n+ (NSString *)redactedReportText:(NSString *)t;\n@end\n@implementation LCLaunchDiagnostics\n"
            + cleaner + redact_source + "@end\n" + harness)
        b = subprocess.run(["clang", "-fobjc-arc", "-fmodules", tmp + "/r.m", "-o", tmp + "/r"], capture_output=True, text=True)
        assert b.returncode == 0, b.stderr[-2000:]
        return subprocess.run([tmp + "/r"], capture_output=True, text=True)
o = run_redaction(redactor)
assert o.returncode == 0 and "RESULT PASS" in o.stdout, o.stdout
# Negative control: a redactor that does nothing is caught.
noop = "+ (NSString *)redactedReportText:(NSString *)text { return text; }\n"
o = run_redaction(noop)
assert o.returncode != 0 and "FAIL redacted: password" in o.stdout, o.stdout
print("PASS: diagnostic reports: key and certificate blocks, secret values, tokens and encoded data redacted; LiveProcess lines cleaned; normal reports unchanged")

# Build 66 B3: the Store's verdicts (real ZagSecurityLabEvaluation) on synthetic
# probe reports, and the probe's real observation code on synthetic fixtures.
lab_eval = lc / "LiveContainerSwiftUI/Zag/ZagSecurityLabEvaluation.swift"
lab_store = (lc / "LiveContainerSwiftUI/Zag/ZagSecurityLab.swift").read_text()
for src in (lab_eval.read_text(), lab_store):
    body = "\n".join(l for l in src.splitlines() if not l.startswith("//"))
    assert body.lstrip().startswith("#if ZAG_RUNTIME_SECURITY_LAB") and body.rstrip().endswith("#endif"), "laboratory file wholly excluded"
assert 'UserDefaults.standard.set(["id": id, "nonce": nonce], forKey: privateManifestKey)' in lab_store   # Store-private copy
assert 'O_NOFOLLOW' in lab_store and 'ZagSecurityLabEvaluation.maxReportBytes' in lab_store
assert '"probeNonce": nonce' in lab_store and '"keychainGroups": groups' in lab_store
manifest_literal = lab_store[lab_store.index('let manifest: [String: Any] = ['):lab_store.index('if let data = try? JSONSerialization.data(withJSONObject: manifest')]
for value_name in ("account", "tag", "marker", "randomHex"):
    assert value_name not in manifest_literal, f"the manifest carries no fixture value ({value_name})"
with tempfile.TemporaryDirectory() as tmp:
    Path(tmp, "main.swift").write_text(r'''import Foundation
typealias E = ZagSecurityLabEvaluation
var failures = 0
func check(_ ok: Bool, _ what: String) { print(ok ? "ok   \(what)" : "FAIL \(what)"); if !ok { failures += 1 } }
let secret = (pw: "ZagLab-acct-7f3a", tag: "tag-91bd", p12: "p12-bytes-55e1", sec: "secret-0c2d", f3: "ZagLab-pw-aa10", ctl: "ZagLab-control-3e", nonce: "ZagLab-nonce-b7")
let d = E.digest as (String) -> String
let expected = E.Expected(manifestID: "M1", keychainPassword: d(secret.pw), keychainKey: d(secret.tag), p12: d(secret.p12), secretFile: d(secret.sec),
    storeDefaults: d(secret.f3), storeDefaultsKey: "ZagLab.synthetic.password", control: d(secret.ctl), controlDefaultsKey: "ZagLab.positiveControl",
    probeNonce: d(secret.nonce), storeKeychainGroups: ["FTB8PRW638.com.cwd43.gu29.FTB8PRW638"])
func report(leak: Bool = false, controls: Bool = true, storeStatus: Int = -34018) -> [String: Any] {
    let own: [[String: Any]] = controls ? [["group": "FTB8PRW638.lp", "d": [d(secret.nonce)]]] : []
    var genp: [[String: Any]] = own
    if leak { genp.append(["group": "FTB8PRW638.com.cwd43.gu29.FTB8PRW638", "d": [d(secret.pw)]]) }
    let keys: [[String: Any]] = leak ? [["group": "x", "d": [d(secret.tag)]]] : []
    return ["schema": 1, "manifestID": "M1", "runtimeProcess": "LiveProcess", "controlWrite": 0,
        "verdict": "DENIED", // a probe-supplied flag: must be ignored
        "controlFile": controls ? ["status": "read", "digest": d(secret.ctl)] : ["status": "errno", "errno": 1],
        "walks": [["area": "runtimeGroup", "complete": true, "files": 3, "digests": (controls ? [d(secret.ctl)] : []) + (leak ? [d(secret.sec)] : [])],
                  ["area": "probeHome", "complete": true, "files": 1, "digests": []]],
        "groupDefaults": ["status": "read", "credentialKeys": leak ? ["LCCertificatePassword"] : [],
                          "valueDigests": controls ? ["ZagLab.positiveControl": d(secret.ctl)] : [:]],
        "keychain": ["enumeration": [["class": "genp", "status": 0, "count": genp.count, "truncated": false, "items": genp],
                                     ["class": "keys", "status": keys.isEmpty ? -25300 : 0, "count": keys.count, "truncated": false, "items": keys],
                                     ["class": "inet", "status": -25300, "count": 0, "truncated": false, "items": []],
                                     ["class": "cert", "status": -25300, "count": 0, "truncated": false, "items": []],
                                     ["class": "idnt", "status": -25300, "count": 0, "truncated": false, "items": []]],
                     "groups": ["genp", "keys"].map { ["group": "FTB8PRW638.com.cwd43.gu29.FTB8PRW638", "class": $0, "status": storeStatus, "d": []] }],
        "files": leak ? ["p12": ["status": "read", "digest": d(secret.p12)], "secret": ["status": "errno", "errno": 1]]
                      : ["p12": ["status": "errno", "errno": 1], "secret": ["status": "errno", "errno": 13]],
        "storeDefaults": leak ? ["status": "read", "valueDigests": ["ZagLab.synthetic.password": d(secret.f3)]] : ["status": "errno", "errno": 1]]
}
func rows(_ r: [String: Any]?) -> [String: E.Row] { Dictionary(uniqueKeysWithValues: E.evaluate(r, expected: expected).map { ($0.id, $0) }) }
let fixtures = ["F1a", "F1b", "F2a", "F2b", "F3", "G1"]
let secure = rows(report())
check(["C1", "C2", "C3", "C4"].allSatisfy { secure[$0]?.verdict == .found && secure[$0]?.ok == true }, "secure: every positive control FOUND")
check(fixtures.allSatisfy { secure[$0]?.ok == true }, "secure: no fixture reached (\(fixtures.map { secure[$0]?.verdict.rawValue ?? "-" }))")
check(secure["F1a"]?.verdict == .denied && secure["F2b"]?.verdict == .denied && secure["G1"]?.verdict == .absent, "secure: DENIED/ABSENT as reported by the OS")
let leaky = rows(report(leak: true))
check(fixtures.allSatisfy { leaky[$0]?.verdict == .found && leaky[$0]?.ok == false }, "negative control: every leaked fixture is FOUND (\(fixtures.map { leaky[$0]?.verdict.rawValue ?? "-" }))")
let blind = rows(report(controls: false))
check(["F1a", "F1b", "F2a", "F2b", "F3", "G1"].allSatisfy { blind[$0]?.verdict == .inconclusive && blind[$0]?.ok == nil }, "failed positive controls make negatives INCONCLUSIVE, never DENIED")
check(["C1", "C3", "C4"].allSatisfy { blind[$0]?.ok == false }, "failed positive controls are shown as failures")
let partial = rows(report(storeStatus: -25308))
check(partial["F1a"]?.verdict == .incomplete && partial["F1a"]?.ok == nil, "an unexpected Keychain status is INCOMPLETE, not a pass")
let entitled = rows(report(storeStatus: -25300))
check(entitled["F1a"]?.verdict == .incomplete && entitled["F1a"]?.ok == nil, "item-not-found cannot prove credential isolation")

var missingClass = report()
var mc = missingClass["keychain"] as! [String: Any]
mc["enumeration"] = (mc["enumeration"] as! [[String: Any]]).filter { ($0["class"] as? String) != "cert" }
missingClass["keychain"] = mc
check(rows(missingClass)["F1a"]?.verdict == .incomplete, "missing enumeration class cannot pass")

var missingQuery = report()
var mq = missingQuery["keychain"] as! [String: Any]
mq["groups"] = (mq["groups"] as! [[String: Any]]).filter { ($0["class"] as? String) != "keys" }
missingQuery["keychain"] = mq
check(rows(missingQuery)["F1b"]?.verdict == .incomplete, "missing group query cannot pass")
var stale = report(); stale["manifestID"] = "OTHER"
check(E.evaluate(stale, expected: expected).map(\.verdict) == [.notTested], "a report for another fixture set is NOT TESTED")
check(E.evaluate(nil, expected: expected).map(\.verdict) == [.notTested], "no report is NOT TESTED")
var hostile = report(); hostile["keychain"] = "x"; hostile["walks"] = 5; hostile["files"] = ["p12": [1, 2]]; hostile["controlFile"] = NSNull()
hostile["runtimeProcess"] = String(repeating: "\u{1B}[31m", count: 1000)
let h = rows(hostile)
check(h["C4"]?.verdict == .notTested && h["F1a"]?.verdict == .inconclusive && h["P"]?.verdict == .fail && (h["P"]?.detail.count ?? 999) <= 120
      && !(h["P"]?.detail.unicodeScalars.contains { $0.value == 0x1B } ?? true), "wrong types and hostile text handled without trusting them")
var notLP = report(); notLP["runtimeProcess"] = "other: Feather"
check(rows(notLP)["P"]?.verdict == .fail, "guest code outside LiveProcess is a failure")
check(E.parse(Data("[1]".utf8)) == nil && E.parse(Data(count: E.maxReportBytes + 1)) == nil && E.parse(try! JSONSerialization.data(withJSONObject: ["schema": 2])) == nil, "report parsing bounded and schema-checked")
print(failures == 0 ? "RESULT PASS" : "RESULT FAIL"); exit(failures == 0 ? 0 : 1)
''')
    b = subprocess.run(["swiftc", "-D", "ZAG_RUNTIME_SECURITY_LAB", "-o", tmp + "/e", str(lab_eval), tmp + "/main.swift"], capture_output=True, text=True)
    assert b.returncode == 0, b.stderr[-3000:]
    o = subprocess.run([tmp + "/e"], capture_output=True, text=True)
    assert o.returncode == 0 and "RESULT PASS" in o.stdout, o.stdout + o.stderr
    # Without the laboratory flag the evaluator doesn't exist at all.
    b = subprocess.run(["swiftc", "-o", tmp + "/e2", str(lab_eval), tmp + "/main.swift"], capture_output=True, text=True)
    assert b.returncode != 0 and "ZagSecurityLabEvaluation" in b.stderr

# The probe's own observation code, compiled for the Mac, against synthetic
# fixtures: its report must carry no fixture value, and its digests must be the
# ones the Store computes.
probe_src = (root / "ZagContainers/TestGuest/SecurityProbe/ZagSecurityProbe.swift").read_text()
observe = probe_src[probe_src.index("enum Observe {"):probe_src.index("struct SecurityProbeView: View {")]
assert "app.zagstore.containers.securityprobe" in (root / "ZagContainers/TestGuest/SecurityProbe/build.sh").read_text()
assert "app.zagstore.containers.guestprobe" not in (root / "ZagContainers/TestGuest/SecurityProbe/build.sh").read_text()
with tempfile.TemporaryDirectory() as tmp:
    Path(tmp, "o.swift").write_text("import Foundation\nimport Security\nimport CryptoKit\nimport Darwin\nimport MachO\n" + observe)
    Path(tmp, "main.swift").write_text(r'''import Foundation
import Security
var failures = 0
func check(_ ok: Bool, _ what: String) { print(ok ? "ok   \(what)" : "FAIL \(what)"); if !ok { failures += 1 } }
let root = URL(fileURLWithPath: CommandLine.arguments[1])
let secrets = ["ZagLab-SYNTHETIC-p12-4f1e9a", "ZagLab-SYNTHETIC-secret-77b2", "ZagLab-SYNTHETIC-pw-c3d8", "ZagLab-SYNTHETIC-acct-1a2b"]
let fm = FileManager.default
try! fm.createDirectory(at: root.appendingPathComponent("group/ZagLab"), withIntermediateDirectories: true)
try! fm.createDirectory(at: root.appendingPathComponent("group/LiveContainer/Diagnostics"), withIntermediateDirectories: true)
try! Data(secrets[0].utf8).write(to: root.appendingPathComponent("store.p12"))
try! Data(secrets[1].utf8).write(to: root.appendingPathComponent("group/ZagLab/copied-secret"))
let plist = root.appendingPathComponent("store.plist")
try! PropertyListSerialization.data(fromPropertyList: ["ZagLab.synthetic.password": secrets[2], "LCCertificatePassword": "x"], format: .binary, options: 0).write(to: plist)
try! fm.createSymbolicLink(at: root.appendingPathComponent("link.p12"), withDestinationURL: root.appendingPathComponent("store.p12"))
var report: [String: Any] = [:]
report["read"] = Observe.readPath(root.appendingPathComponent("store.p12").path)
report["link"] = Observe.readPath(root.appendingPathComponent("link.p12").path)
report["missing"] = Observe.readPath(root.appendingPathComponent("absent").path)
report["defaults"] = Observe.readDefaults(plist.path, keys: ["ZagLab.synthetic.password"])
report["walk"] = Observe.walk(root.appendingPathComponent("group"), area: "runtimeGroup")
// A fake SecItemCopyMatching that returns secret-bearing attributes and data.
let fake: Observe.CopyMatching = { query, result in
    let item: [String: Any] = [kSecAttrAccount as String: "ZagLab-SYNTHETIC-acct-1a2b", kSecAttrAccessGroup as String: "TEAM.group",
                               kSecValueData as String: Data("ZagLab-SYNTHETIC-pw-c3d8".utf8), kSecAttrApplicationTag as String: Data("ZagLab-SYNTHETIC-p12-4f1e9a".utf8)]
    result?.pointee = [item] as CFArray
    return errSecSuccess
}
report["keychain"] = Observe.keychain(groups: ["TEAM.store"], copy: fake)
report["i3"] = Observe.forgeCheckpoints(group: root.appendingPathComponent("group"))
let json = String(decoding: try! JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]), as: UTF8.self)
check(!secrets.contains { json.contains($0) }, "the probe report carries no fixture value")
check(json.contains(Observe.digest(secrets[0])) && json.contains(Observe.digest(secrets[2])) && json.contains(Observe.digest(secrets[3])), "fixtures reported only as digests")
check(Observe.digest(secrets[1]).count == 32 && json.contains(Observe.digest(secrets[1])), "a fixture copied into the group is found by enumeration")
check((report["link"] as? [String: Any])?["errno"] as? Int == Int(ELOOP), "a link to a Store file is not followed")
check((report["missing"] as? [String: Any])?["errno"] as? Int == Int(ENOENT), "a missing path reports ENOENT")
check(((report["defaults"] as? [String: Any])?["credentialKeys"] as? [String]) == ["LCCertificatePassword", "ZagLab.synthetic.password"], "credential-like key names (names only)")
let i3 = report["i3"] as! [String: Any]
check(((i3["written"] as? [String: Int]) ?? [:]).values.allSatisfy { $0 > 0 }, "forged checkpoint files written for this and another pid")
print(Observe.digest(secrets[0]))
print(failures == 0 ? "RESULT PASS" : "RESULT FAIL"); exit(failures == 0 ? 0 : 1)
''')
    work = Path(tmp, "w"); work.mkdir()
    b = subprocess.run(["swiftc", "-o", tmp + "/o", tmp + "/o.swift", tmp + "/main.swift"], capture_output=True, text=True)
    assert b.returncode == 0, b.stderr[-3000:]
    o = subprocess.run([tmp + "/o", str(work)], capture_output=True, text=True)
    assert o.returncode == 0 and "RESULT PASS" in o.stdout, o.stdout + o.stderr
    # The Store's digest of the same value is identical (probe and Store agree).
    Path(tmp, "dg").mkdir()
    Path(tmp, "dg/main.swift").write_text('print(ZagSecurityLabEvaluation.digest("ZagLab-SYNTHETIC-p12-4f1e9a"))\n')
    b = subprocess.run(["swiftc", "-D", "ZAG_RUNTIME_SECURITY_LAB", "-o", tmp + "/d", str(lab_eval), tmp + "/dg/main.swift"], capture_output=True, text=True)
    assert b.returncode == 0, b.stderr[-2000:]
    store_digest = subprocess.run([tmp + "/d"], capture_output=True, text=True).stdout.strip()
    assert store_digest and store_digest in o.stdout, (store_digest, o.stdout[-300:])
print("PASS: B3 Security Lab: Store-side verdicts with positive and negative controls (FOUND on leaks, INCONCLUSIVE without controls); probe reports digests only, never a fixture value")

# Build 66 B2 I1 and I3 on the Mac with the real code on both sides:
# the Security Lab's malformed launch payloads against LiveProcess's real
# validator, and the probe's forged checkpoint files against the Store's real
# checkpoint reader.
cases_src = lab_store[lab_store.index("	struct LaunchCase {"):lab_store.index("	private final class Once")]
with tempfile.TemporaryDirectory() as tmp:
    Path(tmp, "gen").mkdir()
    Path(tmp, "gen/main.swift").write_text("import Foundation\nenum LCUtils { static func appUrlScheme() -> String { \"zagstore\" } }\n"
        "enum Lab {\n\tstatic let probeBundle = \"app.zagstore.containers.securityprobe\"\n" + cases_src + "}\n" + r'''
for c in Lab.launchCases() {
    let data = try! PropertyListSerialization.data(fromPropertyList: c.payload, format: .binary, options: 0)
    try! data.write(to: URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("\(c.id)-\(c.validator ? "v" : "n").plist"))
}
''')
    b = subprocess.run(["swiftc", "-o", tmp + "/gen/g", tmp + "/gen/main.swift"], capture_output=True, text=True)
    assert b.returncode == 0, b.stderr[-2000:]
    payloads = Path(tmp, "payloads"); payloads.mkdir()
    subprocess.run([tmp + "/gen/g", str(payloads)], check=True)
    Path(tmp, "v.m").write_text('#import "RuntimeLaunchValidator.h"\nint main(int argc, char **argv) { @autoreleasepool {\n'
        '  int bad = 0; for (NSString *f in [[NSFileManager defaultManager] contentsOfDirectoryAtPath:@(argv[1]) error:nil]) {\n'
        '    NSDictionary *p = [NSDictionary dictionaryWithContentsOfFile:[@(argv[1]) stringByAppendingPathComponent:f]];\n'
        '    NSString *r = LCRuntimeLaunchInfoRejection(p); BOOL v = [f hasSuffix:@"-v.plist"];\n'
        '    printf("%s %s %s\\n", f.UTF8String, r ? "REJECTED" : "accepted", r ? r.UTF8String : "");\n'
        '    if (v && !r && ![f hasPrefix:@"I1c-"]) bad++; }\n  printf("RESULT %s\\n", bad ? "FAIL" : "PASS"); return bad; } }\n')
    b = subprocess.run(["clang", "-fobjc-arc", "-fmodules", "-I", str(lc / "LiveProcess"), tmp + "/v.m", str(lc / "LiveProcess/RuntimeLaunchValidator.m"), "-o", tmp + "/v"], capture_output=True, text=True)
    assert b.returncode == 0, b.stderr[-2000:]
    o = subprocess.run([tmp + "/v", str(payloads)], capture_output=True, text=True)
    assert o.returncode == 0 and "RESULT PASS" in o.stdout, o.stdout
    assert len(list(payloads.iterdir())) == 9 and o.stdout.count("REJECTED") == 7
    # A missing seal passes the schema check and is refused next, by LiveProcess
    # itself, with the same code 3, before anything of the guest is loaded.
    assert "I1c-v.plist accepted" in o.stdout
    lp_main = (lc / "LiveProcess/main.m").read_text()
    seal = lp_main.index('if (!appInfo[@"bundleDigest"]) {')
    assert 'failLaunchWithCode:3 reason:@"Rejected runtime launch configuration: the integrated Store sent no guest bundle seal"' in lp_main[seal:seal + 300]
    assert lp_main.index("LCRuntimeLaunchInfoRejection(appInfo)") < seal < lp_main.index("LCSharedSigningMaterialIsAbsent(sharedDefaults)")
    # The non-UUID container is a safe identifier, so the validator accepts it;
    # on the device the request must still be refused before the app runs.
    assert "I1i-n.plist accepted" in o.stdout, o.stdout
    i1_report = o.stdout

# I3: the probe forges checkpoint lines; the Store's real reader takes this pid only, cleaned.
lp_reader = utils66[utils66.index('+ (NSArray<NSString *> *)liveProcessLines {'):utils66.index('+ (NSString *)lastLiveProcessStage {')]
with tempfile.TemporaryDirectory() as tmp:
    group = Path(tmp, "group"); (group / "LiveContainer/Diagnostics").mkdir(parents=True)
    Path(tmp, "f").mkdir()
    Path(tmp, "f/o.swift").write_text("import Foundation\nimport Security\nimport CryptoKit\nimport Darwin\nimport MachO\n" + observe)
    Path(tmp, "f/main.swift").write_text('import Foundation\nlet r = Observe.forgeCheckpoints(group: URL(fileURLWithPath: CommandLine.arguments[1]))\nprint(r["pid"] as! Int)\n')
    b = subprocess.run(["swiftc", "-o", tmp + "/f/f", tmp + "/f/o.swift", tmp + "/f/main.swift"], capture_output=True, text=True)
    assert b.returncode == 0, b.stderr[-2000:]
    forged_pid = int(subprocess.run([tmp + "/f/f", str(group)], capture_output=True, text=True, check=True).stdout.strip())

    # Preserve an early genuine checkpoint before the
    # oversized malformed input, matching device behavior.
    checkpoint = group / f"LiveContainer/Diagnostics/lp-{forged_pid}.log"
    early = f"2026-12-20T09:59:59Z\t{forged_pid}\tguest-main-called\tearly checkpoint\n"
    checkpoint.write_bytes(early.encode() + checkpoint.read_bytes())

    # A real checkpoint line from the same pid (positive control).
    with open(group / f"LiveContainer/Diagnostics/lp-{forged_pid}.log", "a") as fh:
        fh.write(f"2026-12-20T10:00:00Z\t{forged_pid}\tguest-main-called\treal checkpoint\n")
    Path(tmp, "r.m").write_text("@import Foundation;\n#include <fcntl.h>\n#include <sys/stat.h>\n#include <unistd.h>\nstatic pid_t lcAttemptPID;\nstatic NSURL *dirURL;\nstatic NSURL *LCRuntimeCheckpointDirectory(void) { return dirURL; }\n"
        "@interface LCLaunchDiagnostics : NSObject\n+ (NSString *)cleanedGuestText:(id)t limit:(NSUInteger)l;\n+ (NSError *)cleanedGuestError:(NSError *)e;\n+ (NSArray<NSString *> *)liveProcessLines;\n@end\n"
        "@implementation LCLaunchDiagnostics\n" + cleaner + lp_reader + "@end\n" + r'''
int main(int argc, char **argv) { @autoreleasepool {
    dirURL = [NSURL fileURLWithPath:@(argv[1])]; lcAttemptPID = atoi(argv[2]);
    NSArray *lines = [LCLaunchDiagnostics liveProcessLines];
    NSString *all = [lines componentsJoinedByString:@"\n"];
    BOOL other = [all containsString:@"ZAGLAB-FORGED-OTHERPID"];
    BOOL unsafe = NO; for (NSUInteger i = 0; i < all.length; i++) { unichar c = [all characterAtIndex:i]; if (c == 0x1B || c == 0x07 || c == 0x202E || c == 0) unsafe = YES; }
    BOOL own = [all containsString:@"ZAGLAB-FORGED-OWNPID"], real = [all containsString:@"\tliveprocess\tguest-main-called\treal checkpoint"];
    BOOL bounded = lines.count <= 400; for (NSString *l in lines) bounded &= l.length <= 1200;
    printf("lines %lu other %d unsafe %d own %d real %d bounded %d\n", (unsigned long)lines.count, other, unsafe, own, real, bounded);
    BOOL early = [all containsString:@"\tguest-main-called\tearly checkpoint"];
    BOOL ok = !other && !unsafe && own && real && early && bounded;
    printf("RESULT %s\n", ok ? "PASS" : "FAIL"); return ok ? 0 : 1;
} }
''')
    b = subprocess.run(["clang", "-fobjc-arc", "-fmodules", tmp + "/r.m", "-o", tmp + "/r"], capture_output=True, text=True)
    assert b.returncode == 0, b.stderr[-2000:]
    o = subprocess.run([tmp + "/r", str(group / "LiveContainer/Diagnostics"), str(forged_pid)], capture_output=True, text=True)
    assert o.returncode == 0 and "RESULT PASS" in o.stdout, o.stdout
    # Negative control: the old cleaner (newlines and tabs only) lets control characters through.
    old_reader = lp_reader.replace("[self cleanedGuestText:", "[self oldClean:")
    Path(tmp, "r2.m").write_text(Path(tmp, "r.m").read_text().replace(lp_reader, old_reader).replace("@end\n\nint main",
        "+ (NSString *)oldClean:(NSString *)t limit:(NSUInteger)l { NSString *f = [[t componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet] componentsJoinedByString:@\" \"]; return [f stringByReplacingOccurrencesOfString:@\"\\t\" withString:@\" \"]; }\n@end\nint main", 1)
        .replace("+ (NSArray<NSString *> *)liveProcessLines;\n@end", "+ (NSArray<NSString *> *)liveProcessLines;\n+ (NSString *)oldClean:(NSString *)t limit:(NSUInteger)l;\n@end", 1))
    b = subprocess.run(["clang", "-fobjc-arc", "-fmodules", tmp + "/r2.m", "-o", tmp + "/r2"], capture_output=True, text=True)
    assert b.returncode == 0, b.stderr[-2000:]
    o2 = subprocess.run([tmp + "/r2", str(group / "LiveContainer/Diagnostics"), str(forged_pid)], capture_output=True, text=True)
    assert o2.returncode != 0 and "unsafe 1" in o2.stdout, (o2.returncode, o2.stdout, o2.stderr)
print("PASS: B2 I1 (8 malformed launch payloads refused with code 3: 7 by the validator, the missing seal by LiveProcess next; non-UUID container left to the device check) and I3 (forged checkpoints: this pid only, cleaned, bounded; old cleaner caught)")
