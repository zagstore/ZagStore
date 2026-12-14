import Foundation
import CryptoKit

/// Apple's development certificate list for one team, as one read-only fetch
/// returned it. Absence from it proves nothing unless it is `complete`.
struct ZagCertificateInventory: Equatable, Sendable {
    let team: String
    let certificates: [ZagDevelopmentCertificate]
    /// The response was not paged or truncated and every row carried a
    /// verified DER certificate. Set only by the portal that fetched it.
    let complete: Bool
}

/// Account-scoped persistence after the caller has verified the live Personal
/// Team, running signer, device, and authenticated handoff.
enum ZagSigningIdentityHandoffImport {
    /// Why an import was refused. Each case has a distinct, non-destructive
    /// recovery; none is resolved by deleting the existing identity.
    enum Reason: Equatable, Sendable {
        /// A different identity is stored and Apple still lists its certificate.
        case existingActive(storedSHA256: String)
        /// A different identity is stored but Apple no longer lists its
        /// certificate (revoked or expired). Replaceable only with consent.
        case existingInactive(storedSHA256: String)
        /// A different identity is stored and Apple's list could not prove
        /// whether it is still active. Never replaceable.
        case existingUnverified(storedSHA256: String)
        /// The same certificate is stored with an inline key (older format).
        case unmigrated
        /// A certificate request is unresolved for this account and team.
        case pendingRequest

        /// Stable wire code shared with Zag Loader (`identity-rejection-v1`).
        var code: String {
            switch self {
            case .existingActive: "existing-identity-active"
            case .existingInactive: "existing-identity-inactive"
            case .existingUnverified: "existing-identity-unverified"
            case .unmigrated: "existing-identity-unmigrated"
            case .pendingRequest: "pending-request"
            }
        }

        var storedSHA256: String? {
            switch self {
            case .existingActive(let value), .existingInactive(let value), .existingUnverified(let value): value
            case .unmigrated, .pendingRequest: nil
            }
        }

        var storedActive: Bool? {
            switch self {
            case .existingActive: true
            case .existingInactive: false
            case .existingUnverified, .unmigrated, .pendingRequest: nil
            }
        }
    }

    enum Failure: Error, Equatable { case conflict(Reason) }

    enum StoredStatus: Equatable { case active, inactive, unknown }

    /// Whether a stored identity is still usable. Only two things prove it is
    /// not: its own certificate has expired, or a complete inventory for the
    /// same team, one that also lists the incoming certificate, does not list
    /// it. A failed, partial, paged, wrong-team or otherwise ambiguous list
    /// yields `.unknown`, never `.inactive`.
    static func status(of stored: ZagSigningIdentity, incoming: Data, inventory: ZagCertificateInventory?,
                       team: String, now: Date) -> StoredStatus {
        if stored.expiresAt <= now { return .inactive }
        guard let inventory, inventory.team == team, inventory.complete,
              inventory.certificates.allSatisfy({ $0.data != nil }),
              inventory.certificates.contains(where: { $0.data == incoming && $0.expiresAt > now })
        else { return .unknown }
        let serial = normalizedSerial(stored.serialNumber)
        let listed = inventory.certificates.filter {
            $0.data == stored.certificate || (!serial.isEmpty && normalizedSerial($0.serialNumber) == serial)
        }
        if listed.isEmpty { return .inactive }
        // Listed by serial with different bytes, or listed as expired while our
        // copy is not: contradictory, so not proof of anything.
        guard listed.allSatisfy({ $0.data == stored.certificate }) else { return .unknown }
        return listed.contains(where: { $0.expiresAt > now }) ? .active : .unknown
    }

    private static func normalizedSerial(_ value: String) -> String {
        let hex = value.uppercased().filter(\.isHexDigit)
        let trimmed = hex.drop(while: { $0 == "0" })
        return String(trimmed)
    }

    static func fingerprint(_ certificate: Data) -> String {
        SHA256.hash(data: certificate).map { String(format: "%02x", $0) }.joined()
    }

