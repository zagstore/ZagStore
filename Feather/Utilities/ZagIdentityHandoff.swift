#if os(iOS) && canImport(ZagAppleAuth) && ZAG_ZSIGN_STRICT
import SwiftUI
import CryptoKit

@MainActor
final class ZagIdentityHandoff: ObservableObject {
    typealias Envelope = ZagIdentityHandoffEnvelope

    enum Failure: LocalizedError {
        case context, responseMissing, conflict, certificate, storage
        var errorDescription: String? {
            switch self {
            case .context: "Activate the original Apple ID, complete installation pairing, and open the Personal Team copy on this \(ZagDeviceWording.noun)."
            case .responseMissing: "The Mac has not delivered the response yet. Keep this screen open and try again."
            case .conflict: "This account already has a different signing identity or an unresolved certificate request."
            case .certificate: "Apple did not confirm the running certificate for this Personal Team."
            case .storage: "Zag Store could not verify or securely store the identity. Check pairing and your Apple session, then start a new transfer."
            }
        }
    }

    private struct Pending {
        let key: Curve25519.KeyAgreement.PrivateKey
        let bytes: Data
        let token: ZagPersistedDeveloperToken
    }

    private struct Context {
        let token: ZagPersistedDeveloperToken
        let device: ZagPairedDeviceIdentity?
        let udid: String
        let bundle: String
        let team: String
        let signer: Data
        let serial: String
        let certificateExpiry: Date
    }

    private var pending: Pending?
    private var generation = UUID()
    @Published private(set) var code: String?
    /// The device kept its own valid identity instead of the transferred one.
    @Published private(set) var identityKept = false
    @Published private(set) var busy = false
    @Published private(set) var message: String?
    @Published private(set) var identityImported = false
    @Published private(set) var identityVerified = false
    @Published private(set) var setupAcknowledged = false
    @Published private(set) var accountTransferFailure: String?
    /// Why the last identity was refused, for presentation and the Mac.
    @Published private(set) var rejection: Rejection?

    static let rejectionCapability = "identity-rejection-v1"
    static let keptCapability = "identity-kept-v1"
    static let replacementCapability = "identity-replacement-retry-v1"

    private struct InactiveReplacementApproval {
        let bootstrapID: String
        let scope: ZagSigningScope
        let storedSHA256: String
        let certificate: Data
    }

    /// A specific, non-destructive reason. Codes are shared with Zag Loader.
    struct Rejection: Equatable {
        let code: String
        let storedSHA256: String?
        let storedActive: Bool?

        init(code: String, storedSHA256: String? = nil, storedActive: Bool? = nil) {
            self.code = code
            self.storedSHA256 = storedSHA256
            self.storedActive = storedActive
        }

        init(_ reason: ZagSigningIdentityHandoffImport.Reason) {
            self.init(code: reason.code, storedSHA256: reason.storedSHA256, storedActive: reason.storedActive)
        }

        var message: String {
            switch code {
            case "existing-identity-active":
                "Zag Store already uses a different signing certificate for this Apple ID, and Apple still lists it. Use the computer that holds that certificate, or import its PKCS#12 export in Zag Loader. Without it, revoke the older certificate in Zag Loader's Manage Certificates, then retry Signing Setup and confirm the replacement here. Nothing was changed."
            case "existing-identity-unverified":
                "Zag Store holds a different signing certificate and could not confirm with Apple whether it is still active. Nothing was changed. Check the connection and retry Signing Setup."
            case "existing-identity-inactive":
                "Zag Store still holds an older signing identity whose certificate Apple no longer lists. You can replace it with the certificate this copy was installed with. The older record is kept."
            case "existing-identity-unmigrated":
                "This certificate is stored in an older format. Open Settings to complete the signing identity migration, then retry Signing Setup."
            case "pending-request":
                "A certificate request for this Apple ID is still unresolved. Let it finish or cancel it, then retry Signing Setup."
            case "pending-install":
                "This copy has an unfinished installation record. Open Zag Store until the installation is confirmed, then retry Signing Setup."
            default:
                "This copy is recorded for a different Apple ID or Personal Team. Sign in with the Apple ID that installed it."
            }
        }

