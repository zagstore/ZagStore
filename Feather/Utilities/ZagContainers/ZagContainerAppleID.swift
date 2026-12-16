#if canImport(ZagAppleAuth) && ZAG_ZSIGN_STRICT
import CryptoKit
import Foundation
import Security
import UIKit
import ZsignSwift

/// The host is a normal native install. Guests only borrow its validated
/// signing context in Store memory and never enter the provisioning queue.
struct ZagContainerAppleID: @unchecked Sendable {
	private let profile: Data
	private let certificate: Data
	private let key: SecKey
	private let expires: Date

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
			return Self(profile: bytes, certificate: identity.certificate, key: key, expires: min(profile.expiresAt, info.expiresAt))
		}
	}

	func seal(_ payload: Data) throws -> Data {
		guard expires > Date(), let signature = SecKeyCreateSignature(key, .rsaSignatureMessagePKCS1v15SHA256, payload as CFData, nil) else {
			throw Recovery.identity
		}
		return signature as Data
	}

	func sign(_ files: [URL]) throws -> String {
		guard expires > Date() else { throw Recovery.refresh }
		let result = Zsign.signMachOFiles(files.map(\.path), profile: profile, certificate: certificate,
			signer: ZagKeychainSigningKeys.signer(key), identifier: ZagContainerDevelopment.host)
		if let error = result.error { throw ZagContainerGuestPackage.Failure.unsupported(error) }
		guard result.team == ZagContainerDevelopment.team, expires > Date() else { throw Recovery.identity }
		return ZagContainerDevelopment.team
	}
}
#endif