    /// - Parameters:
    ///   - inventory: Apple's certificate list for the team, already fetched by
    ///     the caller. Only used to classify a conflict; nil when unavailable.
    ///   - replaceInactiveSHA256: the stored identity the user explicitly agreed
    ///     to supersede. It must match exactly and must be proven inactive.
    ///     The superseded record is archived, never deleted, and its key slot
    ///     is left untouched.
    enum Outcome: Equatable {
        /// The transferred identity is stored (or was already the stored one).
        case imported
        /// The device already holds its own different identity for this exact
        /// Apple ID and team, Apple lists it as active in a complete inventory
        /// and its private key is in this device's Keychain. It is kept and
        /// nothing is written: it can sign, so refusing setup helps no one.
        case keptExisting(storedSHA256: String)
    }

    @discardableResult
    static func commit(certificate: Data, serial: String, expires: Date, scope: ZagSigningScope,
                       store: any ZagFreeAccountSecretStore, inventory: ZagCertificateInventory? = nil,
                       replaceInactiveSHA256: String? = nil, now: Date = .now,
                       keepsUsableExisting: Bool = false,
                       storedKeyMatches: (ZagSigningIdentity) -> Bool = { _ in false },
                       installKey: (String?) throws -> Void) throws -> Outcome {
        let account = scope.accountID
        let team = scope.teamID
        var current = try store.load(.signingPrivateKey, account: account, team: team)
            .map { try JSONDecoder().decode(ZagSigningIdentity.self, from: $0) }
        var superseding: ZagSigningIdentity?
        if let stored = current {
            if stored.certificate == certificate {
                guard stored.keyIsInKeychain else { throw Failure.conflict(.unmigrated) }
            } else {
                let storedSHA256 = fingerprint(stored.certificate)
                switch status(of: stored, incoming: certificate, inventory: inventory, team: team, now: now) {
                case .active:
                    // Only with the key verified on this device; otherwise the
                    // stored identity cannot sign and the refusal stands.
                    if keepsUsableExisting, stored.keyIsInKeychain, storedKeyMatches(stored) {
                        return .keptExisting(storedSHA256: storedSHA256)
                    }
                    throw Failure.conflict(.existingActive(storedSHA256: storedSHA256))
                case .unknown: throw Failure.conflict(.existingUnverified(storedSHA256: storedSHA256))
                case .inactive:
                    guard let consent = replaceInactiveSHA256,
                          consent.utf8.count == storedSHA256.utf8.count,
                          consent == storedSHA256 else {
                        throw Failure.conflict(.existingInactive(storedSHA256: storedSHA256))
                    }
                }
                superseding = stored
                current = nil
            }
        }
        if let data = try store.load(.pendingSigningKey, account: account, team: team) {
            let pending = try JSONDecoder().decode(ZagPendingSigningKey.self, from: data)
            // A known 7460 refusal leaves a retryable journal. Preserve it.
            guard pending.certificate == nil, pending.submissionUnconfirmed != true else {
                throw Failure.conflict(.pendingRequest)
            }
        }
        if let superseding {
            // Keep one archived record. A different archive is never overwritten.
            let archived = try JSONEncoder().encode(superseding)
            if let existing = try store.load(.supersededSigningKey, account: account, team: team) {
                guard existing == archived else {
                    throw Failure.conflict(.existingInactive(storedSHA256: fingerprint(superseding.certificate)))
                }
            } else {
                try store.save(archived, kind: .supersededSigningKey, account: account, team: team)
            }
        }
        // A stable slot permits retry after key import but before metadata
        // commit. The Keychain helper checks possession even for duplicates.
        let slotFingerprint = SHA256.hash(data: certificate).prefix(8).map { String(format: "%02x", $0) }.joined()
        let slot = current == nil ? slotFingerprint : current?.keySlot
        try installKey(slot)
        let identity = ZagSigningIdentity(serialNumber: serial, certificate: certificate, privateKey: Data(),
                                          expiresAt: expires, keySlot: slot)
        if current != identity {
            try store.save(JSONEncoder().encode(identity), kind: .signingPrivateKey, account: account, team: team)
        }
        return .imported
    }
}
