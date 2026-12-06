/// Which pipeline signs a self-update, from facts about the running
/// installation. Pure, so every combination is unit-tested
/// (scripts/test-zag-self-update-signing-route.sh).
enum ZagSelfUpdateSigningRoute: Equatable {
	case appleID
	case matchingCertificate
	case chooseCertificate
	/// The reason, phrased to follow "Update cancelled - ".
	case unavailable(String)

	static let ownerUnknownReason = "sign in with the Apple ID that installed Zag Store in Settings › Apple IDs, then try again."
	static let sessionExpiredReason = "your Apple ID session expired. Sign in again in Settings › Apple IDs, then try again."
	static let pairingRequiredReason = "installation pairing is required. Set it up in Settings › Installation, then try again."
	static let noCertificateReason = "no signing certificate is available. Import the certificate that signed Zag Store, or sign in with its Apple ID."

	/// - personalTeam: signed by a free Personal Team (also when that
	///   certificate was imported); such an installation is only ever
	///   updated by its own Apple ID, never by a certificate.
	/// - ownerKnown: the original Apple ID is on this device (never merely
	///   the active one). ownerConnected: its session is valid.
	static func decide(personalTeam: Bool, ownerKnown: Bool, ownerConnected: Bool, paired: Bool,
					   matchingCertificate: Bool, anyCertificate: Bool) -> Self {
		if personalTeam {
			guard ownerKnown else { return .unavailable(ownerUnknownReason) }
			guard ownerConnected else { return .unavailable(sessionExpiredReason) }
			guard paired else { return .unavailable(pairingRequiredReason) }
			return .appleID
		}
		if matchingCertificate { return .matchingCertificate }
		guard anyCertificate else { return .unavailable(noCertificateReason) }
		return .chooseCertificate
	}
}
