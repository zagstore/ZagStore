#if canImport(ZagAppleAuth) && ZAG_ZSIGN_STRICT
import CryptoKit
import CoreFoundation
import Foundation
import Security
import UIKit
import ZsignSwift
#if canImport(LiveContainerSwiftUI)
import LiveContainerSwiftUI
#endif

/// Public-only diagnostics for the embedded host/LiveProcess signing preflight.
/// The report contains no account identifiers, device lists, key slots,
/// Keychain values, or private-key material.
struct ZagContainerRuntimeValidationError: LocalizedError {
	let report: String
	let firstFailure: String
	let failedChecks: [String]
	let recovery: String
	var errorDescription: String? {
		"Containers signing validation failed at \(firstFailure) (\(failedChecks.count) failed checks: \(failedChecks.joined(separator: ", "))). \(recovery)"
	}
}

private struct ZagContainerRuntimeAudit {
	private(set) var rows = ["Zag Containers embedded signing audit (public certificate and entitlement metadata only)"]
	private(set) var failures: [String] = []

	mutating func check(_ name: String, _ passed: Bool, _ detail: String = "") {
		rows.append("\(passed ? "PASS" : "FAIL") \(name)\(detail.isEmpty ? "" : ": \(detail)")")
		if !passed { failures.append(name) }
	}
	mutating func require(_ name: String, _ passed: Bool, _ detail: String = "") {
		check(name, passed, detail)
	}

	mutating func note(_ name: String, _ detail: String) { rows.append("INFO \(name): \(detail)") }
	mutating func skip(_ name: String, because reason: String) { rows.append("SKIP \(name): \(reason)") }
	var report: String { rows.joined(separator: "\n") }
	var error: ZagContainerRuntimeValidationError? {
		guard let firstFailure = failures.first else { return nil }
		let recovery: String
		switch firstFailure {
        case let name where name.contains("development_signing"):
            recovery = "Zag Containers is unavailable with this signing configuration. Ordinary app signing remains available."
		case let name where name.contains("native_identity"):
			recovery = "Use the existing matching signing identity. A native Apple ID key must remain in Zag Store’s Keychain."
        case "host.credentials.main_profile_ready":
            recovery = rows.first(where: { $0.hasPrefix("FAIL host.credentials.main_profile_ready: ") })?
                .replacingOccurrences(of: "FAIL host.credentials.main_profile_ready: ", with: "")
                ?? "Credential readiness could not be verified. Guest execution remains locked."
		case let name where name.contains("profile"):
			recovery = "The installed runtime components do not have compatible authorised signing profiles. Ordinary app signing remains available."
		case let name where name.contains("bundle_identifier") || name.contains("bundle.present"):
			recovery = "The installed Store and LiveProcess identities do not match. Keep the existing installation and data."
		default:
			recovery = "The installed Store and LiveProcess must have matching authorised identities and isolated access groups. Keep the existing installation and signing identity."
		}
		return ZagContainerRuntimeValidationError(report: report, firstFailure: firstFailure, failedChecks: failures, recovery: recovery)
	}
}

/// The host is a normal native install. Guests only borrow its validated
/// signing context in Store memory and never enter the provisioning queue.
struct ZagContainerAppleID: @unchecked Sendable {
	private let profile: Data
	private let certificate: Data
	private let key: SecKey
	private let expires: Date
	private let team: String

	enum Recovery: String, LocalizedError {
		case host = "Import the signed test host IPA and choose Set Up Containers with Apple ID. Keep the installed host and its data."
		case refresh = "Refresh Zag Containers in Signed Apps with the original test Apple ID. Leave the host installed."
		case identity = "Restore the host’s Apple ID signing key or re-sign the host with a compatible identity. Keep the same host bundle ID."
		case select = "Select the original test certificate with the Containers profile in Settings, then repeat Set Up Containers with Apple ID. Do not revoke it."
		case listing = "Apple did not confirm the original test certificate for this team. Keep the host installed and check the signed-in Apple ID."
		case conflict = "The existing signing identity or pending request could not be linked safely. Keep your certificate and review Apple ID signing in Settings."
		case pairing = "Connect the paired device and check Zag VPN, then retry."
		var errorDescription: String? { rawValue }
	}