        /// Only the fields above plus the SHA-256 of the request this answers,
        /// so the refusal cannot be replayed against another request. No
        /// identifiers, tokens or keys.
        func wire(request: Data) -> Data {
            var fields: [String: Any] = ["code": code,
                                         "request": SHA256.hash(data: request).map { String(format: "%02x", $0) }.joined()]
            if let storedSHA256 { fields["stored"] = storedSHA256 }
            if let storedActive { fields["storedActive"] = storedActive }
            return (try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys])) ?? Data()
        }
    }

    /// Consent to supersede one specific inactive identity, valid briefly and
    /// for the next transfer of this account and team only.
    private struct ReplacementConsent: Codable {
        let scope: String
        let storedSHA256: String
        let expires: TimeInterval
    }
    private static let consentKey = "ZagStore.identityReplacementConsent"

    func consentToReplaceInactive(scope: ZagSigningScope, storedSHA256: String) {
        let consent = ReplacementConsent(scope: scope.description + scope.accountID.uuidString, storedSHA256: storedSHA256,
                                         expires: Date().timeIntervalSince1970 + 900)
        UserDefaults.standard.set(try? JSONEncoder().encode(consent), forKey: Self.consentKey)
    }

    private static func takeConsent(scope: ZagSigningScope) -> String? {
        guard let data = UserDefaults.standard.data(forKey: consentKey),
              let consent = try? JSONDecoder().decode(ReplacementConsent.self, from: data),
              consent.scope == scope.description + scope.accountID.uuidString,
              consent.expires > Date().timeIntervalSince1970 else { return nil }
        return consent.storedSHA256
    }

    private static func clearConsent() { UserDefaults.standard.removeObject(forKey: consentKey) }

    /// The scope of the last refused import, so the view can record consent.
    private(set) var rejectedScope: ZagSigningScope?

    static func file(_ path: String) throws -> URL {
        let directories: [(String, FileManager.SearchPathDirectory)] = [
            ("Documents/", .documentDirectory), ("Library/Caches/", .cachesDirectory),
        ]
        guard let (prefix, directory) = directories.first(where: { path.hasPrefix($0.0) }) else { throw Envelope.Failure.invalid }
        return try FileManager.default.url(for: directory, in: .userDomainMask, appropriateFor: nil, create: false)
            .appendingPathComponent(String(path.dropFirst(prefix.count)))
    }

    static func read(_ path: String, limit: Int) throws -> Data {
        let input = try FileHandle(forReadingFrom: file(path))
        defer { try? input.close() }
        let bytes = try input.read(upToCount: limit + 1) ?? Data()
        guard bytes.count <= limit else { throw Envelope.Failure.invalid }
        return bytes
    }

    /// Presentation only. Do not consume a new request until the old sheet
    /// has dismissed and its transfer files have been cleaned up.
    static func hasNewBootstrap(after current: Envelope.Bootstrap) -> Bool {
        guard let bytes = try? read(Envelope.bootstrapPath, limit: Envelope.maxSize),
              let next = try? JSONDecoder().decode(Envelope.Bootstrap.self, from: bytes),
              next.id != current.id, next.bundle == current.bundle,
              (try? next.validate()) != nil else { return false }
        return true
    }

    static func takeBootstrap() -> Envelope.Bootstrap? {
        guard let bundle = Bundle.main.bundleIdentifier, bundle.hasPrefix("app.zagstore.ios."),
              let url = try? file(Envelope.bootstrapPath),
              let data = try? read(Envelope.bootstrapPath, limit: Envelope.maxSize),
              let setup = try? JSONDecoder().decode(Envelope.Bootstrap.self, from: data),
              (try? FileManager.default.removeItem(at: url)) != nil,
              setup.bundle == bundle, (try? setup.validate()) != nil else { return nil }
        return setup
    }

    func cancel() {
        generation = UUID()
        pending = nil
        code = nil
        for path in [Envelope.requestPath, Envelope.responsePath, Envelope.setupRequestPath, Envelope.setupResponsePath] {
            if let url = try? Self.file(path) { try? FileManager.default.removeItem(at: url) }
        }
    }

    private func context(bootstrap: Envelope.Bootstrap? = nil) async throws -> Context {
        guard let account = try ZagNativeAppleIDs.shared.catalog().activeID,
              let token = ZagNativeAppleIDs.shared.connectedToken(account),
              let bundle = Bundle.main.bundleIdentifier, let executable = Bundle.main.executableURL,
              let profile = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision") else { throw Failure.context }
        // A trusted desktop bootstrap is scoped to the exact USB installation.
        // It can establish key-import evidence without creating local pairing.
        // Only the paired path may establish renewable installation ownership.
        let device: ZagPairedDeviceIdentity?
        let udid: String
        let checkInventory: ((String?) -> Bool)?
        if let bootstrap, !ZagRPPairingCore.shared.hasSavedPairing {
            try bootstrap.validate()
            guard bootstrap.bundle == bundle,
                  try Envelope.scope(account: token.accountID, team: bootstrap.team) == bootstrap.keyScope
            else { throw Failure.context }
            device = nil
            udid = bootstrap.udid
            checkInventory = nil
        } else {
            let (paired, installed) = try await ZagRPPairingCore.shared.signingDeviceInventory()
            device = paired
            udid = paired.udid
            checkInventory = { signerName in
                guard let app = installed[bundle], let signerName else { return false }
                return app.version == Bundle.main.version
                    && app.build == Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
                    && app.signerIdentity == signerName
            }
        }
        let evidence = try await Task.detached(priority: .utility) {
            let data = try Data(contentsOf: executable, options: .mappedIfSafe)
            guard let signers = ZagCodeSignatureInspection.signerCertificates(in: data),
                  let signer = signers.first, signers.allSatisfy({ $0 == signer }),
                  let certificate = ZagCertificateInspection(der: signer),
                  let team = certificate.organizationalUnit, bundle == "app.zagstore.ios." + team,
                  certificate.expiresAt > .now,
                  let entitlements = try ZagNativeAccountInstall.runningComponents(certificate: signer)[bundle]
            else { throw Failure.context }
            let component = ZagNativeInstalledProfiles.Component(originalBundleIdentifier: "app.zagstore.ios",
                bundleIdentifier: bundle, uuid: "", expiresAt: .distantPast, signedEntitlements: entitlements)
            _ = try ZagProfileOnlyRenewal.validate(Data(contentsOf: profile), component: component, team: team,
                certificate: signer, udid: udid)
            return (signer, team, certificate.serialNumber, certificate.expiresAt, certificate.commonName)
        }.value
        if let checkInventory {
            guard checkInventory(evidence.4), ZagRPPairingCore.shared.pairedIdentity == device else { throw Failure.context }
        } else {
            guard let bootstrap, (try? bootstrap.validate()) != nil,
                  bootstrap.team == evidence.1, bootstrap.certificate == evidence.0,
                  !ZagRPPairingCore.shared.hasSavedPairing else { throw Failure.context }
        }
        guard try ZagNativeAppleIDs.shared.catalog().activeID == account,
              ZagNativeAppleIDs.shared.connectedToken(account) == token else { throw Failure.context }
        return Context(token: token, device: device, udid: udid, bundle: bundle, team: evidence.1, signer: evidence.0,
                       serial: evidence.2, certificateExpiry: evidence.3)
    }

    private struct DesktopAccountCredential: Decodable {
        let token: ZagPersistedDeveloperToken
        let email: String?
        /// v2: the desktop authentication identity Apple bound the token to.
        let identity: Data?
    }

    /// The Mac has already authenticated and obtained explicit consent.
    /// Challenge it through the same private USB container and verify the
    /// candidate with Apple's read-only APIs before any account activation.
    func receiveDesktopAccount(_ bootstrap: Envelope.Bootstrap) async -> UUID? {
        let attempt = generation
        accountTransferFailure = nil
        var stage = "Bootstrap validation"
        // Sanitised AT04 detail for the Apple validation stages (categories,
        // HTTP status and Apple result code only; see ZagAccountTransferDiagnosis).
        var portal: ZagNativeDeveloperPortal?
        var diagnosis: ZagAccountTransferDiagnosis?
        var identityTransferred: Bool?
        let v2 = (bootstrap.accountTransferVersion ?? 1) >= Envelope.accountTransferVersion
        defer {
            if generation == attempt, !Task.isCancelled, let failure = accountTransferFailure {
                ZagLogger.shared.warning("Signing Setup", failure)
            }
        }
        do {
            try bootstrap.validate()
            guard bootstrap.accountTransfer == true,
                  Bundle.main.object(forInfoDictionaryKey: "ZagDesktopAccountBootstrap") as? Bool == true else {
                accountTransferFailure = "AT01: Desktop account transfer not enabled for this setup."
                return nil
            }
            stage = "Account library eligibility"
            // Other Apple IDs stay as they are; a signed-out identity is
            // never resurrected (enforced again by the import itself).
            guard (try ZagNativeAppleIDs.shared.catalog()).pendingSignOuts?.isEmpty != false else {
                accountTransferFailure = "AT02: Finish signing out of the Apple ID being removed, then retry setup."
                return nil
            }
            stage = "Installed bundle and profile availability"
            guard
                  let bundle = Bundle.main.bundleIdentifier, bundle == bootstrap.bundle,
                  let executable = Bundle.main.executableURL,
                  let profile = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision")
            else {
                accountTransferFailure = "AT03: Installed bundle or provisioning profile unavailable."
                return nil
            }
            stage = "Installed signing evidence"
            let certificate = bootstrap.certificate, team = bootstrap.team, udid = bootstrap.udid
            try await Task.detached(priority: .utility) {
                let data = try Data(contentsOf: executable, options: .mappedIfSafe)
                guard let signers = ZagCodeSignatureInspection.signerCertificates(in: data),
                      !signers.isEmpty, signers.allSatisfy({ $0 == certificate }),
                      let inspected = ZagCertificateInspection(der: certificate),
                      inspected.organizationalUnit == team, inspected.expiresAt > .now,
                      let entitlements = try ZagNativeAccountInstall.runningComponents(certificate: certificate)[bundle]
                else { throw Failure.context }
                let component = ZagNativeInstalledProfiles.Component(originalBundleIdentifier: "app.zagstore.ios",
                    bundleIdentifier: bundle, uuid: "", expiresAt: .distantPast, signedEntitlements: entitlements)
                _ = try ZagProfileOnlyRenewal.validate(Data(contentsOf: profile), component: component,
                    team: team, certificate: certificate, udid: udid)
            }.value
            guard generation == attempt, !Task.isCancelled else { return nil }
            try bootstrap.validate()
            stage = "Account request creation"
            let key = Curve25519.KeyAgreement.PrivateKey()
            let request = Envelope.Request(protocolVersion: 1, nonce: UUID(),
                expires: bootstrap.expires, recipient: key.publicKey.rawRepresentation, udid: udid,
                bundle: bundle, team: team, keyScope: bootstrap.keyScope, certificate: certificate)
            try bootstrap.check(request)
            let bytes = try JSONEncoder().encode(request)
            let requestURL = try Self.file(Envelope.setupRequestPath)
            let responseURL = try Self.file(Envelope.setupResponsePath)
            defer {
                try? FileManager.default.removeItem(at: requestURL)
                try? FileManager.default.removeItem(at: responseURL)
            }
            try bootstrap.wrap(bytes, label: v2 ? Envelope.accountRequestV2Label : "account-request")
                .write(to: requestURL, options: [.atomic, .completeFileProtection])
            stage = "Waiting for desktop account response"
            ZagLogger.shared.info("Signing Setup", "Account transfer request prepared | protocol=\(v2 ? 2 : 1)")
            let wireLimit = v2 ? Envelope.maxAccountWireSize : Envelope.maxWireSize
            let responseLimit = v2 ? Envelope.maxAccountResponse : Envelope.maxSize
            while generation == attempt, !Task.isCancelled, (try? bootstrap.validate()) != nil {
                if let wire = try? Self.read(Envelope.setupResponsePath, limit: wireLimit),
                   let response = try? bootstrap.unwrap(wire, label: "account-response", limit: responseLimit, wireLimit: wireLimit) {
                    stage = "Encrypted account response validation"
                    var clear = try Envelope.open(response, request: bytes, recipient: key,
                                                  limit: v2 ? Envelope.maxAccountPayload : 4096, responseLimit: responseLimit)
                    defer { clear.resetBytes(in: clear.startIndex..<clear.endIndex) }
                    let credential = try JSONDecoder().decode(DesktopAccountCredential.self, from: clear)
                    let token = credential.token
                    stage = "Developer token expiry and account scope"
                    guard token.expiresAtMs > 0, token.isUsable(at: .now),
                          try Envelope.scope(account: token.accountID, team: team) == bootstrap.keyScope
                    else { throw Failure.context }
                    // Apple binds the token to the identity that authenticated it
                    // and rejects it from any other (resultCode 1100). Validate
                    // and keep it with the desktop identity when the Mac sent it.
                    let identity = try credential.identity.map { data -> Data in
                        stage = "Desktop authentication identity"
                        guard let valid = ZagAppleAuthMachine.transferredIdentity(data) else { throw Failure.context }
                        return valid
                    }
                    identityTransferred = identity != nil
                    let staging = "transfer-\(bootstrap.id)"
                    defer { if identity != nil { try? ZagAppleAuthMachineStore().delete(scope: staging) } }
                    let machine: ZagAppleAuthMachine
                    if let identity {
                        try ZagAppleAuthMachineStore().save(identity, scope: staging)
                        machine = .transferValidation(scope: staging)
                        ZagLogger.shared.info("Signing Setup", "Desktop authentication identity received")
                    } else {
                        stage = "On-device Apple authentication profile"
                        machine = ZagAppleAuthMachine.nativeAccount()
                        let provisionedNow = !(await machine.isProvisioned())
                        if provisionedNow {
                            _ = try await machine.anisetteHeaders(allowProvisioning: true)
                        }
                        ZagLogger.shared.info("Signing Setup", "Desktop sent no authentication identity; on-device profile "
                            + (provisionedNow ? "provisioned for this transfer" : "already provisioned"))
                    }
                    let validator = ZagNativeDeveloperPortal(transport: ZagNativeDeveloperPortal.transport(), headers: {
                        let headers = try await machine.candidateDeveloperHeaderResult(token).get()
                        return ZagAccountTransferDiagnosis.desktopCompatibleHeaders(headers)
                    }, consent: ZagDenyingMutationConsent(), maxRequests: 16)
                    portal = validator
                    stage = "Apple Personal Team validation"
                    let teams = try await validator.teams()
                    guard ZagNativeDeveloperTeam.personalTeam(in: teams, expectedID: team) != nil else {
                        diagnosis = ZagAccountTransferDiagnosis.teamFault(teams.map {
                            .init(teamID: $0.teamID, status: $0.status, membership: $0.type, isPersonal: $0.isPersonalTeam)
                        }, expectedID: team) ?? .unclassified
                        throw Failure.certificate
                    }
                    stage = "Apple certificate inventory validation"
                    let certificates = try await validator.certificates(team: team)
                    guard certificates.contains(where: { $0.data == certificate && $0.expiresAt > .now }),
                          generation == attempt, !Task.isCancelled else { throw Failure.certificate }
                    try bootstrap.validate()
                    stage = "Secure account storage"
                    let id = try ZagNativeAppleIDs.shared.importValidatedDesktopToken(token, email: credential.email,
                        teams: teams.map(\.signingTeam), identity: identity)
                    ZagLogger.shared.info("Signing Setup", "Desktop Apple ID validated and stored")
                    return id
                }
                try await Task.sleep(nanoseconds: 1_000_000_000)
            }
        } catch {
            // Fixed stage labels only: never log credentials, Apple response
            // bodies, identifiers, raw error descriptions or tokens.
            if generation == attempt, !Task.isCancelled {
                if let portal, diagnosis == nil, !(error is Failure),
                   ["Apple Personal Team validation", "Apple certificate inventory validation"].contains(stage) {
                    diagnosis = .classify(error, lastFailure: portal.lastFailureReason)
                }
                var detail = diagnosis.map { " \($0.summary)." } ?? ""
                if case .sessionRejected? = diagnosis, identityTransferred == false {
                    detail += " This Zag Loader sent the Apple ID without the identity it signed in with. Update Zag Loader and retry Signing Setup."
                }
                accountTransferFailure = "AT04: \(stage) failed.\(detail) The installed app is unaffected; only the Apple ID transfer failed."
            }
            return nil
        }
        if generation == attempt, !Task.isCancelled {
            accountTransferFailure = "AT05: \(stage) expired."
        }
        return nil
    }

    func verifyExisting(_ bootstrap: Envelope.Bootstrap) async -> Bool {
        guard ZagRPPairingCore.shared.hasSavedPairing else { return false }
        do {
            let attempt = generation
            guard let account = try ZagNativeAppleIDs.shared.catalog().activeID,
                  let token = ZagNativeAppleIDs.shared.connectedToken(account),
                  try Envelope.scope(account: token.accountID, team: bootstrap.team) == bootstrap.keyScope,
                  let raw = try ZagNativeAccountInstall.secrets.load(.signingPrivateKey, account: account, team: bootstrap.team)
            else { return false }
            let identity = try JSONDecoder().decode(ZagSigningIdentity.self, from: raw)
            let keys = ZagKeychainSigningKeyFactory(keys: .init(namespace: ZagNativeAccountInstall.namespace))
            guard identity.certificate == bootstrap.certificate,
                  keys.check(certificate: identity.certificate, privateKey: identity.privateKey,
                             account: account, team: bootstrap.team, keySlot: identity.keySlot) != .mismatch
            else { return false }
            let context = try await context()
            guard generation == attempt, context.token == token,
                  context.udid.caseInsensitiveCompare(bootstrap.udid) == .orderedSame,
                  context.bundle == bootstrap.bundle, context.team == bootstrap.team, context.signer == bootstrap.certificate
            else { return false }
            try await ZagNativeAccountInstall.verifyRunningInstallation()
            guard generation == attempt,
                  !Task.isCancelled,
                  ZagNativeAppleIDs.shared.connectedToken(account) == token,
                  ZagRPPairingCore.shared.pairedIdentity == context.device else { return false }
            let proof = try bootstrap.wrap(Data(SHA256.hash(data: bootstrap.certificate)), label: "existing")
            try proof.write(to: Self.file(Envelope.acknowledgementPath), options: [.atomic, .completeFileProtection])
            setupAcknowledged = true
            identityVerified = true
            message = "Signing identity is already verified for this installation."
            return true
        } catch {
            return false
        }
    }

    /// Explicitly leave signing setup without claiming identity import.
    /// The Mac must have advertised the extension. Pairing still requires
    /// its own separate request, consent and authenticated verification.
    func continueWithPairing(_ bootstrap: Envelope.Bootstrap) throws {
        guard !busy, bootstrap.pairingTransfer == 1,
              bootstrap.pairingCapabilities?.contains(ZagPairingHandoff.independentCapability) == true else {
            throw Failure.context
        }
        let proof = try bootstrap.wrap(Data(), label: "pairing-only")
        cancel()
        try proof.write(to: Self.file(Envelope.acknowledgementPath), options: [.atomic, .completeFileProtection])
    }

    func cancelSetup(_ bootstrap: Envelope.Bootstrap) {
        cancel()
        if let proof = try? bootstrap.wrap(Data(), label: "cancelled"),
           let url = try? Self.file(Envelope.acknowledgementPath) {
            try? proof.write(to: url, options: [.atomic, .completeFileProtection])
        }
    }

    @discardableResult
    func prepare(bootstrap: Envelope.Bootstrap? = nil) async -> Bool {
        await prepare(bootstrap: bootstrap, replacementRequest: false)
    }

    private func prepare(bootstrap: Envelope.Bootstrap?, replacementRequest: Bool) async -> Bool {
        guard !busy else {
            message = "Another signing operation is still active. Resume Signing Setup on your computer."
            return false
        }
        busy = true
        defer { busy = false }
        cancel()
        let attempt = generation
        message = nil
        identityImported = false
        identityKept = false
        identityVerified = false
        setupAcknowledged = false
        do {
            let context = try await context(bootstrap: bootstrap)
            guard generation == attempt, !Task.isCancelled else { return false }
            let key = Curve25519.KeyAgreement.PrivateKey()
            let request = Envelope.Request(protocolVersion: 1, nonce: UUID(),
                expires: min(bootstrap?.expires ?? .infinity, Date().timeIntervalSince1970 + Envelope.lifetime),
                recipient: key.publicKey.rawRepresentation, udid: context.udid, bundle: context.bundle, team: context.team,
                keyScope: try Envelope.scope(account: context.token.accountID, team: context.team), certificate: context.signer)
            try request.validate()
            let bytes = try JSONEncoder().encode(request)
            if let bootstrap {
                try bootstrap.check(request)
                try bootstrap.wrap(bytes, label: replacementRequest ? "replacement-request" : "request").write(to: Self.file(Envelope.setupRequestPath),
                                                                  options: [.atomic, .completeFileProtection])
            } else {
                try bytes.write(to: Self.file(Envelope.requestPath), options: [.atomic, .completeFileProtection])
                code = Envelope.code(bytes)
            }
            pending = Pending(key: key, bytes: bytes, token: context.token)
            return true
        } catch {
            guard generation == attempt, !Task.isCancelled else { return false }
            message = (error as? Failure)?.localizedDescription ?? Failure.context.localizedDescription
            ZagLogger.shared.warning("Signing Setup", "Identity request preparation failed")
            return false
        }
    }

    func accept(bootstrap: Envelope.Bootstrap? = nil, authenticatedResponse: Data? = nil) async {
        await accept(bootstrap: bootstrap, authenticatedResponse: authenticatedResponse, replacement: nil)
    }

    /// The user approved exactly one inactive identity within this setup.
    /// Request a new nonce and recipient key; never retain decrypted key bytes.
    func retryInactive(bootstrap: Envelope.Bootstrap) async {
        guard !busy, !Task.isCancelled,
              bootstrap.identityCapabilities?.contains(Self.replacementCapability) == true,
              (try? bootstrap.validate()) != nil,
              let refusal = rejection, refusal.code == "existing-identity-inactive",
              refusal.storedActive == false, let stored = refusal.storedSHA256,
              let scope = rejectedScope else { return }
        let approval = InactiveReplacementApproval(bootstrapID: bootstrap.id, scope: scope,
                                                  storedSHA256: stored, certificate: bootstrap.certificate)
        guard await prepare(bootstrap: bootstrap, replacementRequest: true), !Task.isCancelled else { return }
        let attempt = generation
        let deadline = min(bootstrap.expires, Date().timeIntervalSince1970 + 90)
        while generation == attempt, !Task.isCancelled, Date().timeIntervalSince1970 < deadline,
              (try? bootstrap.validate()) != nil {
            if let wire = try? Self.read(Envelope.setupResponsePath, limit: Envelope.maxWireSize),
               (try? bootstrap.unwrap(wire, label: "response")) != nil {
                await accept(bootstrap: bootstrap, authenticatedResponse: wire, replacement: approval)
                return
            }
            do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { return }
        }
        guard generation == attempt, !Task.isCancelled else { return }
        cancel()
        message = "The automatic replacement retry expired. Retry Signing Setup on the computer. Nothing was removed."
    }

    private func accept(bootstrap: Envelope.Bootstrap?, authenticatedResponse: Data?,
                        replacement: InactiveReplacementApproval?) async {
        guard !busy, !Task.isCancelled, let pending else { return }
        busy = true
        defer { busy = false }
        message = nil
        identityImported = false
        identityKept = false
        identityVerified = false
        setupAcknowledged = false
        rejection = nil
        do {
            let response: Data
            if let bootstrap, let authenticatedResponse {
                response = try bootstrap.unwrap(authenticatedResponse, label: "response")
            } else {
                let url = try Self.file(Envelope.responsePath)
                guard FileManager.default.fileExists(atPath: url.path) else { throw Failure.responseMissing }
                response = try Self.read(Envelope.responsePath, limit: Envelope.maxSize)
            }
            // Consume before import. Interrupted transfers need a new challenge.
            cancel()
            let attempt = generation
            let (importedWithoutPairing, keptSHA256) = try await ZagNativeAccountInstall.withExclusiveOperation { () async throws -> (Bool, String?) in
                let context = try await context(bootstrap: bootstrap)
                guard context.token == pending.token else { throw Failure.context }
                let request = try Envelope.decodeRequest(pending.bytes)
                try bootstrap?.check(request)
                try request.checkBinding(device: context.udid, bundle: context.bundle, team: context.team,
                    scope: Envelope.scope(account: context.token.accountID, team: context.team), certificate: context.signer)
                let account = context.token.nativeAccountID
                let scope = ZagSigningScope(accountID: account, teamID: context.team)
                rejectedScope = scope
                if let replacement {
                    guard let bootstrap, bootstrap.id == replacement.bootstrapID,
                          scope == replacement.scope, context.signer == replacement.certificate,
                          bootstrap.certificate == replacement.certificate else { throw Failure.context }
                }
                if let entry = ZagNativeAppInventory.entry(bundleIdentifier: context.bundle) {
                    guard entry.pendingInstall == nil else { throw RejectedImport(rejection: Rejection(code: "pending-install")) }
                    guard entry.installation.record.owner?.scope == scope else {
                        throw RejectedImport(rejection: Rejection(code: "different-owner"))
                    }
                }
                let portal = ZagNativeAccountInstall.portal(token: context.token, consent: ZagDenyingMutationConsent(), maxRequests: 16)
                let teams = try await portal.teams()
                guard ZagNativeDeveloperTeam.personalTeam(in: teams, expectedID: context.team) != nil else { throw Failure.certificate }
                let inventory = try await portal.certificateInventory(team: context.team)
                let certificates = inventory.certificates
                guard generation == attempt, !Task.isCancelled,
                      certificates.contains(where: { $0.data == context.signer && $0.expiresAt > .now }),
                      try ZagNativeAppleIDs.shared.catalog().activeID == account,
                      ZagNativeAppleIDs.shared.connectedToken(account) == context.token,
                      (context.device == nil ? !ZagRPPairingCore.shared.hasSavedPairing
                                             : ZagRPPairingCore.shared.pairedIdentity == context.device)
                else { throw Failure.certificate }
                try bootstrap?.validate()
                var key = try Envelope.open(response, request: pending.bytes, recipient: pending.key)
                defer { key.resetBytes(in: key.startIndex..<key.endIndex) }
                try ZagNativeAppleIDs.shared.storeTeams(teams.map(\.signingTeam), for: account)
                let keys = ZagKeychainSigningKeys(namespace: ZagNativeAccountInstall.namespace)
                // Apple's list only classifies a conflict. Absence proves
                // inactivity only when the list is complete for this team.
                let possession = ZagKeychainSigningKeyFactory(keys: keys)
                let outcome: ZagSigningIdentityHandoffImport.Outcome
                do {
                    outcome = try ZagSigningIdentityHandoffImport.commit(certificate: context.signer, serial: context.serial,
                        expires: context.certificateExpiry, scope: scope, store: ZagNativeAccountInstall.secrets,
                        inventory: inventory, replaceInactiveSHA256: replacement?.storedSHA256 ?? Self.takeConsent(scope: scope),
                        keepsUsableExisting: true,
                        storedKeyMatches: { stored in
                            if case .matches = possession.check(certificate: stored.certificate, privateKey: Data(),
                                                                account: account, team: context.team, keySlot: stored.keySlot) { return true }
                            return false
                        }) { slot in
                        try keys.importHandoff(key, certificate: context.signer, account: account, team: context.team, slot: slot)
                    }
                    Self.clearConsent()
                } catch ZagSigningIdentityHandoffImport.Failure.conflict(let reason) {
                    throw RejectedImport(rejection: Rejection(reason))
                }
                if case .keptExisting(let stored) = outcome { return (context.device == nil, stored) }
                return (context.device == nil, nil)
            }
            guard generation == attempt else { return }
            if let keptSHA256 {
                // The device's own identity for this Apple ID stays in use. This
                // copy is still signed with the computer's certificate, so it is
                // not self-renewable here: never reported as verified.
                identityKept = true
                message = "This device already has its own working signing identity for this Apple ID, so Zag Store kept it and can sign apps with it. No certificate was changed. This copy of Zag Store was signed by the computer, so renew it from the computer, or reinstall it from Zag Store to renew it on this device."
                if let bootstrap {
                    let kept = bootstrap.identityCapabilities?.contains(Self.keptCapability) == true
                    let wire: Data?
                    let label: String
                    if kept {
                        let hash = SHA256.hash(data: pending.bytes).map { String(format: "%02x", $0) }.joined()
                        wire = try? JSONSerialization.data(withJSONObject: ["stored": keptSHA256, "request": hash], options: [.sortedKeys])
                        label = "kept"
                    } else if bootstrap.identityCapabilities?.contains(Self.rejectionCapability) == true {
                        // An older Loader only understands a reasoned refusal.
                        wire = Rejection(.existingActive(storedSHA256: keptSHA256)).wire(request: pending.bytes)
                        label = "rejected"
                    } else { wire = nil; label = "" }
                    if let wire, let proof = try? bootstrap.wrap(wire, label: label) {
                        try? proof.write(to: Self.file(Envelope.acknowledgementPath), options: [.atomic, .completeFileProtection])
                        setupAcknowledged = kept
                    }
                }
                ZagLogger.shared.info("Signing Setup", "Kept the device's own valid identity")
                return
            }
            identityImported = true
            if bootstrap != nil, generation == attempt {
                UserDefaults.standard.set(ZagSigningPreference.appleAccount.rawValue, forKey: ZagSigningPreference.key)
            }
            if importedWithoutPairing, let bootstrap {
                guard generation == attempt else { return }
                let proof = try bootstrap.wrap(Data(SHA256.hash(data: pending.bytes)), label: "imported")
                try proof.write(to: Self.file(Envelope.acknowledgementPath), options: [.atomic, .completeFileProtection])
                setupAcknowledged = true
                message = "Signing identity received. Installation pairing is only needed to enable local installation and renewal."
                return
            }
            // This independently verifies paired inventory, existing ownership
            // and profile readback before publishing a renewable receipt.
            if let bootstrap {
                do {
                    try await ZagNativeAccountInstall.verifyRunningInstallation()
                    guard generation == attempt else { return }
                    let proof = try bootstrap.wrap(Data(SHA256.hash(data: pending.bytes)), label: "verified")
                    try proof.write(to: Self.file(Envelope.acknowledgementPath), options: [.atomic, .completeFileProtection])
                    setupAcknowledged = true
                    identityVerified = true
                    message = "Signing identity received and this installation is verified for renewal."
                } catch {
                    message = "Signing identity received. Installation ownership could not be confirmed. Reconnect and retry Signing Setup."
                }
            } else {
                await ZagRunningInstallation.shared.inspect(verifyPersonal: true, retry: true)
                message = ZagRunningInstallation.shared.nativeUUID == nil
                    ? "Signing identity received. Retry installation verification to enable self-renewal."
                    : "Signing identity received and this installation is verified for renewal."
            }
        } catch let refused as RejectedImport {
            rejection = refused.rejection
            message = refused.rejection.message
            // Tell the Mac why, when it understands the answer. The key stays unused.
            if let bootstrap, bootstrap.identityCapabilities?.contains(Self.rejectionCapability) == true {
                // Negotiate using a distinct answer. Legacy receivers never ask
                // the computer to hold open a replacement retry phase.
                let canRetry = replacement == nil && refused.rejection.code == "existing-identity-inactive"
                    && refused.rejection.storedActive == false && refused.rejection.storedSHA256 != nil
                    && bootstrap.identityCapabilities?.contains(Self.replacementCapability) == true
                if let proof = try? bootstrap.wrap(refused.rejection.wire(request: pending.bytes),
                                                   label: canRetry ? "replacement-needed" : "rejected") {
                    try? proof.write(to: Self.file(Envelope.acknowledgementPath), options: [.atomic, .completeFileProtection])
                }
            }
            ZagLogger.shared.warning("Signing Setup", "Identity refused: \(refused.rejection.code)")
        } catch {
            message = (error as? Failure)?.localizedDescription
                ?? (error as? Envelope.Failure)?.localizedDescription ?? Failure.storage.localizedDescription
        }
    }

    private struct RejectedImport: Error { let rejection: Rejection }


}

