import Foundation

/// Inspects the OS-loaded main executable. This evidence is for the running
/// installation only. Renewal also verifies all the participating components.
struct ZagMainInstallationIdentity: Sendable {
	let signer: Data
	let team: String
	let expiration: Date
	let distribution: Bool

	enum Failure: Error, Equatable {
		case executable, signer, missingProfile, unreadableProfile, cms(ZagCMSVerifier.Failure)
		case malformedProfile, certificate, team, application, entitlements

		var diagnostic: String {
			switch self {
			case .executable: return "The main app executable or bundle identifier is unavailable."
			case .signer: return ZagAppLanguage.localized("The signing certificate could not be read from the main executable.")
			case .missingProfile: return ZagAppLanguage.localized("The main app has no embedded provisioning profile.")
			case .unreadableProfile: return ZagAppLanguage.localized("The main app’s embedded provisioning profile could not be read.")
			case .cms(let reason): return "The main profile failed CMS verification (\(reason))."
			case .malformedProfile: return ZagAppLanguage.localized("The authenticated main profile is missing required provisioning fields.")
			case .certificate: return ZagAppLanguage.localized("The main app’s signing certificate is absent from its profile.")
			case .team: return ZagAppLanguage.localized("The main app’s signing team and profile do not match.")
			case .application: return "The signed application identifier does not match the main bundle and profile."
			case .entitlements: return ZagAppLanguage.localized("The main app’s signed entitlements could not be read or exceed its profile’s grants.")
			}
		}
	}

	static func inspect(executable: URL?, identifier: String?, profileURL: URL) throws -> Self {
		guard let executable, let identifier, !identifier.isEmpty else { throw Failure.executable }
		guard let signature = try? ZagMachOSignatureInspector.extractDetachedCMSInputs(at: executable),
			  let signer = ZagCMSVerifier.embeddedSigner(signature.cms),
			  let certificate = ZagCertificateInspection(der: signer) else { throw Failure.signer }
		let data: Data
		do { data = try Data(contentsOf: profileURL) }
		catch let error as CocoaError where error.code == .fileReadNoSuchFile { throw Failure.missingProfile }
		catch { throw Failure.unreadableProfile }

		let content: Data
		switch ZagCMSVerifier.verify(data) {
		case .success(let verified): content = verified
		case .failure(let reason): throw Failure.cms(reason)
		}
		guard let plist = (try? PropertyListSerialization.propertyList(from: content, format: nil)) as? [String: Any],
			  plist["UUID"] is String, plist["CreationDate"] is Date,
			  let profile = ZagMobileProvision.contents(from: plist) else { throw Failure.malformedProfile }
		guard let signed = try? ZagMachOSignatureInspector.entitlements(at: executable) else { throw Failure.entitlements }
		return try match(identifier: identifier, signer: signer, certificate: certificate, profile: profile,
						 signed: signed.mapValues(ZagEntitlementValue.init))
	}

	static func match(identifier: String, signer: Data, certificate: ZagCertificateInspection,
					  profile: ZagProfileContents, signed: [String: ZagEntitlementValue]) throws -> Self {
		guard profile.developerCertificates.contains(signer) else { throw Failure.certificate }
		guard let team = certificate.organizationalUnit, profile.teamIdentifier == team,
			  signed["com.apple.developer.team-identifier"] == .string(team) else { throw Failure.team }
		guard signed["application-identifier"] == .string(team + "." + identifier),
			  ZagImportedIdentityProfileMatch.bundleMatches(target: identifier, applicationIdentifier: profile.applicationIdentifier,
														   team: team) else { throw Failure.application }
		guard ZagEntitlementAudit.disallowed(requested: signed, granted: profile.entitlements).isEmpty else {
			throw Failure.entitlements
		}
		let name = certificate.commonName ?? ""
		return Self(signer: signer, team: team, expiration: min(profile.expiresAt, certificate.expiresAt),
					distribution: name.hasPrefix("Apple Distribution:") || name.hasPrefix("iPhone Distribution:"))
	}
}
