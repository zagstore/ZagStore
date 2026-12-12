import SwiftUI
import Security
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
    @Published private(set) var verifiedMainAppExpiry: Date?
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

	private init() {
		ZagNativeAppInventory.changes.sink { [weak self] id in
			guard let self, id == self.nativeUUID else { return }
			self.expiry = self.nativeReceipt?.installation.record.expiresAt ?? self.evidence?.expiration
		}.store(in: &observations)
	}

	func inspect(verifyPersonal: Bool = false, retry: Bool = false) async {
		if let inspection { await inspection.value }
		if !attempted || retry {
			attempted = true
			inspecting = true
			let task = Task {
				let cached = self.nativeReceipt?.installation
                let result = await Task.detached(priority: .utility) {
                    let evidence = Self.readEvidence(cached)
                    return (evidence, evidence == nil ? Self.readMainAppExpiry() : nil)
                }.value
                self.evidence = result.0
                self.verifiedMainAppExpiry = result.1
				self.applyEvidence()
			}
			inspection = task
			await task.value
			inspection = nil
			inspecting = false
		} else if verifyPersonal {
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
			self.evidence = await Task.detached(priority: .utility) { Self.readEvidence(cached) }.value
			applyEvidence()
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
		guard let evidence, method == .personal || method == .imported else { return false }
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
			method = .unknown
			expiry = nil
			nativeUUID = nil
			importedCertificate = nil
			recovery = "Zag Store could not match its signed code to an authentic provisioning profile."
			return
		}
		let candidates = Storage.shared.getAllCertificates().filter { !$0.revoked }
		importedCertificate = candidates.first { ZagCertificateArchive.storedCertificate(for: $0) == evidence.signer }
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
		method = ZagRunningSigningMethod.identify(imported: importedCertificate != nil && renewed == nil,
			personal: renewed != nil || teamKinds.contains(.personalFree),
			paid: teamKinds.contains(.individualPaid) || teamKinds.contains(.organization), distribution: evidence.distribution)
		nativeUUID = renewed?.uuid
		expiry = renewed?.installation.record.expiresAt ?? evidence.expiration
		recovery = nil
		if method == .imported || method == .certificate {
			expiry = max(evidence.expiration, evidence.renewedCertificateExpiry ?? evidence.expiration)
		}
		if let owner = renewed?.installation.record.owner,
		   !ZagNativeAccountInstall.hasConnectedAccount(owner.scope.accountID) {
			recovery = "Sign in with the original Apple ID before refreshing Zag Store."
		} else if method == .personal, nativeUUID == nil {
			recovery = "Verify the original Apple ID and its signing certificate to enable profile renewal."
		} else if method == .unknown {
			recovery = "The profile is verified, but no local account or imported certificate identifies its signing method."
		}
	}

    // Display fallback only. The actual executable signer, CMS-authenticated
    // main profile and its granted entitlements must match. Failure remains nil.
    nonisolated private static func readMainAppExpiry() -> Date? {
        guard let executable = Bundle.main.executableURL,
              let identifier = Bundle.main.bundleIdentifier,
              let binary = try? Data(contentsOf: executable, options: .mappedIfSafe),
              let signers = ZagCodeSignatureInspection.signerCertificates(in: binary),
              let signer = signers.first, signers.allSatisfy({ $0 == signer }),
              let certificate = ZagCertificateInspection(der: signer),
              let team = certificate.organizationalUnit,
              let data = try? Data(contentsOf: Bundle.main.bundleURL.appendingPathComponent("embedded.mobileprovision")),
              let decoded = try? ZagCMSVerifier.verify(data).get(),
              let profile = ZagMobileProvision.parseUnverified(decoded),
              let issued = try? ZagIssuedProfile(profileData: decoded),
              profile.teamIdentifier == team, profile.developerCertificates.contains(signer),
              ZagImportedIdentityProfileMatch.bundleMatches(target: identifier, applicationIdentifier: profile.applicationIdentifier, team: team),
              let raw = try? ZagEntitlementSet(ZagMachOSignatureInspector.entitlements(at: executable)).data,
              let entitlements = try? PropertyListSerialization.propertyList(from: raw, format: nil) as? [String: Any],
              ZagEntitlementAudit.disallowed(requested: entitlements.mapValues(ZagEntitlementValue.init), granted: profile.entitlements).isEmpty
        else { return nil }
        return min(certificate.expiresAt, issued.expiresAt)
    }

	nonisolated private static func readEvidence(_ receipt: ZagNativeInstalledProfiles?) -> Evidence? {
		let root = Bundle.main.bundleURL
		guard let executable = Bundle.main.executableURL,
			  let binary = try? Data(contentsOf: executable, options: .mappedIfSafe),
			  let signers = ZagCodeSignatureInspection.signerCertificates(in: binary),
			  let signer = signers.first, signers.allSatisfy({ $0 == signer }),
			  let cert = ZagCertificateInspection(der: signer), let team = cert.organizationalUnit,
			  let components = try? ZagNativeAccountInstall.runningComponents(certificate: signer) else { return nil }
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
		var coversReplacement = replacement != nil
		var expiry = cert.expiresAt
		for path in [""] + ZagFreeAccountSigningAdapter.nestedBundles(in: root) {
			let bundle = path.isEmpty ? root : root.appendingPathComponent(path)
			guard let id = Bundle(url: bundle)?.bundleIdentifier, let raw = components[id],
				  let entitlements = try? PropertyListSerialization.propertyList(from: raw, format: nil) as? [String: Any],
				  let data = try? Data(contentsOf: bundle.appendingPathComponent("embedded.mobileprovision")),
				  let decoded = try? ZagCMSVerifier.verify(data).get(),
				  let profile = ZagMobileProvision.parseUnverified(decoded),
				  let issued = try? ZagIssuedProfile(profileData: decoded),
				  profile.teamIdentifier == team, profile.developerCertificates.contains(signer),
				  ZagImportedIdentityProfileMatch.bundleMatches(target: id, applicationIdentifier: profile.applicationIdentifier, team: team),
				  ZagEntitlementAudit.disallowed(requested: entitlements.mapValues(ZagEntitlementValue.init),
					granted: profile.entitlements).isEmpty else { return nil }
			expiry = min(expiry, issued.expiresAt)
			if let replacement {
				coversReplacement = coversReplacement &&
					ZagImportedIdentityProfileMatch.bundleMatches(target: id, applicationIdentifier: replacement.applicationIdentifier, team: team) &&
					ZagEntitlementAudit.disallowed(requested: entitlements.mapValues(ZagEntitlementValue.init),
						granted: replacement.entitlements).isEmpty
			}
		}
		let receiptMatches = receipt.map { ZagNativeAccountInstall.matchesRunningComponents(components, receipt: $0) } ?? false
		let name = cert.commonName ?? ""
		let distribution = name.hasPrefix("Apple Distribution:") || name.hasPrefix("iPhone Distribution:")
		return Evidence(signer: signer, team: team, expiration: expiry, matchesRenewalReceipt: receiptMatches,
			renewedCertificateExpiry: coversReplacement ? stored.map { min($0.effectiveExpiration, cert.expiresAt) } : nil,
			distribution: distribution)
	}
	#else
	private init() {}
	func inspect(verifyPersonal: Bool = false, retry: Bool = false) async {}
	#endif

	var runningApp: ZagRunningApp {
		ZagRunningApp(uuid: nativeUUID ?? "running:\(Bundle.main.bundleIdentifier ?? "ZagStore")")
	}

	func certificateDidRenew(to expiry: Date) { self.expiry = expiry }
}
