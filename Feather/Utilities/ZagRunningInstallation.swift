import SwiftUI
import Combine

/// A projection of the running bundle for the existing Apps row. Renewal
/// ownership and expiry still live in the normal signing receipts.
struct ZagRunningApp: AppInfoPresentable {
	let uuid: String?
	var name: String? { "Zag Store" }
	var identifier: String? { Bundle.main.bundleIdentifier }
	var version: String? { Bundle.main.version }
	var build: String? { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String }
	var date: Date? { nil }
	var icon: String? { nil }
	var isSigned: Bool { true }
}

@MainActor
final class ZagRunningInstallation: ObservableObject {
	static let shared = ZagRunningInstallation()

	@Published private(set) var method: ZagRunningSigningMethod = .unknown
	@Published private(set) var expiry: Date?
	@Published private(set) var recovery: String?
	@Published private(set) var nativeUUID: String?
	@Published private(set) var inspecting = false
	private(set) var importedCertificate: CertificatePair?
	private var inspection: Task<Void, Never>?
	#if canImport(ZagAppleAuth) && ZAG_ZSIGN_STRICT
	private var observations: Set<AnyCancellable> = []

	private struct Evidence: Sendable {
		let signer: Data
		let team: String
		let expiration: Date
		let matchesRenewalReceipt: Bool
		let renewedCertificateExpiry: Date?
		let distribution: Bool
	}

	private var evidence: Evidence?
	private var attempted = false
	private var verificationFailure: ZagMainInstallationIdentity.Failure?

	private init() {
		ZagNativeAppInventory.changes.sink { [weak self] id in
			guard let self, id == self.nativeUUID else { return }
			let next = self.nativeReceipt?.installation.record.expiresAt ?? self.evidence?.expiration
			if self.expiry != next { self.expiry = next }
		}.store(in: &observations)
	}

	func inspect(verifyPersonal: Bool = false, retry: Bool = false) async {
		if let inspection {
			await inspection.value
		} else if !attempted || retry {
			attempted = true
			inspecting = true
			let task = Task {
				let cached = self.nativeReceipt?.installation
				await self.loadEvidence(cached)
				self.inspection = nil
				self.inspecting = false
			}
			inspection = task
			await task.value
		} else {
			// Reclassify cached bundle evidence against current local accounts and certificates.
			applyEvidence()
		}

		guard verifyPersonal, method == .personal, nativeUUID == nil, !inspecting,
			  let evidence, let scope = ZagNativeAccountInstall.runningSigningScope(signer: evidence.signer, team: evidence.team) else { return }
		guard ZagNativeAccountInstall.hasConnectedAccount(scope.accountID) else {
			recovery = "Sign in with the Apple ID that signed this installation."
			return
		}
		guard ZagRPPairingCore.shared.hasSavedPairing else {
			recovery = "Set up installation pairing to verify renewable profiles."
			return
		}
		inspecting = true
		defer { inspecting = false }
		do {
			try await ZagNativeAccountInstall.verifyRunningInstallation()
			// Recheck actual code against the newly enrolled receipt.
			let cached = nativeReceipt?.installation
			await loadEvidence(cached)
		} catch let failure as ZagNativeAccountInstall.SelfRenewalFailure {
			recovery = failure.localizedDescription
		} catch {
			recovery = "Check Zag VPN and installation pairing, then retry verification."
		}
	}

	/// Signed by a free Personal Team known on this device, even when the
	/// same certificate was also imported (method `.imported`): only the
	/// Apple ID can issue the next seven-day profile, so it updates and renews.
	var signedByPersonalTeam: Bool {
		guard let evidence, !evidence.distribution, method == .personal || method == .imported else { return false }
		if method == .personal { return true }
		let accounts = (try? ZagNativeAppleIDs.shared.catalog().accounts) ?? []
		return accounts.contains { $0.teams.contains { $0.identifier == evidence.team && $0.kind == .personalFree } }
	}

	/// The Apple ID and Personal Team that signed this installation, never
	/// merely the active account. A Personal Team belongs to one Apple ID, so
	/// a single connected account with that team is the original owner.
	var originalPersonalScope: ZagSigningScope? {
		guard signedByPersonalTeam, let evidence else { return nil }
		if nativeUUID != nil, let owner = nativeReceipt?.installation.record.owner,
		   owner.teamKind == .personalFree, owner.scope.teamID == evidence.team {
			return owner.scope
		}
		if let scope = ZagNativeAccountInstall.runningSigningScope(signer: evidence.signer, team: evidence.team) {
			return scope
		}
		let owners = ((try? ZagNativeAppleIDs.shared.catalog().accounts) ?? []).filter { account in
			account.teams.contains { $0.identifier == evidence.team && $0.kind == .personalFree }
		}
		return owners.count == 1 ? ZagSigningScope(accountID: owners[0].id, teamID: evidence.team) : nil
	}

