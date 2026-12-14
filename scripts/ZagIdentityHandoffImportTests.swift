import Foundation

// Focused, offline checks for desktop signing identity import conflicts.
// Synthetic certificates only; nothing contacts Apple or the Keychain.

final class MemorySecrets: ZagFreeAccountSecretStore, @unchecked Sendable {
	private let lock = NSLock()
	var items: [String: Data] = [:]
	func accountIDs() throws -> Set<UUID> { lock.withLock { Set(items.keys.compactMap { UUID(uuidString: String($0.prefix(36))) }) } }
	func save(_ secret: Data, kind: ZagFreeAccountSecretKind, account: UUID, team: String?) throws {
		lock.withLock { items["\(account).\(kind)" + (team.map { ".\($0)" } ?? "")] = secret }
	}
	func load(_ kind: ZagFreeAccountSecretKind, account: UUID, team: String?) throws -> Data? { lock.withLock { items["\(account).\(kind)" + (team.map { ".\($0)" } ?? "")] } }
	func delete(_ kind: ZagFreeAccountSecretKind, account: UUID, team: String?) throws { lock.withLock { items["\(account).\(kind)" + (team.map { ".\($0)" } ?? "")] = nil } }
	func deleteAll(account: UUID) throws { lock.withLock { items = items.filter { !$0.key.hasPrefix("\(account).") } } }
}

let team = "SIMTEAM001"

@main struct Tests {
	static var passed = 0
	static func check(_ value: Bool, _ label: String) {
		guard value else { fatalError("FAIL: \(label)") }
		passed += 1
		print("PASS: \(label)")
	}

	static func main() {
		handoffConflictReasons()
		pagingDetection()
		print("SUCCESS: \(passed) identity handoff import checks passed")
	}

