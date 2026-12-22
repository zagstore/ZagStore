import Foundation

@main
enum HostRefreshTests {
	typealias Policy = ZagAppleIDMaintenancePolicy
	typealias Receipt = ZagNativeInstalledProfiles
	struct Entry: Decodable { let installation: Receipt }

	static func main() throws {
		let host = ZagContainerDevelopment.host
		let store = ZagContainerDevelopment.store
		let scope = ZagSigningScope(accountID: UUID(), teamID: ZagContainerDevelopment.team)
		let expiry = Date(timeIntervalSince1970: 2_000_000_000)
		let record = ZagSignedAppRecord(bundleIdentifier: host, originalBundleIdentifier: host,
			signedAt: expiry - 604800, profileExpiresAt: expiry, certificateExpiresAt: expiry + 86400,
			owner: .init(scope: scope, teamKind: .personalFree, certificateSerial: "fixture", profileUUID: "profile"),
			expiryVerified: true)
		let component = Receipt.Component(originalBundleIdentifier: host, bundleIdentifier: host, uuid: "profile",
			expiresAt: expiry, signedEntitlements: Data([1]))
		let receipt = Receipt(record: record, profiles: [component], executableIdentity: .init(
			certificate: Data([2]), version: "1", build: "1", containerGuestSigners: [Data([2])]))
		func verifyWindow(_ item: Receipt) {
			let start = item.record.expiresAt - Policy.window
			precondition(Policy.automaticScope(for: item, bundleID: host, storeID: store, now: start - 1) == nil)
			let selected = Policy.automaticScope(for: item, bundleID: host, storeID: store, now: start)
			precondition(selected != nil && selected == item.record.owner?.scope)
			precondition(!Policy.allowsFullResign(profileOnly: true, target: host, runningApp: store))
		}
		verifyWindow(receipt)
		if let path = CommandLine.arguments.dropFirst().first {
			let item = try JSONDecoder().decode(Entry.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
			verifyWindow(item.installation)
			print("PASS: device receipt selects the original owner at the 48-hour boundary")
		}
		let now = expiry - 86400
		func eligible(_ item: Receipt, id: String? = nil, storeID: String? = nil) -> Bool {
			Policy.automaticScope(for: item, bundleID: id ?? host, storeID: storeID ?? store, now: now) != nil
		}
		precondition(eligible(receipt))
		precondition(!eligible(receipt, id: "app.zagstore.containers.guestprobe"))
		precondition(!eligible(receipt, storeID: "other.store"))
		var changed = receipt
		changed.executableIdentity?.containerGuestSigners = nil
		precondition(!eligible(changed))
		changed.executableIdentity?.containerGuestSigners = [Data([3])]
		precondition(!eligible(changed))
		changed = receipt
		changed.record.owner?.profileUUID = "old"
		precondition(!eligible(changed))
		changed = receipt
		changed.record.owner = .init(scope: .init(accountID: scope.accountID, teamID: "OTHER00001"),
			teamKind: .personalFree, certificateSerial: "fixture", profileUUID: "profile")
		precondition(!eligible(changed))
		changed = receipt
		changed.record.expiryVerified = false
		precondition(!eligible(changed))
		changed = receipt
		changed.record.lastSuccessfulRefresh = now
		precondition(!eligible(changed))
		changed = receipt
		changed.record.lastFailure = .init(at: now, reason: .network)
		changed.record.consecutiveFailures = 1
		precondition(!eligible(changed))
		changed.record.lastFailure = .init(at: now - 3600, reason: .network)
		precondition(eligible(changed))
		changed.record.lastFailure = .init(at: now - 3600, reason: .manualRecovery)
		precondition(!eligible(changed))
		var ordinary = receipt
		ordinary.record = .init(bundleIdentifier: "ordinary", originalBundleIdentifier: "original",
			signedAt: record.signedAt, profileExpiresAt: expiry, certificateExpiresAt: record.certificateExpiresAt,
			owner: record.owner, expiryVerified: true)
		precondition(!eligible(ordinary, id: "ordinary"))
		ordinary.executableIdentity?.containerGuestSigners = nil
		precondition(eligible(ordinary, id: "ordinary"))
		print("PASS: host scope, signer continuity, guest exclusion, cooldown and retry policy")
	}
}