	private var nativeReceipt: ZagNativeAppInventory.Entry? {
		Bundle.main.bundleIdentifier.flatMap { ZagNativeAppInventory.entry(bundleIdentifier: $0) }
	}

	private func applyEvidence() {
		guard attempted else { return }
		guard let evidence else {
			if importedCertificate != nil {
				objectWillChange.send()
				importedCertificate = nil
			}
			if method != .unknown { method = .unknown }
			if expiry != nil { expiry = nil }
			if nativeUUID != nil { nativeUUID = nil }
			let nextRecovery = verificationFailure?.diagnostic
			if recovery != nextRecovery { recovery = nextRecovery }
			return
		}
		let candidates = Storage.shared.getAllCertificates().filter { !$0.revoked }
		let nextCertificate = candidates.first {
			ZagCertificateArchive.storedCertificate(for: $0) == evidence.signer
		}

		if importedCertificate?.objectID != nextCertificate?.objectID {
			objectWillChange.send()
		}

		importedCertificate = nextCertificate
		let kinds = (try? ZagNativeAppleIDs.shared.catalog().accounts) ?? []
		let teamKinds = kinds.flatMap(\.teams).filter { $0.identifier == evidence.team }.map(\.kind)
		let renewed = nativeReceipt.flatMap { entry -> ZagNativeAppInventory.Entry? in
			guard let identity = entry.installation.executableIdentity, identity.certificate == evidence.signer,
				  identity.version == Bundle.main.version, identity.build == runningApp.build,
				  entry.pendingInstall == nil, entry.installation.record.expiryVerified == true,
				  entry.installation.record.owner?.teamKind == .personalFree, evidence.matchesRenewalReceipt
			else { return nil }
			return entry
		}
		let nextMethod = ZagRunningSigningMethod.identify(imported: importedCertificate != nil && renewed == nil,
			personal: renewed != nil || teamKinds.contains(.personalFree),
			paid: teamKinds.contains(.individualPaid) || teamKinds.contains(.organization), distribution: evidence.distribution)

		let nextUUID = renewed?.uuid
		var nextExpiry = renewed?.installation.record.expiresAt ?? evidence.expiration
		var nextRecovery: String?

		if nextMethod == .imported || nextMethod == .certificate {
			nextExpiry = max(evidence.expiration, evidence.renewedCertificateExpiry ?? evidence.expiration)
		}

		if let owner = renewed?.installation.record.owner,
		   !ZagNativeAccountInstall.hasConnectedAccount(owner.scope.accountID) {
			nextRecovery = "Sign in with the original Apple ID before refreshing Zag Store."
		} else if nextMethod == .personal, nextUUID == nil {
			nextRecovery = "Verify the original Apple ID and its signing certificate to enable profile renewal."
		} else if nextMethod == .unknown {
			nextRecovery = "The profile is verified, but no local account or imported certificate identifies its signing method."
		}

		if method != nextMethod { method = nextMethod }
		if nativeUUID != nextUUID { nativeUUID = nextUUID }
		if expiry != nextExpiry { expiry = nextExpiry }
		if recovery != nextRecovery { recovery = nextRecovery }
	}

	private func loadEvidence(_ receipt: ZagNativeInstalledProfiles?) async {
		let result = await Task.detached(priority: .utility) {
			Result { try Self.readEvidence(receipt) }
		}.value
		switch result {
		case .success(let value): evidence = value; verificationFailure = nil
		case .failure(let error): evidence = nil; verificationFailure = error as? ZagMainInstallationIdentity.Failure ?? .executable
		}
		applyEvidence()
	}

	nonisolated private static func readEvidence(_ receipt: ZagNativeInstalledProfiles?) throws -> Evidence {
		let root = Bundle.main.bundleURL
		let main = try ZagMainInstallationIdentity.inspect(executable: Bundle.main.executableURL,
			identifier: Bundle.main.bundleIdentifier, profileURL: root.appendingPathComponent("embedded.mobileprovision"))
		let renewal = renewalEvidence(main: main, receipt: receipt)
		return Evidence(signer: main.signer, team: main.team, expiration: main.expiration,
			matchesRenewalReceipt: renewal.matches, renewedCertificateExpiry: renewal.expiry, distribution: main.distribution)
	}