	/// Identity continuity for desktop transfers: each conflict is classified
	/// and nothing existing is deleted. Synthetic certificates only.
	static func handoffConflictReasons() {
		let account = UUID()
		let scope = ZagSigningScope(accountID: account, teamID: team)
		let expires = Date(timeIntervalSince1970: 1_900_000_000)
		let installed = Data("installed-certificate".utf8)
		let original = Data("original-certificate".utf8)
		let originalSHA = ZagSigningIdentityHandoffImport.fingerprint(original)
		func store(_ identity: ZagSigningIdentity?) -> MemorySecrets {
			let secrets = MemorySecrets()
			if let identity { try! secrets.save(JSONEncoder().encode(identity), kind: .signingPrivateKey, account: account, team: team) }
			return secrets
		}
		func stored(_ secrets: MemorySecrets, _ kind: ZagFreeAccountSecretKind = .signingPrivateKey) -> ZagSigningIdentity? {
			(try? secrets.load(kind, account: account, team: team)).flatMap { $0 }
				.flatMap { try? JSONDecoder().decode(ZagSigningIdentity.self, from: $0) }
		}
		let now = Date(timeIntervalSince1970: 1_800_000_000)
		func listing(_ certificates: [Data], serials: [String]? = nil, team listedTeam: String = team, complete: Bool = true,
					 expiry: Date = expires) -> ZagCertificateInventory {
			ZagCertificateInventory(team: listedTeam, certificates: certificates.enumerated().map { index, data in
				ZagDevelopmentCertificate(serialNumber: serials?[index] ?? "SN\(index)", name: "Zag", machineName: nil,
										  expiresAt: expiry, data: data)
			}, complete: complete)
		}
		func attempt(_ secrets: MemorySecrets, _ inventory: ZagCertificateInventory?, consent: String? = nil) -> ZagSigningIdentityHandoffImport.Reason? {
			do {
				_ = try ZagSigningIdentityHandoffImport.commit(certificate: installed, serial: "NEW", expires: expires, scope: scope,
					store: secrets, inventory: inventory, replaceInactiveSHA256: consent, now: now) { _ in }
				return nil
			} catch ZagSigningIdentityHandoffImport.Failure.conflict(let reason) {
				return reason
			} catch {
				check(false, "conflict classification must not raise storage errors")
				return nil
			}
		}
		let existing = ZagSigningIdentity(serialNumber: "OLD", certificate: original, privateKey: Data(), expiresAt: expires, keySlot: "oldslot")

		var secrets = store(existing)
		// Condition B, stored identity differs and Apple still lists it.
		check(attempt(secrets, listing([original, installed])) == .existingActive(storedSHA256: originalSHA),
			  "a different identity that Apple still lists is reported as active and kept")
		check(attempt(secrets, listing([original, installed]), consent: originalSHA) == .existingActive(storedSHA256: originalSHA),
			  "consent never replaces an identity Apple still lists")
		check(stored(secrets) == existing, "an active existing identity is never replaced")
		check(attempt(secrets, listing([Data("other-bytes".utf8), installed], serials: ["OLD", "NEW"])) == .existingUnverified(storedSHA256: originalSHA),
			  "a listed serial with different bytes is ambiguous, not inactive")

		// Ambiguous inventories never prove revocation.
		let unverified = ZagSigningIdentityHandoffImport.Reason.existingUnverified(storedSHA256: originalSHA)
		check(attempt(secrets, nil, consent: originalSHA) == unverified, "a failed inventory request is never proof of revocation")
		check(attempt(secrets, listing([installed], complete: false), consent: originalSHA) == unverified,
			  "an incomplete or paged inventory is never proof of revocation")
		check(attempt(secrets, listing([installed], team: "OTHERTEAM1"), consent: originalSHA) == unverified,
			  "an inventory for a different team is never proof of revocation")
		check(attempt(secrets, listing([]), consent: originalSHA) == unverified,
			  "an empty inventory is never proof of revocation")
		check(attempt(secrets, listing([Data("unrelated".utf8)]), consent: originalSHA) == unverified,
			  "an inventory that does not list the incoming certificate is ambiguous")
		check(attempt(secrets, ZagCertificateInventory(team: team, certificates: [
				ZagDevelopmentCertificate(serialNumber: "X", name: "Zag", machineName: nil, expiresAt: expires, data: nil),
				ZagDevelopmentCertificate(serialNumber: "NEW", name: "Zag", machineName: nil, expiresAt: expires, data: installed)],
				complete: true), consent: originalSHA) == unverified,
			  "a row without a verified certificate makes the inventory ambiguous")
		check(stored(secrets) == existing, "ambiguous inventories leave the identity unchanged")

		// Proven inactive: consent still required and must match exactly.
		check(attempt(secrets, listing([installed])) == .existingInactive(storedSHA256: originalSHA),
			  "a revoked existing identity is reported as inactive without consent")
		check(stored(secrets) == existing, "an inactive identity is kept without explicit consent")
		check(attempt(secrets, listing([installed]), consent: String(repeating: "0", count: 64)) == .existingInactive(storedSHA256: originalSHA),
			  "consent for a different stored identity is refused")
		check(stored(secrets) == existing, "refused consent leaves the identity unchanged")

		let expiredIdentity = ZagSigningIdentity(serialNumber: "OLD", certificate: original, privateKey: Data(),
												 expiresAt: now.addingTimeInterval(-1), keySlot: "oldslot")
		check(attempt(store(expiredIdentity), nil) == .existingInactive(storedSHA256: originalSHA),
			  "an expired stored certificate is inactive by its own validity, even without an inventory")

		check(attempt(secrets, listing([installed]), consent: originalSHA) == nil, "consented replacement of an inactive identity succeeds")
		check(stored(secrets)?.certificate == installed && stored(secrets)?.keySlot != "oldslot",
			  "the installed certificate is adopted in a new key slot")
		check(stored(secrets, .supersededSigningKey) == existing, "the superseded identity is archived, not deleted")
		check(attempt(secrets, listing([installed])) == nil, "repeating the same transfer is idempotent")

		// A second, different superseded identity never overwrites the archive.
		let third = Data("third-certificate".utf8)
		let thirdIdentity = ZagSigningIdentity(serialNumber: "THIRD", certificate: third, privateKey: Data(), expiresAt: expires, keySlot: "thirdslot")
		try! secrets.save(JSONEncoder().encode(thirdIdentity), kind: .signingPrivateKey, account: account, team: team)
		check(attempt(secrets, listing([installed]), consent: ZagSigningIdentityHandoffImport.fingerprint(third))
			  == .existingInactive(storedSHA256: ZagSigningIdentityHandoffImport.fingerprint(third)),
			  "an existing archive of another identity is never overwritten")
		check(stored(secrets) == thirdIdentity && stored(secrets, .supersededSigningKey) == existing,
			  "a refused archive leaves both records intact")

		// Condition B, same certificate stored with an inline key.
		secrets = store(ZagSigningIdentity(serialNumber: "NEW", certificate: installed, privateKey: Data([1, 2, 3]), expiresAt: expires))
		check(attempt(secrets, listing([installed])) == .unmigrated, "an inline-key identity for the same certificate needs migration")

		// Condition C, independently: no identity, only a pending request.
		secrets = store(nil)
		let unresolved = ZagPendingSigningKey(request: Data([42]), privateKey: Data(), keySlot: "pending", startedAt: expires,
			attempts: 1, certificate: nil, submissionUnconfirmed: true, preserveAfterConflict: true)
		try! secrets.save(JSONEncoder().encode(unresolved), kind: .pendingSigningKey, account: account, team: team)
		check(attempt(secrets, listing([installed])) == .pendingRequest, "an unconfirmed certificate request is reported")
		check(stored(secrets) == nil, "an unresolved request blocks import without writing an identity")
		let issued = ZagPendingSigningKey(request: Data([42]), privateKey: Data(), keySlot: "pending", startedAt: expires,
			attempts: 1, certificate: .init(data: Data("issued".utf8), serialNumber: "ISSUED", expiresAt: expires), submissionUnconfirmed: false, preserveAfterConflict: true)
		try! secrets.save(JSONEncoder().encode(issued), kind: .pendingSigningKey, account: account, team: team)
		check(attempt(secrets, listing([installed])) == .pendingRequest, "an issued but unadopted request is reported")
		let retryable = ZagPendingSigningKey(request: Data([42]), privateKey: Data(), keySlot: "pending", startedAt: expires,
			attempts: 1, certificate: nil, submissionUnconfirmed: false, preserveAfterConflict: true)
		try! secrets.save(JSONEncoder().encode(retryable), kind: .pendingSigningKey, account: account, team: team)
		check(attempt(secrets, listing([installed])) == nil, "a cleanly refused request does not block import")

		// The device's own identity: kept only with its key verified on the device.
		func keep(_ secrets: MemorySecrets, _ inventory: ZagCertificateInventory?, keyMatches: Bool) -> ZagSigningIdentityHandoffImport.Outcome? {
			var installedKey = false
			let outcome = try? ZagSigningIdentityHandoffImport.commit(certificate: installed, serial: "NEW", expires: expires, scope: scope,
				store: secrets, inventory: inventory, now: now, keepsUsableExisting: true,
				storedKeyMatches: { _ in keyMatches }) { _ in installedKey = true }
			check(!installedKey || outcome == .imported, "keeping an identity never installs the transferred key")
			return outcome
		}
		secrets = store(existing)
		check(keep(secrets, listing([original, installed]), keyMatches: true) == .keptExisting(storedSHA256: originalSHA),
			  "an active device identity whose key is present is kept instead of refused")
		check(stored(secrets) == existing && stored(secrets, .supersededSigningKey) == nil,
			  "keeping writes nothing and archives nothing")
		check(keep(secrets, listing([original, installed]), keyMatches: false) == nil,
			  "without its private key the stored identity cannot sign, so the refusal stands")
		check(keep(secrets, listing([installed], complete: false), keyMatches: true) == nil,
			  "an unverified identity is never kept on the strength of an incomplete inventory")
		check(keep(secrets, listing([installed]), keyMatches: true) == nil,
			  "an identity Apple no longer lists is never kept as working")
		check(stored(secrets) == existing, "none of these attempts changes the stored identity")

		// Neither condition: empty store imports.
		check(attempt(store(nil), nil) == nil, "a device without an identity imports without needing an inventory")

		check(ZagSigningIdentityHandoffImport.Reason.existingActive(storedSHA256: originalSHA).code == "existing-identity-active"
			  && ZagSigningIdentityHandoffImport.Reason.existingInactive(storedSHA256: originalSHA).code == "existing-identity-inactive"
			  && unverified.code == "existing-identity-unverified" && unverified.storedActive == nil
			  && ZagSigningIdentityHandoffImport.Reason.unmigrated.code == "existing-identity-unmigrated"
			  && ZagSigningIdentityHandoffImport.Reason.pendingRequest.code == "pending-request",
			  "wire codes match Zag Loader's identity-rejection-v1 table")
	}

	static func pagingDetection() {
		func body(_ object: [String: Any]) -> Data { try! JSONSerialization.data(withJSONObject: object) }
		check(!ZagDeveloperServicesV1.isPaged(body(["data": [1, 2]]), count: 2), "an unpaged list is complete")
		check(ZagDeveloperServicesV1.isPaged(body(["data": [1], "links": ["next": "https://example.invalid/2"]]), count: 1),
			  "a next link marks the list incomplete")
		check(!ZagDeveloperServicesV1.isPaged(body(["data": [1], "links": ["next": NSNull()]]), count: 1), "a null next link is complete")
		check(ZagDeveloperServicesV1.isPaged(body(["data": [1], "meta": ["paging": ["total": 3]]]), count: 1),
			  "a larger paging total marks the list incomplete")
		check(ZagDeveloperServicesV1.isPaged(body(["data": [1], "meta": ["paging": ["total": "many"]]]), count: 1),
			  "an unreadable paging total is treated as incomplete")
		check(ZagDeveloperServicesV1.isPaged(Data("not json".utf8), count: 0), "an unreadable body is never complete")
	}
}
