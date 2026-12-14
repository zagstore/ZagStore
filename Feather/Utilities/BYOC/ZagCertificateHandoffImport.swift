#if ZAG_BYOC_HANDOFF
import Foundation

/// Imports a handed-off certificate through the existing validation, storage
/// and selection (spec §9.1–9.3).
@MainActor
enum ZagCertificateHandoffImport {
	static func run(_ contents: ZagCertificateHandoff.Contents) async -> ZagCertificateHandoffFlow.ImportResult {
		// The p12 must be exactly the identity that signed this running copy.
		guard let executable = Bundle.main.executableURL,
			  let signer = ZagCodeSignatureSigner.certificate(ofExecutable: executable) else {
			return .invalid("Zag Store could not read its own signing certificate. Import the certificate manually.")
		}
		// Decrypted once, off the main thread; validation below reuses it.
		let decoded = await ZagCertificateArchive.inspectDetached(contents.p12, password: contents.password)
		guard let leaf = decoded.certificate else {
			return .invalid(ZagCertificateArchive.message(for: decoded.failure))
		}
		guard leaf == signer else {
			return .invalid("This certificate did not sign this copy of Zag Store.")
		}

		guard let authenticated = try? ZagCMSVerifier.verify(contents.profile).get(),
			  let profile = try? PropertyListDecoder().decode(Certificate.self, from: authenticated),
			  let storedProfile = try? Certificate.decode(profileData: contents.profile),
			  storedProfile.UUID == profile.UUID,
			  storedProfile.ExpirationDate == profile.ExpirationDate,
			  storedProfile.TeamIdentifier == profile.TeamIdentifier,
			  let inspection = ZagCertificateInspection(der: leaf),
			  inspection.expiresAt > Date(), let team = inspection.organizationalUnit,
			  !team.isEmpty, profile.TeamIdentifier.contains(team),
			  profile.DeveloperCertificates?.contains(leaf) == true else {
			return .invalid("The provisioning profile or its signing team could not be verified.")
		}
		let profileUUID = profile.UUID.lowercased()
		let validation = ZagCertificateImportValidation.validate(p12: contents.p12, profile: contents.profile,
															 password: contents.password, existingUUIDs: [],
															 inspection: decoded)
		guard let validated = validation.validated else { return .invalid(validation.message) }

		return await ZagCertificateImportQueue.run { () -> ZagCertificateHandoffFlow.ImportResult in
			let storage = Storage.shared
			let existing = storage.getAllCertificates()
			// Stored identities are matched by their verified signing
			// certificate. One that cannot be read is skipped: it never
			// prevents a new import (its profile is still compared).
			let storedLeaves = await ZagCertificateArchive.storedCertificates(existing)
			for (certificate, storedLeaf) in zip(existing, storedLeaves) {
				if storedLeaf == leaf { return .duplicate }
				if storage.getProvisionFileDecoded(for: certificate)?.UUID.lowercased() == profileUUID {
					return .invalid("This provisioning profile is already in your Certificate Library.")
				}
			}

			let selected = ZagCertificateSelection.activeCertificate()?.objectID
			let fresh = installState(certificates: existing.count).isFresh
			do {
				try await FR.storeCertificate(validated)
			} catch {
				return .invalid("The certificate could not be saved.")
			}
			if fresh && installState(certificates: existing.count).isFresh {
				select(profileUUID)
				return .imported(selected: true, profile: profileUUID)
			}
			// Storage orders newest first, so inserting shifts the existing selection.
			let preservedIndex = selected.flatMap { id in
				storage.getAllCertificates().firstIndex { $0.objectID == id }
			}
			UserDefaults.standard.set(preservedIndex ?? -1, forKey: "feather.selectedCert")
			return .imported(selected: false, profile: profileUUID)
		}
	}

	/// Selects the imported certificate and the Certificate signing method:
	/// on a fresh installation automatically, otherwise only when the user
	/// taps Use This Certificate.
	static func select(_ profileUUID: String) {
		let certificates = Storage.shared.getAllCertificates()
		guard let index = certificates.firstIndex(where: {
			Storage.shared.getProvisionFileDecoded(for: $0)?.UUID.lowercased() == profileUUID
		}) else { return }
		UserDefaults.standard.set(index, forKey: "feather.selectedCert")
		UserDefaults.standard.set(ZagSigningPreference.importedCertificate.rawValue, forKey: ZagSigningPreference.key)
	}

	static func installState(certificates: Int) -> ZagHandoffInstallState {
		ZagHandoffInstallState(
			certificates: certificates,
			appleIDs: (try? ZagNativeAppleIDKeychain().catalog())?.accounts.count,
			pairingRecord: ZagRPPairingCore.shared.hasAnyStoredPairingForHandoff,
			signingPreference: UserDefaults.standard.object(forKey: ZagSigningPreference.key) != nil
				|| UserDefaults.standard.object(forKey: ZagCertificateSelection.askEveryTimeKey) != nil,
			// Set at launch for an installation that already held data, so an
			// update is never treated as fresh.
			onboardingCompleted: ZagOnboardingProgress.isComplete)
	}
}

/// Exercises the same CMS verifier as import using the actual profile in the
/// signed experimental app. Displays only the outcome; changes no settings.
enum ZagHandoffProfileCheck {
	static func result() -> String {
		guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
			  let data = try? Data(contentsOf: url) else {
			return ZagAppLanguage.localized("No embedded provisioning profile was found.")
		}
		switch ZagCMSVerifier.verify(data) {
		case .success(let payload):
			guard (try? PropertyListDecoder().decode(Certificate.self, from: payload)) != nil else {
				return ZagAppLanguage.localized("Apple CMS verified, but the profile payload could not be decoded.")
			}
			return "Apple profile verified on this \(ZagDeviceWording.noun)."
		case .failure(let reason):
			return "Apple profile verification failed: \(reason)."
		}
	}
}
#endif
