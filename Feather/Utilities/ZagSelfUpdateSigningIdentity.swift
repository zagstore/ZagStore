import Foundation

/// How a self-update is signed: the way the running Zag Store was signed.
/// A free Apple ID installation is renewed by its own Apple ID and Personal
/// Team; a certificate installation by the matching imported certificate.
enum ZagSelfUpdateSigningIdentity {
	case certificate(CertificatePair)
	#if canImport(ZagAppleAuth) && ZAG_ZSIGN_STRICT
	case appleID(ZagSigningScope)
	#endif
	/// The reason, phrased to follow "Update cancelled - ".
	case unavailable(String)

	@MainActor
	static func resolve() async -> Self {
		let running = ZagRunningInstallation.shared
		await running.inspect()
		#if canImport(ZagAppleAuth) && ZAG_ZSIGN_STRICT
		let personalTeam = running.signedByPersonalTeam
		let scope = personalTeam ? running.originalPersonalScope : nil
		let ownerKnown = scope != nil
		let ownerConnected = scope.map { ZagNativeAccountInstall.hasConnectedAccount($0.accountID) } ?? false
		#else
		let personalTeam = false, ownerKnown = false, ownerConnected = false
		#endif
		let route = ZagSelfUpdateSigningRoute.decide(
			personalTeam: personalTeam, ownerKnown: ownerKnown, ownerConnected: ownerConnected,
			paired: ZagRPPairingCore.shared.hasSavedPairing,
			matchingCertificate: running.importedCertificate != nil,
			anyCertificate: !Storage.shared.getAllCertificates().isEmpty)
		switch route {
		case .appleID:
			#if canImport(ZagAppleAuth) && ZAG_ZSIGN_STRICT
			if let scope { return .appleID(scope) }
			#endif
			return .unavailable(ZagSelfUpdateSigningRoute.ownerUnknownReason)
		case .matchingCertificate:
			if let matching = running.importedCertificate { return .certificate(matching) }
			return .unavailable(ZagSelfUpdateSigningRoute.noCertificateReason)
		case .chooseCertificate:
			guard let chosen = await ZagCertificateSelection.chooseForSigning() else {
				return .unavailable("no signing certificate selected.")
			}
			return .certificate(chosen)
		case .unavailable(let reason):
			return .unavailable(reason)
		}
	}
}