	/// Adopt the original dev signer once. The native account identity takes
	/// precedence, including on every later guest install and refresh.
	@MainActor static func offerExistingSigner(_ signer: Data, scope: ZagSigningScope,
		portal: ZagNativeDeveloperPortal, token: ZagPersistedDeveloperToken, device: ZagPairedDeviceIdentity,
		checkpoint: () throws -> Void) async throws {
		let store = ZagNativeAccountInstall.secrets
		guard scope.teamID == ZagContainerDevelopment.team,
			  Bundle.main.bundleIdentifier == ZagContainerDevelopment.store,
			  scope.accountID == token.nativeAccountID else { throw Recovery.identity }
		guard try store.load(.signingPrivateKey, account: scope.accountID, team: scope.teamID) == nil else { return }
		let pending = try store.load(.pendingSigningKey, account: scope.accountID, team: scope.teamID)
			.map { try JSONDecoder().decode(ZagPendingSigningKey.self, from: $0) }
		if pending?.submissionUnconfirmed == true || pending?.certificate != nil { return }
		// An account without an existing import can still provision normally.
		// A confirmed 7460 refusal must not trigger another CSR on retry.
		guard let pair = ZagCertificateSelection.activeCertificate(),
			  let provision = Storage.shared.getFile(.provision, from: pair),
			  let bytes = try? Data(contentsOf: provision),
			  (try? ZagContainerDevelopment.requireGuestSigners([signer], in: bytes)) != nil,
			  let archive = Storage.shared.getFile(.certificate, from: pair) else {
			if pending?.preserveAfterConflict == true { throw Recovery.select }
			return
		}
		let inventory = try await portal.certificateInventory(team: scope.teamID)
		guard inventory.team == scope.teamID,
			  inventory.certificates.contains(where: { $0.data == signer && $0.expiresAt > Date() }),
			  let presenter = UIApplication.topViewController() else { throw Recovery.listing }
		try checkpoint()
		let approved = await withCheckedContinuation { continuation in
			let alert = UIAlertController(title: "Reuse Test Signing Identity?",
				message: "Link the selected Containers signing key to this Apple ID for team \(scope.teamID). It stays in Zag Store’s Keychain for signing and refresh. The original import stays in place.",
				preferredStyle: .alert)
			alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in continuation.resume(returning: false) })
			alert.addAction(UIAlertAction(title: "Reuse Identity", style: .default) { _ in continuation.resume(returning: true) })
			presenter.present(alert, animated: true)
		}
		guard approved else { throw ZagInstallCancelled() }
		try checkpoint()
		guard ZagNativeAppleIDs.shared.connectedToken(scope.accountID) == token,
			  ZagRPPairingCore.shared.pairedIdentity == device,
			  ZagCertificateSelection.activeCertificate() == pair,
			  let data = try? Data(contentsOf: archive),
			  case .success(let identity) = ZagImportedSigningIdentity.importIdentity(pkcs12: data, password: pair.password ?? "")
		else { throw Recovery.select }
		var certificate: SecCertificate?
		var key: SecKey?
		guard SecIdentityCopyCertificate(identity, &certificate) == errSecSuccess, let certificate,
			  SecCertificateCopyData(certificate) as Data == signer,
			  SecIdentityCopyPrivateKey(identity, &key) == errSecSuccess, let key,
			  case .matches(let serial, let expiry) = ZagKeychainSigningKeyFactory.verify(certificate: signer, key: key),
			  expiry > Date() else { throw Recovery.select }
		do {
			let keys = ZagKeychainSigningKeys(namespace: ZagNativeAccountInstall.namespace)
			try ZagSigningIdentityHandoffImport.commit(certificate: signer, serial: serial, expires: expiry,
				scope: scope, store: store, inventory: inventory) { slot in
					try keys.storeVerifiedKey(key, certificate: signer, account: scope.accountID, team: scope.teamID, slot: slot)
				}
		} catch { throw Recovery.conflict }
		ZagSigningDiagnostics.record("Containers: existing test signer linked to Apple ID")
	}

	@MainActor static func prepare() async throws -> Self {
		let host = ZagContainerDevelopment.host
		guard Bundle.main.bundleIdentifier == ZagContainerDevelopment.store,
			  let entry = ZagNativeAppInventory.entry(bundleIdentifier: host), entry.pendingInstall == nil,
			  let owner = entry.installation.record.owner, owner.scope.teamID == ZagContainerDevelopment.team,
			  let evidence = entry.installation.executableIdentity, let signers = evidence.containerGuestSigners,
			  entry.installation.profiles.count == 1, let component = entry.installation.profiles.first,
			  component.bundleIdentifier == host, component.uuid == owner.profileUUID,
			  entry.installation.record.expiryVerified == true else { throw Recovery.host }
		guard entry.installation.record.expiresAt > Date() else { throw Recovery.refresh }
		let fingerprint = Insecure.SHA1.hash(data: evidence.certificate).map { String(format: "%02x", $0) }.joined()
		guard ZagContainerHandoff.isHostInstalled,
			  let hello = await ZagContainerHandoff.requestIdentity(), hello.bundleIdentifier == host,
			  hello.teamIdentifier == owner.scope.teamID, hello.certificates.contains(fingerprint)
		else { throw Recovery.refresh }

		// Profile-only renewal leaves the old embedded expiry in hello. Use
		// the actual installed profile and the verified receipt for validity.
		return try await ZagNativeAccountInstall.withExclusiveOperation {
			let pairing = ZagRPPairingCore.shared
			guard pairing.hasSavedPairing else { throw Recovery.pairing }
			let (device, apps) = try await pairing.signingDeviceInventory()
			guard let app = apps[host], app.version == evidence.version, app.build == evidence.build,
				  let info = ZagCertificateInspection(der: evidence.certificate),
				  info.organizationalUnit == owner.scope.teamID, info.serialNumber == owner.certificateSerial,
				  info.commonName == app.signerIdentity, info.expiresAt > Date() else { throw Recovery.identity }
			let profiles = try await ZagRPPairingFreeAccountInstaller.readProfiles().get()
			guard let bytes = profiles.first(where: { (try? ZagIssuedProfile(profileData: $0))?.uuid == component.uuid }),
				  let profile = try? ZagProfileOnlyRenewal.validate(bytes, component: component,
					team: owner.scope.teamID, certificate: evidence.certificate, udid: device.udid),
				  profile.uuid == component.uuid, profile.expiresAt == component.expiresAt,
				  pairing.pairedIdentity == device, ZagNativeAppInventory.entry(bundleIdentifier: host) == entry
			else { throw Recovery.refresh }
			try ZagContainerDevelopment.requireGuestSigners(signers, in: bytes)
			let scope = owner.scope
			let keys = ZagKeychainSigningKeys(namespace: ZagNativeAccountInstall.namespace)
			guard let data = try ZagNativeAccountInstall.secrets.load(.signingPrivateKey, account: scope.accountID, team: scope.teamID),
				  let identity = try? JSONDecoder().decode(ZagSigningIdentity.self, from: data),
				  identity.keyIsInKeychain, identity.certificate == evidence.certificate,
				  let key = try keys.key(account: scope.accountID, team: scope.teamID, slot: identity.keySlot),
				  case .matches = ZagKeychainSigningKeyFactory.verify(certificate: identity.certificate, key: key)
			else { throw Recovery.identity }
			return Self(profile: bytes, certificate: identity.certificate, key: key, expires: min(profile.expiresAt, info.expiresAt), team: ZagContainerDevelopment.team)
		}
	}

	/// Uses the installed Store's own verified signing context for the embedded
	/// Runner. The native private key remains in Zag Store's Keychain; only the
	/// signed, sealed guest package is handed to LiveProcess.
	/// Validates every component using only public signatures, Apple-verified profiles,
	/// signed entitlements, and the existing non-extractable native signing key.
    @MainActor static func prepareEmbeddedRuntime() async throws -> Self {
        var audit = ZagContainerRuntimeAudit()
        let verified = try verifyEmbeddedRuntime(audit: &audit)
        let signer = verified.signer
        let signerSHA256 = Self.sha256(signer)
        let expectedTeam = verified.team
		let activeAccountID = try? ZagNativeAppleIDs.shared.catalog().activeID
		let activeIdentities = ZagNativeAccountInstall.localCertificates().filter {
			$0.scope.teamID == expectedTeam && activeAccountID == $0.scope.accountID
		}
		let identityFingerprints = activeIdentities.map(\.sha256Fingerprint)
		let scope = ZagNativeAccountInstall.runningSigningScope(signer: signer, team: expectedTeam)
		let activeMatches = activeIdentities.filter { $0.sha256Fingerprint == signerSHA256 }.count
		let activeIdentityReason: String
		if activeIdentities.isEmpty {
			activeIdentityReason = "no persisted signing identity for the selected Apple ID/team; Apple ID sign-in does not transfer the installer’s private key"
		} else if activeMatches == 0 {
			activeIdentityReason = "the selected Apple ID has a different persisted certificate"
		} else if activeMatches > 1 {
			activeIdentityReason = "multiple matching identity records exist for the selected Apple ID/team"
		} else {
			activeIdentityReason = "one persisted certificate matches the installed host"
		}
		audit.note("native_identity.public_certificate_SHA256",
			identityFingerprints.isEmpty ? "unavailable for active account/team" : identityFingerprints.joined(separator: ", "))
		audit.require("native_identity.active_certificate_matches_host", activeMatches == 1,
			"\(activeIdentityReason); host SHA-256 \(signerSHA256); active identity SHA-256 \(identityFingerprints.isEmpty ? "unavailable" : identityFingerprints.joined(separator: ", "))")
		let matchingScopes = ZagNativeAccountInstall.persistedSigningScopes(signer: signer, team: expectedTeam)
		let scopeReason = matchingScopes.isEmpty ? "no persisted identity has the host certificate"
			: matchingScopes.count == 1 ? "one persisted signing scope matches the host certificate"
			: "\(matchingScopes.count) persisted scopes match; the selected account must disambiguate them"
		audit.require("native_identity.unique_persisted_signing_scope", scope != nil,
			"\(scopeReason); host SHA-256 \(signerSHA256)")
		guard let scope else { throw audit.error ?? Recovery.identity }

		let keys = ZagKeychainSigningKeys(namespace: ZagNativeAccountInstall.namespace)
		let identityData: Data?
		do { identityData = try ZagNativeAccountInstall.secrets.load(.signingPrivateKey, account: scope.accountID, team: expectedTeam) }
		catch {
			audit.require("native_identity.metadata_read", false, "secure signing metadata is unavailable")
			throw audit.error ?? Recovery.identity
		}
		guard let identityData, let identity = try? JSONDecoder().decode(ZagSigningIdentity.self, from: identityData) else {
			audit.require("native_identity.metadata_decode", false, "stored public identity metadata is missing or malformed")
			throw audit.error ?? Recovery.identity
		}
		let identityFingerprint = Self.sha256(identity.certificate)
		audit.note("native_identity.stored_certificate_SHA256", identityFingerprint)
		audit.require("native_identity.certificate_equals_host", identity.certificate == signer,
			"identity SHA-256 \(identityFingerprint); host SHA-256 \(signerSHA256)")
		audit.require("native_identity.private_key_nonextractable", identity.keyIsInKeychain,
			identity.keyIsInKeychain ? "Keychain key reference only" : "embedded runtime rejects stored key bytes")
		let key: SecKey?
		do { key = try keys.key(account: scope.accountID, team: expectedTeam, slot: identity.keySlot) }
		catch {
			audit.require("native_identity.keychain_key_read", false, "Keychain key lookup failed")
			throw audit.error ?? Recovery.identity
		}
		audit.require("native_identity.keychain_key_available", key != nil,
			key == nil ? "non-extractable Keychain key could not be resolved" : "non-extractable Keychain key reference is available")
		guard let key else { throw audit.error ?? Recovery.identity }
		let keyMatches: Bool
		if case .matches = ZagKeychainSigningKeyFactory.verify(certificate: signer, key: key) { keyMatches = true }
		else { keyMatches = false }
		audit.require("native_identity.public_key_matches_certificate", keyMatches,
			keyMatches ? "public key matches certificate (Security framework)" : "public key does not match certificate")

		if let error = audit.error { throw error }

		// runtimeProfile is already Apple-CMS verified above. Avoid a duplicate unverified profile parse.
		return Self(profile: verified.profile, certificate: identity.certificate, key: key,
			expires: verified.expires, team: expectedTeam)
	}

	@MainActor private static func verifyEmbeddedRuntime(audit: inout ZagContainerRuntimeAudit) throws -> VerifiedRuntime {
		let hostID = Bundle.main.bundleIdentifier
		audit.require("embedded.LiveProcess.present", ZagContainerHandoff.hasEmbeddedRuntime)
		audit.require("host.bundle_identifier.present", hostID != nil, hostID ?? "unavailable")
		guard let hostID else { throw audit.error ?? Recovery.identity }

		let hostExecutable = Bundle.main.executableURL
		audit.require("host.executable.present", hostExecutable != nil)
		guard let hostExecutable else { throw audit.error ?? Recovery.identity }
		let hostBytes = try? Data(contentsOf: hostExecutable, options: .mappedIfSafe)
		audit.require("host.executable.readable", hostBytes != nil)
		guard let hostBytes else { throw audit.error ?? Recovery.identity }
		let signers = ZagCodeSignatureInspection.signerCertificates(in: hostBytes) ?? []
		audit.require("host.executable.signature.present", !signers.isEmpty, signers.isEmpty ? "no verifiable CMS signer certificate" : "\(signers.count) signed Mach-O slice(s) contain a verifiable CMS signer")
		guard let signer = signers.first else { throw audit.error ?? Recovery.identity }
		let signerSHA256 = Self.sha256(signer)
		audit.require("host.executable.signers.unique", signers.allSatisfy { $0 == signer },
			"SHA-256 \(signers.map(Self.sha256).joined(separator: ", "))")
		guard let signerInfo = ZagCertificateInspection(der: signer) else {
			audit.require("host.certificate.parseable", false, "embedded signer certificate is not valid X.509")
			throw audit.error ?? Recovery.identity
		}
		guard let expectedTeam = signerInfo.organizationalUnit, ZagDeveloperTeam.isValidIdentifier(expectedTeam) else {
            audit.require("host.certificate.team", false, "missing or invalid signer team")
            throw audit.error ?? Recovery.identity
        }
        audit.require("host.certificate.team", true, expectedTeam)
		audit.require("host.certificate.unexpired", signerInfo.expiresAt > Date(),
			"expiry \(signerInfo.expiresAt.formatted(.iso8601))")

		let hostProfileData = try? Data(contentsOf: Bundle.main.bundleURL.appendingPathComponent("embedded.mobileprovision"))
		audit.require("host.profile.present", hostProfileData != nil)
		guard let hostProfileData else { throw audit.error ?? Recovery.identity }
		let hostProfile = ZagMobileProvision.parseAppleVerified(hostProfileData)
		audit.require("host.profile.apple_cms_valid", hostProfile != nil,
			hostProfile == nil ? "profile CMS did not verify to Apple's pinned root" : "profile CMS verified to Apple's pinned root")
		guard let hostProfile else { throw audit.error ?? Recovery.identity }
		let hostAppID = "\(expectedTeam).\(hostID)"
		audit.require("host.profile.team", hostProfile.teamIdentifier == expectedTeam,
			"observed \(hostProfile.teamIdentifier); expected \(expectedTeam)")
		audit.require("host.profile.application_identifier", hostProfile.applicationIdentifier == hostAppID,
			"observed \(hostProfile.applicationIdentifier); expected \(hostAppID)")
		audit.require("host.profile.unexpired", hostProfile.expiresAt > Date(),
			"expiry \(hostProfile.expiresAt.formatted(.iso8601))")
		let hostProfileFingerprints = hostProfile.developerCertificates.map(Self.sha256)
		audit.require("host.profile.authorizes_executable_certificate", hostProfile.developerCertificates.contains(signer),
			"executable SHA-256 \(signerSHA256); profile SHA-256 \(hostProfileFingerprints.joined(separator: ", "))")
		let hostGroups = Self.appGroups(hostProfile)
		audit.require("host.profile.app_groups", hostGroups != nil,
			hostGroups?.sorted().joined(separator: ", ") ?? "missing or malformed")
		let validatedHostGroups = hostGroups ?? []

		let runtime = Bundle.main.builtInPlugInsURL.flatMap { Bundle(url: $0.appendingPathComponent("LiveProcess.appex")) }
		audit.require("LiveProcess.bundle.present", runtime != nil)
		guard let runtime else { throw audit.error ?? Recovery.identity }
		let runtimeID = hostID + ".LiveProcess"
		audit.require("LiveProcess.bundle_identifier", runtime.bundleIdentifier == runtimeID,
			"observed \(runtime.bundleIdentifier ?? "unavailable"); expected \(runtimeID)")
		let runtimeExecutable = runtime.executableURL
		audit.require("LiveProcess.executable.present", runtimeExecutable != nil)
		guard let runtimeExecutable else { throw audit.error ?? Recovery.identity }
		let runtimeBytes = try? Data(contentsOf: runtimeExecutable, options: .mappedIfSafe)
		audit.require("LiveProcess.executable.readable", runtimeBytes != nil)
		guard let runtimeBytes else { throw audit.error ?? Recovery.identity }
		let runtimeSigners = ZagCodeSignatureInspection.signerCertificates(in: runtimeBytes) ?? []
		audit.require("LiveProcess.executable.signature.present", !runtimeSigners.isEmpty, runtimeSigners.isEmpty ? "no verifiable CMS signer certificate" : "\(runtimeSigners.count) signed Mach-O slice(s) contain a verifiable CMS signer")
		audit.require("LiveProcess.executable.matches_host_certificate", !runtimeSigners.isEmpty && runtimeSigners.allSatisfy { $0 == signer },
			"LiveProcess SHA-256 \(runtimeSigners.map(Self.sha256).joined(separator: ", ")); host SHA-256 \(signerSHA256)")

		let runtimeProfileData = try? Data(contentsOf: runtime.bundleURL.appendingPathComponent("embedded.mobileprovision"))
		audit.require("LiveProcess.profile.present", runtimeProfileData != nil)
		guard let runtimeProfileData else { throw audit.error ?? Recovery.identity }
		let runtimeProfile = ZagMobileProvision.parseAppleVerified(runtimeProfileData)
		audit.require("LiveProcess.profile.apple_cms_valid", runtimeProfile != nil,
			runtimeProfile == nil ? "profile CMS did not verify to Apple's pinned root" : "profile CMS verified to Apple's pinned root")
		guard let runtimeProfile else { throw audit.error ?? Recovery.identity }
		let runtimeAppID = "\(expectedTeam).\(runtimeID)"
        let reuseMainProfile = Bundle.main.infoDictionary?["ZagMainProfileReuse"] as? Bool == true
        let authorizedRuntimeAppID = reuseMainProfile ? hostAppID : runtimeAppID
        audit.require("LiveProcess.profile.reuse_matches_host", !reuseMainProfile || runtimeProfileData == hostProfileData)

		audit.require("LiveProcess.profile.team", runtimeProfile.teamIdentifier == expectedTeam,
			"observed \(runtimeProfile.teamIdentifier); expected \(expectedTeam)")
		audit.require("LiveProcess.profile.application_identifier", runtimeProfile.applicationIdentifier == authorizedRuntimeAppID,
			"observed \(runtimeProfile.applicationIdentifier); expected \(authorizedRuntimeAppID)")
		audit.require("LiveProcess.profile.unexpired", runtimeProfile.expiresAt > Date(),
			"expiry \(runtimeProfile.expiresAt.formatted(.iso8601))")
		let runtimeProfileFingerprints = runtimeProfile.developerCertificates.map(Self.sha256)
		audit.require("LiveProcess.profile.authorizes_executable_certificate", runtimeProfile.developerCertificates.contains(signer),
			"executable SHA-256 \(signerSHA256); profile SHA-256 \(runtimeProfileFingerprints.joined(separator: ", "))")
		let runtimeGroups = Self.appGroups(runtimeProfile)
		audit.require("LiveProcess.profile.app_groups", runtimeGroups != nil,
			runtimeGroups?.sorted().joined(separator: ", ") ?? "missing or malformed")
		let validatedRuntimeGroups = runtimeGroups ?? []
		audit.require("app_groups.exact_and_shared", !validatedHostGroups.intersection(validatedRuntimeGroups).isEmpty,
			"host \(validatedHostGroups.sorted().joined(separator: ", ")); LiveProcess \(validatedRuntimeGroups.sorted().joined(separator: ", "))")

		let hostEntitlements: [String: Any]
		do { hostEntitlements = try ZagMachOSignatureInspector.entitlements(at: hostExecutable) }
		catch {
			audit.require("host.signed_entitlements.readable", false, "signed Mach-O entitlements are unreadable")
			throw audit.error ?? Recovery.identity
		}
		let runtimeEntitlements: [String: Any]
		do { runtimeEntitlements = try ZagMachOSignatureInspector.entitlements(at: runtimeExecutable) }
		catch {
			audit.require("LiveProcess.signed_entitlements.readable", false, "signed Mach-O entitlements are unreadable")
			throw audit.error ?? Recovery.identity
		}
        audit.require("host.development_signing", hostProfile.entitlements[ZagFreeAccountEntitlements.getTaskAllowKey] == .bool(true) && Self.developmentSigningEnabled(hostEntitlements))
        audit.require("LiveProcess.development_signing", runtimeProfile.entitlements[ZagFreeAccountEntitlements.getTaskAllowKey] == .bool(true) && Self.developmentSigningEnabled(runtimeEntitlements))
        if let error = audit.error { throw error }
		audit.require("host.signed_entitlements.within_profile", Self.entitlementsAreAllowed(hostEntitlements, by: hostProfile),
			"all explicit signed entitlements must be authorized by the Apple-verified profile")
		audit.require("LiveProcess.signed_entitlements.within_profile", Self.entitlementsAreAllowed(runtimeEntitlements, by: runtimeProfile),
			"all explicit signed entitlements must be authorized by the Apple-verified profile")
		let hostSignedGroups = Self.stringArray(ZagFreeAccountEntitlements.appGroupsKey, in: hostEntitlements) ?? []
		let runtimeSignedGroups = Self.stringArray(ZagFreeAccountEntitlements.appGroupsKey, in: runtimeEntitlements) ?? []
        // A profile is a capability ceiling and may list additional groups.
        // Adopt exactly one common effective signed group; never guess.
        let expectedRuntimeGroup = hostSignedGroups.count == 1 ? hostSignedGroups.first : nil
        audit.require("app_groups.valid_identifier", expectedRuntimeGroup.map {
            $0.hasPrefix("group.") && $0.count > 6 && !$0.contains("*")
        } ?? false)
        audit.require("host.profile.authorizes_runtime_group", expectedRuntimeGroup.map { validatedHostGroups.contains($0) } ?? false)
        audit.require("LiveProcess.profile.authorizes_runtime_group", expectedRuntimeGroup.map { validatedRuntimeGroups.contains($0) } ?? false)
		audit.require("host.signed_entitlements.runtime_group", expectedRuntimeGroup.map { hostSignedGroups == [$0] } ?? false,
			"expected exactly \(expectedRuntimeGroup ?? "unavailable"); observed \(hostSignedGroups.sorted().joined(separator: ", "))")
		audit.require("LiveProcess.signed_entitlements.runtime_group", expectedRuntimeGroup.map { runtimeSignedGroups == [$0] } ?? false,
			"expected exactly \(expectedRuntimeGroup ?? "unavailable"); observed \(runtimeSignedGroups.sorted().joined(separator: ", "))")
		let hostSignedAppID = hostEntitlements["application-identifier"] as? String
		audit.require("host.signed_entitlements.application_identifier", hostSignedAppID == hostAppID,
			"observed \(hostSignedAppID ?? "missing or malformed"); expected \(hostAppID)")
		let runtimeSignedAppID = runtimeEntitlements["application-identifier"] as? String
		audit.require("LiveProcess.signed_entitlements.application_identifier", runtimeSignedAppID == authorizedRuntimeAppID,
			"observed \(runtimeSignedAppID ?? "missing or malformed"); expected \(authorizedRuntimeAppID)")
		audit.require("host.signed_entitlements.team", hostEntitlements["com.apple.developer.team-identifier"] as? String == expectedTeam,
			"observed \(hostEntitlements["com.apple.developer.team-identifier"] as? String ?? "missing or malformed"); expected \(expectedTeam)")
		audit.require("LiveProcess.signed_entitlements.team", runtimeEntitlements["com.apple.developer.team-identifier"] as? String == expectedTeam,
			"observed \(runtimeEntitlements["com.apple.developer.team-identifier"] as? String ?? "missing or malformed"); expected \(expectedTeam)")
		let hostKeychainGroups = Self.stringArray("keychain-access-groups", in: hostEntitlements)
		let runtimeKeychainGroups = Self.stringArray("keychain-access-groups", in: runtimeEntitlements)
		audit.require("host.signed_keychain_access_groups.readable", hostKeychainGroups != nil)
		audit.require("host.signed_keychain_access_groups.include_host_default",
			reuseMainProfile ? hostKeychainGroups == [hostAppID + ".ZagCredentialVault"] :
            (hostKeychainGroups ?? []).contains { ZagEntitlementCompatibility.matches(hostAppID, $0) },
			"expected host App ID group \(hostAppID)")
		audit.require("LiveProcess.signed_keychain_access_groups.readable", runtimeKeychainGroups?.isEmpty == false,
			"a separately signed runtime must have an explicit Keychain group (private-key bytes remain outside this process)")
		audit.note("host.signed_keychain_access_groups", hostKeychainGroups?.sorted().joined(separator: ", ") ?? "malformed")
		audit.note("LiveProcess.signed_keychain_access_groups", runtimeKeychainGroups?.sorted().joined(separator: ", ") ?? "malformed")
		// Do not admit a wildcard or a second app's access group in either binary.
        audit.require("host.signed_keychain_access_groups.private",
            reuseMainProfile ? hostKeychainGroups == [hostAppID + ".ZagCredentialVault"] :
            (hostKeychainGroups ?? []).allSatisfy { $0 == hostAppID || $0 == "com.apple.token" })
        audit.require("LiveProcess.signed_keychain_access_groups.private", reuseMainProfile ? runtimeKeychainGroups == [hostAppID + ".ZagRuntimeProbe"] : runtimeKeychainGroups == [runtimeAppID])
        audit.require("app_groups.container_available", expectedRuntimeGroup.map {
            FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) != nil
        } ?? false)
        let hostDefaultKeychainGroup = reuseMainProfile ? hostAppID + ".ZagCredentialVault" : hostAppID
        audit.require("LiveProcess.effective_groups.exclude_vault",
            !((runtimeKeychainGroups ?? []) + [runtimeSignedAppID ?? ""] + runtimeSignedGroups).contains(hostDefaultKeychainGroup))
		let runtimeProfileKeychainGroups = Self.stringArray(ZagFreeAccountEntitlements.keychainGroupsKey, in: runtimeProfile)
		audit.require("LiveProcess.keychain_groups.isolated_from_host",
			runtimeKeychainGroups != nil && runtimeProfileKeychainGroups != nil
				&& ZagEntitlementCompatibility.keychainGroupsAreIsolated(
					signedGroups: runtimeKeychainGroups ?? [], profileGroups: runtimeProfileKeychainGroups ?? [],
					protectedGroup: hostDefaultKeychainGroup),
			"profile permits \(runtimeProfileKeychainGroups?.sorted().joined(separator: ", ") ?? "missing or malformed"); signed LiveProcess groups \(runtimeKeychainGroups?.sorted().joined(separator: ", ") ?? "missing or malformed"); protected host group \(hostDefaultKeychainGroup)")

