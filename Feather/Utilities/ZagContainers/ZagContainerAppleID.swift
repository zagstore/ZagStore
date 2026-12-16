#if canImport(ZagAppleAuth) && ZAG_ZSIGN_STRICT
import CryptoKit
import Foundation
import Security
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
		case pairing = "Connect the paired device and check Zag VPN, then retry."
		var errorDescription: String? { rawValue }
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