struct ZagIdentityHandoffView: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

    @StateObject private var handoff = ZagIdentityHandoff()

    var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

        Form {
            Section {
                Text(verbatim: ZagAppLanguage.template("Activate the Apple ID that signed this copy and pair this {0}. Connect it to the trusted Mac that holds the signing key.", arguments: [ZagAppLanguage.argument(ZagDeviceWording.noun)]))
                Button(ZagAppLanguage.localized("Prepare Signing Identity Transfer")) { Task { await handoff.prepare() } }
                    .disabled(handoff.busy || handoff.code != nil)
            }
            if let code = handoff.code {
                Section {
                    Text(code).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                    Text(verbatim: ZagAppLanguage.localized("Enter this verification code in Zag Installer on the Mac. Keep this screen open. The code expires after ten minutes."))
                    Button(ZagAppLanguage.localized("Import Desktop Signing Identity")) { Task { await handoff.accept() } }
                        .disabled(handoff.busy)
                    Button(ZagAppLanguage.localized("Cancel Transfer"), role: .cancel) { handoff.cancel() }.disabled(handoff.busy)
                }
            }
            if let message = handoff.message { Text(message) }
        }
        .navigationTitle(ZagAppLanguage.localized("Desktop Signing Identity"))
        .onDisappear { handoff.cancel() }
    }
}