	nonisolated private static func renewalEvidence(main: ZagMainInstallationIdentity, receipt: ZagNativeInstalledProfiles?)
		-> (matches: Bool, expiry: Date?) {
		let signer = main.signer, team = main.team
		let root = Bundle.main.bundleURL
		let stored = ZagCertificateProfileReceipt.runningReceipt()
		let replacement = stored.flatMap { value -> ZagProfileContents? in
			guard value.runningBundleIdentifier == Bundle.main.bundleIdentifier,
				  value.runningVersion == Bundle.main.version,
				  value.runningBuild == Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
				  let decoded = try? ZagCMSVerifier.verify(value.profile).get(),
				  let profile = ZagMobileProvision.parseUnverified(decoded),
				  profile.teamIdentifier == team, profile.developerCertificates.contains(signer) else { return nil }
			return profile
		}
		guard receipt != nil || replacement != nil,
			  let components = try? ZagNativeAccountInstall.runningComponents(certificate: signer) else { return (false, nil) }
		var coversReplacement = replacement != nil
		for path in [""] + ZagFreeAccountSigningAdapter.nestedBundles(in: root) {
			let bundle = path.isEmpty ? root : root.appendingPathComponent(path)
			guard let id = Bundle(url: bundle)?.bundleIdentifier, let raw = components[id],
				  let entitlements = try? PropertyListSerialization.propertyList(from: raw, format: nil) as? [String: Any],
				  let data = try? Data(contentsOf: bundle.appendingPathComponent("embedded.mobileprovision")),
				  let decoded = try? ZagCMSVerifier.verify(data).get(),
				  let profile = ZagMobileProvision.parseUnverified(decoded),
				  (try? ZagIssuedProfile(profileData: decoded)) != nil,
				  profile.teamIdentifier == team, profile.developerCertificates.contains(signer),
				  ZagImportedIdentityProfileMatch.bundleMatches(target: id, applicationIdentifier: profile.applicationIdentifier, team: team),
				  ZagEntitlementAudit.disallowed(requested: entitlements.mapValues(ZagEntitlementValue.init),
					granted: profile.entitlements).isEmpty else { return (false, nil) }
			if let replacement {
				coversReplacement = coversReplacement &&
					ZagImportedIdentityProfileMatch.bundleMatches(target: id, applicationIdentifier: replacement.applicationIdentifier, team: team) &&
					ZagEntitlementAudit.disallowed(requested: entitlements.mapValues(ZagEntitlementValue.init),
						granted: replacement.entitlements).isEmpty
			}
		}
		let receiptMatches = receipt.map { ZagNativeAccountInstall.matchesRunningComponents(components, receipt: $0) } ?? false
		guard coversReplacement, let stored, let replacement, let cert = ZagCertificateInspection(der: signer)
		else { return (receiptMatches, nil) }
		return (receiptMatches, min(stored.effectiveExpiration, replacement.expiresAt, cert.expiresAt))
	}
	#else
	private init() {}
	func inspect(verifyPersonal: Bool = false, retry: Bool = false) async {}
	#endif

	var runningApp: ZagRunningApp {
		ZagRunningApp(uuid: nativeUUID ?? "running:\(Bundle.main.bundleIdentifier ?? "ZagStore")")
	}

	#if canImport(ZagAppleAuth) && ZAG_ZSIGN_STRICT
	/// Shows onboarding only for a signed integrated host and its selected,
	/// connected Personal Team. It never grants the runtime access to Store keys.
	func canEnrollNativeIdentity(accountID: UUID) -> Bool {
		enrollmentBlocker(accountID: accountID) == nil
	}

	/// Whether the enrollment card belongs on screen at all. It is shown for
	/// every integrated install that has no verified local receipt, so a
	/// missing prerequisite is explained instead of hiding the action.
	var offersNativeIdentityEnrollment: Bool {
		ZagContainerHandoff.hasEmbeddedRuntime && nativeUUID == nil && !ZagRunningIdentityEnrollment.existingIdentityOnly
	}

	/// The first unmet prerequisite, as a user-facing instruction, or nil when
	/// enrollment may start. Never weakens the runtime audit: enrollment itself
	/// re-runs it and repairs only the two local-identity ownership checks.
	func enrollmentBlocker(accountID: UUID?) -> String? {
		guard ZagContainerHandoff.hasEmbeddedRuntime else { return "This install does not contain the integrated runtime." }
		guard nativeUUID == nil else { return "This install already has a verified signing receipt." }
		guard attempted, !inspecting else { return "Checking this installation…" }
		guard let evidence else {
			return "This installation’s signature could not be read" + (verificationFailure.map { " (\($0.diagnostic))" } ?? "") + "."
		}
		guard !evidence.distribution, ZagDeveloperTeam.isValidIdentifier(evidence.team) else {
            return "This installation uses a distribution certificate. Use the matching imported certificate."
        }
		guard let accountID, let catalog = try? ZagNativeAppleIDs.shared.catalog(),
			  let account = catalog.accounts.first(where: { $0.id == accountID }) else {
			return "Add and select the Apple ID that owns Personal Team \(evidence.team)."
		}
		guard account.teams.contains(where: { $0.identifier == evidence.team && $0.kind == .personalFree }) else {
			return "The selected Apple ID does not own Personal Team \(evidence.team). Select the Apple ID that does."
		}
		guard ZagNativeAccountInstall.hasConnectedAccount(accountID) else {
			return "Sign in again to the selected Apple ID (its session has expired)."
		}
		guard ZagRPPairingCore.shared.hasSavedPairing else {
			return "Import a pairing record in this app (Settings → RPPairing). Pairing records are per install and are not shared with the Store that originally installed this app."
		}
		return nil
	}
	#endif

