import Foundation

extension ZagAppleIDMaintenancePolicy {
	/// A Containers host is one native installation. Only its verified receipt
	/// participates in the existing Apple ID batch, never a guest or a staged IPA.
	static func automaticScope(for installation: ZagNativeInstalledProfiles, bundleID: String,
							   storeID: String?, now: Date) -> ZagSigningScope? {
		let record = installation.record
		guard record.bundleIdentifier == bundleID, record.expiryVerified == true,
			  let owner = record.owner, owner.teamKind == .personalFree,
			  let identity = installation.executableIdentity else { return nil }

		// The retired standalone host has a special single-profile receipt.
        // An integrated Store is an ordinary multi-component installation.
        if bundleID == "app.zagstore.containers.dev" || identity.containerGuestSigners != nil {
			guard storeID == ZagContainerDevelopment.store, bundleID == ZagContainerDevelopment.host,
				  owner.scope.teamID == ZagContainerDevelopment.team, record.ownerRemovedAt == nil,
				  record.originalBundleIdentifier == bundleID,
				  let signers = identity.containerGuestSigners, signers.contains(identity.certificate),
				  installation.profiles.count == 1, let component = installation.profiles.first,
				  component.originalBundleIdentifier == bundleID, component.bundleIdentifier == bundleID,
				  component.uuid == owner.profileUUID, component.expiresAt == record.profileExpiresAt,
				  component.signedEntitlements != nil else { return nil }
		}

		let retryAt = record.lastFailure.map {
			retry(at: $0.at, afterAttempts: record.consecutiveFailures, transient: !$0.reason.needsUser)
		}
		guard isDue(expiry: record.expiresAt, now: now, attempts: record.consecutiveFailures,
					retryAt: retryAt, lastSuccess: record.lastSuccessfulRefresh) else { return nil }
		return owner.scope
	}
}