struct ZagAutomaticIdentitySetupModifier: ViewModifier {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

    let ready: Bool
    @Environment(\.scenePhase) private var scenePhase
    @State private var bootstrap: ZagIdentityHandoffEnvelope.Bootstrap?
    @State private var setupSheetOpen = false

    func body(content: Content) -> some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

        content
            .task(id: ready && scenePhase == .active) {
                guard ready, scenePhase == .active,
                      Bundle.main.bundleIdentifier?.hasPrefix("app.zagstore.ios.") == true else { return }
                while !Task.isCancelled {
                    // The old view uses shared container filenames. Wait for
                    // its dismissal, not merely a nil presentation binding.
                    if !setupSheetOpen, bootstrap == nil,
                       let next = ZagIdentityHandoff.takeBootstrap() {
                        setupSheetOpen = true
                        bootstrap = next
                    }
                    do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { return }
                }
            }
            .sheet(isPresented: Binding(get: { bootstrap != nil }, set: { if !$0 { bootstrap = nil } }),
                   onDismiss: { bootstrap = nil; setupSheetOpen = false }) {
                if let bootstrap {
                    ZagAutomaticIdentitySetupView(bootstrap: bootstrap)
                        .id(bootstrap.id)
                        .interactiveDismissDisabled()
                }
            }
    }
}