	func certificateDidRenew(to expiry: Date) {
		self.expiry = expiry
		#if canImport(ZagAppleAuth) && ZAG_ZSIGN_STRICT
		attempted = false // Reread the verified replacement receipt on the next inspection.
		#endif
	}
}

#if canImport(ZagAppleAuth) && ZAG_ZSIGN_STRICT
import UIKit

/// One entry point for "establish this install's own signing identity", shared
/// by Settings → Apple IDs and the Install in Container failure alert. The
/// Store creates its key in its own Keychain, re-signs this same bundle
/// identifier (no new App ID or installation slot) and installs it as an
/// update. Nothing is revoked; a certificate-limit response stops the flow.
@MainActor
enum ZagRunningIdentityEnrollment {
	/// Preserve the established development signing identity.
	/// Ordinary production installations retain their enrollment flow.
	static var existingIdentityOnly: Bool {
		Bundle.main.bundleIdentifier == "app.zagstore.containers.storedev" ||
            Bundle.main.infoDictionary?["ZagMainProfileReuse"] as? Bool == true
	}

	private static func showExistingIdentityRequired() {
		UIAlertController.showAlertWithOk(
			title: "Existing Signing Identity Required",
			message: "This installation must retain its existing signing identity. Enrollment is disabled. Keep the original certificate unchanged.",
			isCancel: true)
	}

	static let job = "running-install-identity-enrollment"
	static let repairableChecks: Set<String> = [
		"native_identity.active_certificate_matches_host",
		"native_identity.unique_persisted_signing_scope"
	]

	static func isRepairable(_ error: ZagContainerRuntimeValidationError) -> Bool {
		guard !existingIdentityOnly else { return false }
		return !error.failedChecks.isEmpty && Set(error.failedChecks).isSubset(of: repairableChecks)
	}

	static var activeAccountID: UUID? { try? ZagNativeAppleIDs.shared.catalog().activeID }

	static let explanation = "Zag Store will create a signing certificate for the selected Apple ID in this installation’s Keychain, re-sign this same app (same bundle identifier, no extra App ID) and install it as an update. App data is preserved. Zag Store closes while the update installs; reopen it and retry Install in Container. Existing certificates are never revoked. The key is never sent to LiveProcess."

	/// Inspects, then either explains the blocker or asks for confirmation.
	static func present() async {
		guard !existingIdentityOnly else {
			showExistingIdentityRequired()
			return
		}
		let installation = ZagRunningInstallation.shared
		await installation.inspect(verifyPersonal: true)
		let accountID = activeAccountID
		if let blocker = installation.enrollmentBlocker(accountID: accountID) {
			UIAlertController.showAlertWithOk(title: "Can’t Set Up Signing Yet", message: blocker, isCancel: true)
			return
		}
		guard let accountID else { return }
		let alert = UIAlertController(title: "Set Up This Install for Apple ID Signing?", message: explanation, preferredStyle: .alert)
		alert.addAction(UIAlertAction(title: "Re-sign and Update", style: .default) { _ in run(accountID: accountID) })
		alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
		UIApplication.topViewController()?.present(alert, animated: true)
	}

	static func run(accountID: UUID) {
		guard !existingIdentityOnly else {
			showExistingIdentityRequired()
			return
		}
		guard ZagInstallJobs.shared.begin(job, stage: .signing) else { return }
		Task { @MainActor in
			defer { ZagInstallJobs.shared.finish(job) }
			ZagInstallJobs.shared.setNativeProgress(job, caption: "Preparing", fraction: 0)
			do {
				try await ZagNativeAccountInstall.enrollRunningInstallation(accountID: accountID, job: job)
				await ZagRunningInstallation.shared.inspect(verifyPersonal: true, retry: true)
			} catch {
				ZagNativeAccountInstall.showInlineFailure(error, fallback: .refresh)
			}
		}
	}
}
#endif