#if canImport(LiveContainerSwiftUI)
        let mainProfileReady = !reuseMainProfile || ZagRuntimeSharedStorage.mainProfileCredentialBoundaryReady()
        audit.require("host.credentials.main_profile_ready", mainProfileReady,
            mainProfileReady ? "" : ZagRuntimeSharedStorage.mainProfileCredentialBoundaryDiagnostic() + " Guest execution remains locked. Existing credentials have not been removed.")
#else
        audit.require("host.credentials.main_profile_ready", !reuseMainProfile)
#endif
        if let error = audit.error { throw error }
        return VerifiedRuntime(profile: hostProfileData, signer: signer, team: expectedTeam,
            expires: min(min(hostProfile.expiresAt, signerInfo.expiresAt), runtimeProfile.expiresAt))
    }

    private struct VerifiedRuntime {
        let profile: Data
        let signer: Data
        let team: String
        let expires: Date
    }

    /// Imported certificate path uses the same public, cryptographic boundary
    /// checks, without requiring an Apple ID or enrolling a native signing key.
    @MainActor static func verifyImportedRuntime(certificate: Data, profile: Data) throws {
        var audit = ZagContainerRuntimeAudit()
        let runtime = try verifyEmbeddedRuntime(audit: &audit)
        guard let supplied = ZagMobileProvision.parseAppleVerified(profile),
              supplied.expiresAt > Date(), supplied.teamIdentifier == runtime.team,
              supplied.developerCertificates.contains(certificate),
              certificate == runtime.signer else { throw Recovery.identity }
    }

	private static func sha256(_ certificate: Data) -> String {
		SHA256.hash(data: certificate).map { String(format: "%02X", $0) }.joined(separator: ":")
	}

	private static func stringArray(_ key: String, in dictionary: [String: Any]) -> [String]? {
		guard let raw = dictionary[key] else { return [] }
		guard let values = raw as? [String], values.allSatisfy({ !$0.isEmpty }) else { return nil }
		return Array(Set(values))
	}

	private static func developmentSigningEnabled(_ entitlements: [String: Any]) -> Bool {
        guard let flag = entitlements["get-task-allow"] as? NSNumber,
              CFGetTypeID(flag) == CFBooleanGetTypeID() else { return false }
        return flag.boolValue
    }

    private static func entitlementsAreAllowed(_ entitlements: [String: Any], by profile: ZagProfileContents) -> Bool {
		let allowed = profile.entitlements.compactMapValues { value -> Any? in
			switch value {
			case .bool(let value): return value
			case .string(let value): return value
			case .array(let values):
				let converted = values.compactMap { item -> Any? in
					switch item {
					case .bool(let bool): return bool
					case .string(let string): return string
					case .array, .other: return nil
					}
				}
				return converted.count == values.count ? converted : nil
			case .other: return nil
			}
		}
		return entitlements.allSatisfy { key, value in
			guard let permitted = allowed[key] else { return false }
			return ZagEntitlementCompatibility.matches(value, permitted)
		}
	}

	private static func appGroups(_ profile: ZagProfileContents) -> Set<String>? {
		guard case .array(let values)? = profile.entitlements[ZagFreeAccountEntitlements.appGroupsKey] else { return nil }
		let groups = values.compactMap { value -> String? in
			guard case .string(let group) = value else { return nil }
			return group
		}
		return groups.count == values.count ? Set(groups) : nil
	}

	private static func stringArray(_ key: String, in profile: ZagProfileContents) -> [String]? {
		guard case .array(let values)? = profile.entitlements[key] else { return nil }
		let strings = values.compactMap { value -> String? in
			guard case .string(let string) = value else { return nil }
			return string
		}
		return strings.count == values.count ? strings : nil
	}

	func seal(_ payload: Data) throws -> Data {
		guard expires > Date(), let signature = SecKeyCreateSignature(key, .rsaSignatureMessagePKCS1v15SHA256, payload as CFData, nil) else {
			throw Recovery.identity
		}
		return signature as Data
	}

	func sign(_ files: [URL], identifier: String? = nil) throws -> String {
		guard expires > Date() else { throw Recovery.refresh }
		let result = Zsign.signMachOFiles(files.map(\.path), profile: profile, certificate: certificate,
			signer: ZagKeychainSigningKeys.signer(key), identifier: identifier ?? ZagContainerDevelopment.host)
		if let error = result.error { throw ZagContainerGuestPackage.Failure.unsupported(error) }
		guard result.team == team, expires > Date() else { throw Recovery.identity }
		return team
	}
}
#endif