private struct ZagAutomaticIdentitySetupView: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

    typealias Envelope = ZagIdentityHandoffEnvelope
    let bootstrap: Envelope.Bootstrap
    /// Mac, PC or neutral wording for the sending computer. Presentation only.
    private var host: ZagHostComputer { ZagHostComputer(platform: bootstrap.hostPlatform) }
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var pairing = ZagRPPairingCore.shared
    @StateObject private var handoff = ZagIdentityHandoff()
    @State private var selectedAccount: UUID?
    @State private var signingIn = false
    @State private var authorised = false
    @State private var checkingExisting = true
    @State private var verifiedExisting = false
    @State private var pairingOnly = false
    @State private var notice: String?
    @State private var confirmingReplacement = false
    @State private var retryingReplacement = false
    @State private var replacementRetryUsed = false
    @State private var receivingIdentity = false
    @State private var identityTask: Task<Void, Never>?
    @State private var identityDeadline: TimeInterval?
    @State private var importingIdentity = false
    @State private var sessionExpired = false
    @State private var responseTimedOut = false
    /// Pairing delivery runs after the identity step: the bootstrap identity
    /// import is only valid while no pairing is installed.
    @StateObject private var pairingReceiver: ZagPairingHandoffReceiver

    init(bootstrap: Envelope.Bootstrap) {
        self.bootstrap = bootstrap
        _pairingReceiver = StateObject(wrappedValue: ZagPairingHandoffReceiver(bootstrap: bootstrap))
    }

    private var identityStepFinished: Bool { verifiedExisting || handoff.setupAcknowledged || pairingOnly }

    private var pairingInFlight: Bool {
        switch pairingReceiver.phase {
        case .checkingExisting, .waiting, .activating, .confirmReplace, .activationPaused, .staged:
            return true
        default: return false
        }
    }

    /// A newer USB request may replace an idle, failed or completed sheet,
    /// but never a live identity import, Apple ID sign-in or pairing decision.
    private var canYieldToNewSetup: Bool {
        guard !checkingExisting, !signingIn, !confirmingReplacement,
              (!handoff.busy || (responseTimedOut && !importingIdentity)),
              !receivingIdentity, !importingIdentity, !retryingReplacement,
              !pairingInFlight else { return false }
        if identityStepFinished && offersPairing && pairingReceiver.phase == .offer && !sessionExpired {
            return false
        }
        return sessionExpired || responseTimedOut || identityStepFinished || handoff.message != nil || notice != nil
    }
    private var canContinueWithPairing: Bool {
        !sessionExpired && !responseTimedOut && offersPairing && !identityStepFinished && !checkingExisting && !handoff.busy && !receivingIdentity && !retryingReplacement &&
            (!authorised || handoff.message != nil || notice != nil) &&
            bootstrap.pairingCapabilities?.contains(ZagPairingHandoff.independentCapability) == true
    }

    // Presentation only: the pairing receiver independently verifies the
    // running installation after activation. Do not change either receipt.
    private var setupComplete: Bool {
        !pairingOnly && (verifiedExisting || handoff.identityVerified ||
            (handoff.identityImported && handoff.setupAcknowledged && pairingReceiver.installationVerified))
    }

    private var identityTitle: String {
        if setupComplete { return ZagAppLanguage.localized("Signing Setup Complete") }
        if retryingReplacement { return ZagAppLanguage.localized("Replacing signing identity…") }
        if (sessionExpired || responseTimedOut) && !identityStepFinished { return ZagAppLanguage.localized("Signing Setup Incomplete") }
        if receivingIdentity { return ZagAppLanguage.localized("Verifying signing setup…") }
        if verifiedExisting || handoff.identityVerified { return ZagAppLanguage.localized("Signing Identity Ready") }
        if pairingOnly { return pairingReceiver.installationVerified ? "Installation Pairing Ready" : "Installation Pairing" }
        if handoff.identityImported { return ZagAppLanguage.localized("Signing Identity Received") }
        if handoff.identityKept { return ZagAppLanguage.localized("Existing Signing Identity Kept") }
        if notice != nil || handoff.message != nil { return ZagAppLanguage.localized("Signing Setup Incomplete") }
        if checkingExisting { return host.pick(mac: "Apple ID from Your Mac",
                pc: "Apple ID from Your PC",
                computer: "Apple ID from Your Computer") }
        return "Authorise Signing Identity"
    }

    private var identityGlyph: (symbol: String, tone: ZagSetupGlyph.Tone) {
        if setupComplete || (pairingOnly && pairingReceiver.installationVerified) { return ("checkmark.seal.fill", .success) }
        if retryingReplacement || receivingIdentity { return ("person.badge.key.fill", .accent) }
        if pairingOnly { return ("iphone.gen3.radiowaves.left.and.right", .accent) }
        if handoff.identityImported && handoff.setupAcknowledged { return ("checkmark.seal.fill", .success) }
        if handoff.identityKept { return ("checkmark.seal", .accent) }
        if notice != nil || handoff.message != nil { return ("exclamationmark.triangle.fill", .warning) }
        return ("person.badge.key.fill", .accent)
    }
    private var headerMessage: String {
        if setupComplete { return ZagAppLanguage.localized("Your signing identity is ready. This installation is verified for renewal.") }
        if pairingOnly { return ZagAppLanguage.localized("Set up installation pairing without changing your signing identity.") }
        if handoff.identityImported && handoff.setupAcknowledged {
            return ZagAppLanguage.localized("Your signing identity has been transferred successfully.")
        }
        if handoff.identityKept {
            return ZagAppLanguage.localized("Apple ID signed in. This device keeps its own working signing identity.")
        }
        return ZagAppLanguage.localized("Use the signing identity from your trusted USB connection. This copy keeps the certificate it was installed with.")
    }

    private var offersPairing: Bool {
        ZagPairingHandoffReceiver.isOffered(by: bootstrap) && pairingReceiver.phase != .unsupported
    }

    private func matchingAccount(_ id: UUID) -> Bool {
        guard let token = ZagNativeAppleIDs.shared.connectedToken(id) else { return false }
        return (try? Envelope.scope(account: token.accountID, team: bootstrap.team)) == bootstrap.keyScope
    }

    private func selectAccount(_ id: UUID) {
        guard matchingAccount(id) else {
            notice = host.pick(mac: "Use the same Apple ID that signed this copy on the Mac.",
                pc: "Use the same Apple ID that signed this copy on the PC.",
                computer: "Use the same Apple ID that signed this copy on the computer.")
            return
        }
        selectedAccount = id
        notice = nil
    }

    private func authorize() {
        guard !authorised, !handoff.busy, !sessionExpired, !responseTimedOut,
              (try? bootstrap.validate()) != nil else { return }

        guard let selectedAccount, matchingAccount(selectedAccount) else {
            self.selectedAccount = nil
            notice = "Sign in with the original Apple ID before authorising setup."
            return
        }
        do {
            try ZagNativeAppleIDs.shared.activate(selectedAccount)
            notice = nil
            authorised = true
            startIdentityTransfer()
        } catch {
            notice = "Zag Store could not activate the original Apple ID."
        }
    }

    // Keep the request task independent of SwiftUI view re-evaluation.
    // It is created only by authorize(), after the matching account is activated.
    private func startIdentityTransfer() {
        guard identityTask == nil, authorised, !pairingOnly else { return }
        let deadline = min(bootstrap.expires, Date().timeIntervalSince1970 + 90)
        identityDeadline = deadline
        receivingIdentity = true
        identityTask = Task { @MainActor in
            defer {
                receivingIdentity = false
                importingIdentity = false
                identityDeadline = nil
                identityTask = nil
                if !Task.isCancelled && !identityStepFinished && !handoff.identityKept &&
                    handoff.message == nil && notice == nil && !responseTimedOut {
                    notice = "Signing Setup did not finish. Resume Signing Setup on your computer. You do not need to reinstall Zag Store."
                }
            }
            guard !Task.isCancelled, (try? bootstrap.validate()) != nil else { return }
            guard await handoff.prepare(bootstrap: bootstrap), !Task.isCancelled else { return }
            ZagLogger.shared.info("Signing Setup", "Identity request prepared")
            while !Task.isCancelled, Date().timeIntervalSince1970 < deadline,
                  (try? bootstrap.validate()) != nil {
                if let wire = try? ZagIdentityHandoff.read(Envelope.setupResponsePath, limit: Envelope.maxWireSize),
                   (try? bootstrap.unwrap(wire, label: "response")) != nil {
                    importingIdentity = true
                    identityDeadline = nil
                    await handoff.accept(bootstrap: bootstrap, authenticatedResponse: wire)
                    return
                }
                do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { return }
            }
            guard !Task.isCancelled else { return }
            expireIdentityTransfer()
        }
    }

    private func expireIdentityTransfer() {
        // Never interrupt an authenticated response being imported.
        guard receivingIdentity, !importingIdentity else { return }
        identityTask?.cancel()
        handoff.cancel() // invalidates generation; late preparation cannot write a request
        receivingIdentity = false
        identityDeadline = nil
        responseTimedOut = true
        notice = "Signing Setup ended. Resume Signing Setup on your computer. You do not need to reinstall Zag Store."
        ZagLogger.shared.warning("Signing Setup", "Identity request or response deadline reached")
    }

    var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

        NavigationStack {
            Form {
                Section {
                    ZagSetupHeader(symbol: identityGlyph.symbol, tone: identityGlyph.tone, title: identityTitle,
                                   message: headerMessage)
                        .padding(.vertical, 8)
                }
                .listRowBackground(Color.clear)
                if (sessionExpired || responseTimedOut) && !identityStepFinished {
                    Section {
                        Text(verbatim: ZagAppLanguage.localized("Signing Setup ended. Resume Signing Setup on your computer. You do not need to reinstall Zag Store."))
                    }
                } else if checkingExisting {
                    Section {
                        ZagSetupProgressRow(title: bootstrap.accountTransfer == true && selectedAccount == nil
                            ? host.pick(mac: "Verifying Apple ID from Mac…",
                pc: "Verifying Apple ID from PC…",
                computer: "Verifying Apple ID from Computer…") : "Checking existing signing identity…")
                            .listRowSeparator(.hidden)
                    }
                } else if retryingReplacement || (!pairingOnly && !identityStepFinished && receivingIdentity && handoff.message == nil && notice == nil) {
                    Section {
                        ZagSetupProgressRow(title: retryingReplacement ? "Replacing signing identity…" : "Verifying signing setup…")
                            .listRowSeparator(.hidden)
                    }
                }
                if !sessionExpired && !responseTimedOut && !checkingExisting && !pairingOnly &&
                    (selectedAccount == nil || (!authorised && !verifiedExisting) || canContinueWithPairing) {
                    Section {
                        Group {
                            if selectedAccount == nil {
                                Button { signingIn = true } label: {
                                    Text(verbatim: ZagAppLanguage.localized("Sign In with the Original Apple ID"))
                                        .multilineTextAlignment(.center)
                                        .frame(maxWidth: .infinity, minHeight: 44)
                                        .contentShape(Rectangle())
                                }
                            }
                            if !authorised && !verifiedExisting {
                                Button { authorize() } label: {
                                    Text(verbatim: ZagAppLanguage.localized("Authorise Signing Identity"))
                                        .multilineTextAlignment(.center)
                                        .frame(maxWidth: .infinity, minHeight: 44)
                                        .contentShape(Rectangle())
                                }
                                .disabled(selectedAccount == nil)
                            }
                            if canContinueWithPairing {
                                Button {
                                    do {
                                        try handoff.continueWithPairing(bootstrap)
                                        pairingOnly = true
                                        authorised = false
                                        notice = nil
                                    } catch {
                                        notice = host.pick(mac: "Could not continue with pairing. Restart setup on the Mac.",
                pc: "Could not continue with pairing. Restart setup on the PC.",
                computer: "Could not continue with pairing. Restart setup on the computer.")
                                    }
                                } label: {
                                    Text(verbatim: ZagAppLanguage.localized("Continue with Pairing"))
                                        .multilineTextAlignment(.center)
                                        .frame(maxWidth: .infinity, minHeight: 44)
                                        .contentShape(Rectangle())
                                }
                            }
                        }
                        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                        .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
                    }
                }
                if !sessionExpired, !responseTimedOut, !pairingOnly, !setupComplete, !retryingReplacement, let notice = notice ?? handoff.message {
                    Section {
                        if handoff.identityImported && handoff.setupAcknowledged {
                            Label(ZagAppLanguage.localized("Signing identity received"), systemImage: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                        } else {
                            if notice == handoff.message, handoff.rejection != nil, selectedAccount != nil {
                                // Authentication and identity adoption are separate:
                                // say which one succeeded.
                                Label(ZagAppLanguage.localized("Apple ID signed in. The signing identity was not adopted."),
                                      systemImage: "person.crop.circle.badge.exclamationmark")
                                    .font(.subheadline.weight(.semibold))
                            }
                            Text(verbatim: ZagAppLanguage.localized(notice))
                        }
                        // Only an identity Apple no longer lists can be superseded,
                        // and only with this explicit, short-lived consent.
                        if notice == handoff.message, let rejection = handoff.rejection,
                           !replacementRetryUsed, rejection.code == "existing-identity-inactive", rejection.storedActive == false,
                           let stored = rejection.storedSHA256, let scope = handoff.rejectedScope {
                            Button(role: .destructive) {
                                guard (try? bootstrap.validate()) != nil else { return }
                                if !replacementRetryUsed,
                                   bootstrap.identityCapabilities?.contains(ZagIdentityHandoff.replacementCapability) == true,
                                   (try? bootstrap.validate()) != nil {
                                    // The explanatory rejection above states what will change.
                                    // This explicit tap is the single approval for the retry.
                                    replacementRetryUsed = true
                                    self.notice = nil
                                    retryingReplacement = true
                                } else {
                                    confirmingReplacement = true
                                }
                            } label: {
                                Text(verbatim: ZagAppLanguage.localized("Replace Older Signing Identity"))
                                    .frame(maxWidth: .infinity, minHeight: 44)
                            }
                            .disabled(handoff.busy)
                            .confirmationDialog(ZagAppLanguage.localized("Replace the older signing identity?"),
                                                isPresented: $confirmingReplacement, titleVisibility: .visible) {
                                Button(ZagAppLanguage.localized("Replace"), role: .destructive) {
                                    guard (try? bootstrap.validate()) != nil else { return }
                                    handoff.consentToReplaceInactive(scope: scope, storedSHA256: stored)
                                    self.notice = "Replacement authorised. Resume Signing Setup on your computer. The older record is kept."
                                }
                                Button(ZagAppLanguage.localized("Cancel"), role: .cancel) {}
                            } message: {
                                Text(verbatim: ZagAppLanguage.localized("Apple no longer lists the older certificate. Zag Store will use the certificate this copy was installed with. The older record is archived, not deleted, and no certificate is revoked."))
                            }
                        }
                    }
                }
                if pairingOnly {
                    Section {
                        Text(verbatim: ZagAppLanguage.localized("Signing setup was left unchanged. You can configure signing later in Settings."))
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                if offersPairing && identityStepFinished {
                    ZagPairingHandoffSection(receiver: pairingReceiver)
                }
                // Manual import stays available whatever the Mac offers.
                if !pairing.hasSavedPairing && !checkingExisting && !handoff.busy && !receivingIdentity && !retryingReplacement {
                    Section {
                        NavigationLink(ZagAppLanguage.localized("Set Up Installation Pairing")) { InstallationView() }
                    }
                }
            }
            .navigationTitle(ZagAppLanguage.localized("Signing Setup"))
            .navigationBarTitleDisplayMode(.inline)
            .zagSetupToolbar(.close {
                // Do not interrupt a key import or a pairing activation.
                guard (!handoff.busy || (responseTimedOut && !importingIdentity)),
                      !importingIdentity, pairingReceiver.phase != .activating else { return }
                identityTask?.cancel()
                if !identityStepFinished { handoff.cancelSetup(bootstrap) }
                dismiss()
            })
            .navigationDestination(isPresented: $signingIn) {
                ZagAppleIDAuthenticationView(account: nil) { id in
                    selectAccount(id)
                    signingIn = false
                }
            }
        }
        .zagSuppressesProfileBadge()
        .onAppear {
            if ZagPairingHandoffReceiver.isOffered(by: bootstrap) { pairingReceiver.start() }
            if let account = try? ZagNativeAppleIDs.shared.catalog().accounts.first(where: { matchingAccount($0.id) }) {
                selectAccount(account.id)
            }
        }
        .task {
            guard checkingExisting else { return }
            var imported = false
            if bootstrap.accountTransfer == true && selectedAccount == nil {
                if let id = await handoff.receiveDesktopAccount(bootstrap) {
                    selectAccount(id)
                    imported = selectedAccount == id
                } else if !Task.isCancelled {
                    notice = (handoff.accountTransferFailure ?? "Apple ID transfer was interrupted.")
                        + " Sign in with the original Apple ID."
                }
            }
            guard !Task.isCancelled else { return }
            let existing = await handoff.verifyExisting(bootstrap)
            guard !Task.isCancelled else { return }

            verifiedExisting = existing
            checkingExisting = false
            if !verifiedExisting {
                let active = (try? ZagNativeAppleIDs.shared.catalog())?.activeID
                let automatic = bootstrap.identityCapabilities?.contains("automatic-setup-consent-v1") == true
                // Do not switch away from an unrelated active Apple ID silently.
                if (imported && (active == nil || active == selectedAccount))
                    || (automatic && selectedAccount != nil && selectedAccount == active && selectedAccount.map(matchingAccount) == true) {
                    authorize()
                }
            }
        }
        .task(id: identityStepFinished) {
            guard identityStepFinished, offersPairing,
                  bootstrap.identityCapabilities?.contains("automatic-setup-consent-v1") == true else { return }
            while !Task.isCancelled, (try? bootstrap.validate()) != nil,
                  pairingReceiver.phase == .checkingExisting {
                do { try await Task.sleep(nanoseconds: 200_000_000) } catch { return }
            }
            guard !Task.isCancelled, (try? bootstrap.validate()) != nil,
                  pairingReceiver.phase == .offer else { return }
            switch pairingReceiver.existing {
            case .none:
                await pairingReceiver.accept()
            case .verified:
                await pairingReceiver.keepCurrent()
            case .unverified:
                break // Existing trust remains untouched; show the existing recovery UI.
            }
        }
        .task(id: retryingReplacement) {
            guard retryingReplacement else { return }
            await handoff.retryInactive(bootstrap: bootstrap)
            if !Task.isCancelled { retryingReplacement = false }
        }
        .task {
            while !Task.isCancelled {
                if !sessionExpired && Date().timeIntervalSince1970 >= bootstrap.expires {
                    sessionExpired = true
                }
                if let deadline = identityDeadline, Date().timeIntervalSince1970 >= deadline {
                    expireIdentityTransfer()
                }
                if canYieldToNewSetup && ZagIdentityHandoff.hasNewBootstrap(after: bootstrap) {
                    // onDisappear cleans old state; the modifier takes the
                    // new bootstrap only after the sheet's onDismiss callback.
                    dismiss()
                    return
                }
                do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { return }
            }
        }
        .onDisappear {
            identityTask?.cancel()
            handoff.cancel()
            pairingReceiver.dismissed()
        }
    }
}

#endif
