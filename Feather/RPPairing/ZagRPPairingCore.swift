import Foundation
import Security
import CryptoKit
import Combine
import OSLog
import UIKit
import UserNotifications
import dnssd
import IDeviceSwift

private let zagRPPairingLog = Logger(subsystem: "com.cwd43.gu29.rppairing", category: "Transport")

private func zagGate2Callback(_ code: Int32, _ message: UnsafePointer<CChar>?) {
	let text = message.map { String(cString: $0) } ?? ""
	DispatchQueue.main.async {
		ZagRPPairingCore.shared.receiveGate2(code: code, message: text)
	}
}

private func zagGate4Callback(_ code: Int32, _ message: UnsafePointer<CChar>?) {
	let text = message.map { String(cString: $0) } ?? ""
	DispatchQueue.main.async {
		ZagRPPairingCore.shared.receiveGate4(code: code, message: text)
	}
}

private func zagGate4UninstallCallback(_ code: Int32, _ message: UnsafePointer<CChar>?) {
	let text = message.map { String(cString: $0) } ?? ""
	DispatchQueue.main.async {
		ZagRPPairingCore.shared.receiveGate4Uninstall(code: code, message: text)
	}
}

private func zagInstalledAppIconsCallback(_ code: Int32, _ message: UnsafePointer<CChar>?) {
	let text = message.map { String(cString: $0) } ?? ""
	DispatchQueue.main.async {
		ZagRPPairingCore.shared.receiveInstalledAppIcons(code: code, message: text)
	}
}

private func zagInstalledProfilesCallback(_ code: Int32, _ message: UnsafePointer<CChar>?) {
	let text = message.map { String(cString: $0) } ?? ""
	DispatchQueue.main.async {
		ZagRPPairingCore.shared.receiveInstalledProfiles(code: code, message: text)
	}
}

// Separate callback: a diagnostic candidate must never update active inventory or pairing.
private func zagModernCandidateCallback(_ code: Int32, _ message: UnsafePointer<CChar>?) {
    let text = message.map { String(cString: $0) } ?? ""
    DispatchQueue.main.async {
        ZagRPPairingCore.shared.receiveModernCandidate(code: code, message: text)
    }
}

private func zagInstalledAppsCallback(_ code: Int32, _ message: UnsafePointer<CChar>?) {
	let text = message.map { String(cString: $0) } ?? ""
	DispatchQueue.main.async {
		ZagRPPairingCore.shared.receiveInstalledApps(code: code, message: text)
	}
}

private func zagHouseArrestPairingInstallCallback(_ code: Int32, _ message: UnsafePointer<CChar>?) {
	let text = message.map { String(cString: $0) } ?? ""
	DispatchQueue.main.async {
		ZagRPPairingCore.shared.receiveHouseArrestPairingInstall(code: code, message: text)
	}
}

private func zagHouseArrestCallback(_ code: Int32, _ message: UnsafePointer<CChar>?) {
	let text = message.map { String(cString: $0) } ?? ""
	DispatchQueue.main.async {
		ZagRPPairingCore.shared.receiveHouseArrest(code: code, message: text)
	}
}

private func zagRPPairingCallback(_ session: UInt64, _ code: Int32, _ message: UnsafePointer<CChar>?) {
	let text = message.map { String(cString: $0) } ?? ""
	DispatchQueue.main.async {
		ZagRPPairingCore.shared.receive(session: session, code: code, message: text)
	}
}

/// The legacy worker reports through the same receivers as the Rust core.
private func zagLegacyEmit(_ receive: @escaping @MainActor (ZagRPPairingCore, Int32, String) -> Void) -> ZagLegacyLockdownWorker.Emit {
	{ code, message in
		DispatchQueue.main.async { receive(ZagRPPairingCore.shared, code, message) }
	}
}

/// The app's single gateway to this device's services. Every device
/// operation (installation, inventory, profiles, uninstall, health checks)
/// goes through it, and it runs each one on the transport chosen by
/// ZagDeviceTransport: the native RPPairing workers on iOS 17 and later,
/// ZagLegacyLockdownWorker on iOS 16. Both report the same callback codes,
/// so transport ownership, retries and identity checks are shared.
@MainActor
final class ZagRPPairingCore: ObservableObject {
	static let shared = ZagRPPairingCore()

	/// Fixed for the life of the process.
	let transport = ZagDeviceTransport.current
	/// Changes whenever the legacy pairing file is imported or removed.
	@Published private(set) var legacyPairingRevision = 0
	/// Developer Mode as the device reported it in the latest lockdown health
	/// check; nil when unknown.
	@Published private(set) var legacyDeveloperMode: Bool?
	private var legacyRecordCache: (stamp: Date?, record: ZagLegacyPairingRecord?)?
	private var pendingLegacyDescriptor: (name: String, model: String)?

	enum State: Equatable {
		case idle
		case starting
		case advertising
		case connected
		case pin(String)
		case paired(name: String, model: String, udid: String)
		case failed(String)
	}

	@Published private(set) var state: State = .idle
    @Published private(set) var localPairingCleanupPending = UserDefaults.standard.bool(forKey: ZagLocalPairingRemoval.pendingKey)

	@Published private(set) var pairedIdentity: ZagPairedDeviceIdentity?

	private init() {
		if transport.isLegacy {
			// A desktop replacement that was never confirmed (the app was
			// stopped mid-check) is undone: the previous pairing returns.
			if (try? Self.legacyPairingStore.rollBackReplacement()) == true {
				ZagLogger.shared.warning("Lockdown", "Unconfirmed pairing replacement rolled back")
			}
			pairedIdentity = Self.restoreLegacyIdentity()
			HeartbeatManager.shared.isLegacyLockdownEnabled = true
		} else {
			pairedIdentity = Self.savedPairing.restore(cleanupPending: localPairingCleanupPending)
		}
		restorePairingStatus()
	}

	/// Older installs already hold the host key, even when no UDID was saved.
	/// On iOS 16: a structurally valid lockdown pairing file is installed.
	var hasSavedPairing: Bool {
		if transport.isLegacy { return legacyRecord != nil }
		return !localPairingCleanupPending && Self.savedPairing.hasCredentials
	}

	/// The installed lockdown record, re-read only when the file changes.
	var legacyRecord: ZagLegacyPairingRecord? {
		let path = Self.legacyPairingStore.pairingURL.path
		let stamp = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
		if let cache = legacyRecordCache, cache.stamp == stamp { return cache.record }
		let record = stamp == nil ? nil : Self.legacyPairingStore.record()
		legacyRecordCache = (stamp, record)
		return record
	}

	/// What is installed, read from storage rather than the cache, as
	/// evidence for the Mac (ZagPairingHandoff.disposition). Synchronous on
	/// the main actor, where every pairing change also runs.
	func legacyStorageState() -> ZagPairingHandoff.StorageState {
		let store = Self.legacyPairingStore
		return .init(activeHostIDDigest: store.record().map { ZagPairingHandoff.digest(hostID: $0.hostID) },
		             pairingFileExists: store.hasPairingFile, pendingReplacement: store.hasPendingReplacement,
		             transportBusy: isTransportBusy)
	}

	private func restorePairingStatus() {
		if let identity = pairedIdentity, hasSavedPairing {
			state = .paired(name: identity.name, model: identity.model, udid: identity.udid)
		} else {
			state = .idle
		}
	}

	private func savePairedIdentity(_ identity: ZagPairedDeviceIdentity) {
		guard hasSavedPairing else { return }
		do {
			if transport.isLegacy {
				guard let host = legacyRecord?.hostID else { return }
				try Self.legacyPairingStore.saveIdentity(udid: identity.udid, name: identity.name, model: identity.model, forHost: host)
			} else {
				try Self.savedPairing.save(identity)
			}
		} catch {
			ZagLogger.shared.warning("RPPairing", "Could not persist device identity")
		}
		pairedIdentity = identity
		if !isRunning { restorePairingStatus() }
	}

	func signingDeviceInventory() async throws -> (ZagPairedDeviceIdentity, [String: InstalledAppInfo]) {
		guard hasSavedPairing else { throw InstalledAppsError.notPaired }
		_ = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Set<String>, Error>) in
			do {
				try refreshInstalledApps(deviceIP: ZagDeviceLink.peerAddress, joinExisting: true) { continuation.resume(with: $0) }
			} catch { continuation.resume(throwing: error) }
		}
		guard let pairedIdentity else {
			throw InstalledAppsError.refreshFailed("The paired \(ZagDeviceWording.noun) did not provide its device identifier. Check Zag VPN and try again.")
		}
		return (pairedIdentity, installedApps)
	}

	enum InstalledAppsState: Equatable {
		case idle
		case refreshing
		case loaded(Int)
		case failed(String)
	}

	struct InstalledAppInfo: Equatable, Sendable {
		let bundleID: String
		let version: String
		let build: String
		let name: String
		let executable: String
		let minimumOSVersion: String
		let applicationType: String
		let signerIdentity: String
	}

	@Published private(set) var installedBundleIDs: Set<String> = []
	@Published private(set) var installedApps: [String: InstalledAppInfo] = [:]
	@Published private(set) var installedAppsDebugKeys: String?
	@Published private(set) var installedAppsState: InstalledAppsState = .idle
	@Published private(set) var installedAppIconURLs: [String: URL] = [:]
	@Published private(set) var installedAppIconsRefreshing = false
	private var installedProfilesDirectory: URL?
	private var installedProfilesCompletion: ((Result<[Data], Error>) -> Void)?
	@Published private(set) var houseArrestRunning = false
	@Published private(set) var houseArrestBundleID: String?
	@Published private(set) var houseArrestDocuments: [String] = []
	@Published private(set) var houseArrestError: String?
	@Published private(set) var houseArrestPairingInstallRunning = false
	@Published private(set) var houseArrestPairingInstallStatus: String?
	@Published private(set) var houseArrestPairingInstallError: String?
	private var pendingInstalledApps: [String: InstalledAppInfo] = [:]

    // Development spike: verify a desktop-created candidate without replacing
    // the active record, touching signing state, or creating a new pairing.
    @Published private(set) var modernCandidateRunning = false
    @Published private(set) var modernCandidateResult: String?
    private var modernCandidateDirectory: URL?
    private var modernCandidateExpectedUDID: String?
    private var modernCandidateUDIDMatches = false
    private var modernCandidateSelfFound = false
    private var modernCandidateActivate = false
    private var modernCandidateDigest: SHA256.Digest?
    private var modernCandidatePermit: (() -> Bool)?
    private var modernCandidateActivated = false
    private let modernCandidateOwner = "Modern pairing candidate verification"

    private struct ModernCandidateEnvelope: Codable {
        let schema: Int
        let expectedUDID: String
        let pairing: Data
        enum CodingKeys: String, CodingKey {
            case schema, pairing
            case expectedUDID = "expected_udid"
        }
    }

    func verifyModernCandidate(from url: URL, activate: Bool = false) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            let data = try handle.read(upToCount: 128 * 1024 + 1) ?? Data()
            beginModernCandidate(data, activate: activate)
        } catch {
            modernCandidateResult = "Could not read candidate. Existing pairing unchanged."
        }
    }

    /// Same validated activation path as manual import. No plaintext handoff
    /// files in Documents and no activation after a cancelled/expired setup.
    /// The stage at which a desktop pairing could not be activated. Each has
    /// its own explanation: a missing tunnel is never reported for a record
    /// the device refused, and the other way round.
    enum ModernDesktopActivationFailure: Equatable {
        /// Another device operation owns the transport; nothing was tried.
        case busy
        /// A pairing is already installed and is never replaced here.
        case existingPairing
        /// This device uses lockdown pairing files, not RemotePairing.
        case legacyTransport
        /// The delivered record is malformed or incomplete.
        case invalidRecord
        /// The device services address could not be reached: no usable tunnel.
        case tunnelUnavailable
        /// The tunnel answered but the secure device session failed.
        case sessionSetup
        /// The device refused the delivered pairing credentials (pair-verify).
        case pairingRejected
        /// The authenticated device or the running app did not match.
        case identityMismatch
        /// Verification passed but the pairing could not be saved or restored.
        case storage
        /// Setup was closed or expired while activating.
        case cancelled
        case other

        /// Fixing these needs only a working tunnel; the same record can be
        /// activated again without a new request to the computer.
        var allowsRetryWithSameRecord: Bool {
            switch self {
            case .busy, .tunnelUnavailable, .sessionSetup: return true
            default: return false
            }
        }

        static func from(_ kind: ZagRPPairingFailureKind) -> Self {
            switch kind {
            case .deviceUnreachable: return .tunnelUnavailable
            case .connectionInterrupted, .sessionSetup: return .sessionSetup
            case .pairingRejected: return .pairingRejected
            case .pairingFile: return .invalidRecord
            case .installation, .other: return .other
            }
        }
    }

    enum ModernDesktopActivation {
        case activated(ZagPairedDeviceIdentity)
        case failed(ModernDesktopActivationFailure)
    }

    /// Set with every modern candidate result; read by desktop activation.
    private var modernCandidateFailure: ModernDesktopActivationFailure?

    func activateModernDesktopPairing(_ record: Data, expectedUDID: String,
                                      permit: @escaping () -> Bool) async -> ModernDesktopActivation {
        if transport.isLegacy { return .failed(.legacyTransport) }
        if pairingFileExists || pairedIdentity != nil || localPairingCleanupPending { return .failed(.existingPairing) }
        if isTransportBusy || isRunning || isGate2Running || isGate4Running { return .failed(.busy) }
        guard permit() else { return .failed(.cancelled) }
        guard let data = try? PropertyListEncoder().encode(ModernCandidateEnvelope(schema: 1, expectedUDID: expectedUDID, pairing: record))
        else { return .failed(.invalidRecord) }
        modernCandidateActivated = false
        modernCandidateFailure = nil
        beginModernCandidate(data, activate: true, permit: permit)
        while modernCandidateRunning {
            if Task.isCancelled { modernCandidatePermit = { false }; return .failed(.cancelled) }
            do { try await Task.sleep(nanoseconds: 100_000_000) }
            catch { modernCandidatePermit = { false }; return .failed(.cancelled) }
        }
        guard modernCandidateActivated else { return .failed(modernCandidateFailure ?? .busy) }
        guard permit() else { return .failed(.cancelled) }
        guard let identity = pairedIdentity, identity.udid.caseInsensitiveCompare(expectedUDID) == .orderedSame
        else { return .failed(.identityMismatch) }
        ZagAppOperationRecorder.record(ZagAppOperationEvent(kind: .devicePaired, name: "This \(ZagDeviceWording.noun)"))
        return .activated(identity)
    }

    private func beginModernCandidate(_ data: Data, activate: Bool, permit: (() -> Bool)? = nil) {
        guard !transport.isLegacy, !isRunning, !isGate2Running, !isGate4Running,
              !isTransportBusy, !localPairingCleanupPending else {
            modernCandidateResult = "Finish the current operation before checking a pairing file."
            modernCandidateFailure = .busy
            return
        }
        guard !activate || (!pairingFileExists && pairedIdentity == nil) else {
            modernCandidateResult = "Existing pairing preserved. Replacement is not available yet."
            modernCandidateFailure = .existingPairing
            return
        }
        guard acquireTransport(modernCandidateOwner) else { modernCandidateFailure = .busy; return }
        modernCandidateFailure = nil
        modernCandidateActivate = activate
        modernCandidateDigest = nil
        modernCandidateRunning = true
        modernCandidateResult = "Checking candidate via Zag VPN…"
        modernCandidateUDIDMatches = false
        modernCandidateSelfFound = false
        modernCandidatePermit = permit
        modernCandidateActivated = false
        do {
            guard data.count <= 128 * 1024,
                  let envelope = try? PropertyListDecoder().decode(ModernCandidateEnvelope.self, from: data),
                  envelope.schema == 1,
                  let identity = ZagPairedDeviceIdentity(name: "", model: "", udid: envelope.expectedUDID),
                  !envelope.pairing.isEmpty, envelope.pairing.count <= 64 * 1024,
                  let dict = try PropertyListSerialization.propertyList(from: envelope.pairing, options: [], format: nil) as? [String: Any],
                  Set(dict.keys) == Set(["identifier", "public_key", "private_key", "alt_irk"]),
                  let identifier = dict["identifier"] as? String, UUID(uuidString: identifier) != nil,
                  let pub = dict["public_key"] as? Data, pub.count == 32,
                  let key = dict["private_key"] as? Data, key.count == 32,
                  let irk = dict["alt_irk"] as? Data, irk.count == 16,
                  let privateKey = try? Curve25519.Signing.PrivateKey(rawRepresentation: key),
                  privateKey.publicKey.rawRepresentation == pub else {
                finishModernCandidate("Invalid or incompatible candidate file. Existing pairing unchanged.", failure: .invalidRecord)
                return
            }
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("zag-rp-candidate-" + UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            modernCandidateDirectory = directory
            let candidate = directory.appendingPathComponent("candidate.plist")
            try envelope.pairing.write(to: candidate, options: [.atomic, .completeFileProtection])
            modernCandidateExpectedUDID = identity.udid
            modernCandidateDigest = SHA256.hash(data: envelope.pairing)
            let started = ZagDeviceLink.controlEndpoint(address: ZagDeviceLink.peerAddress).withCString { ip in
                candidate.path.withCString { path in
                    zag_installed_apps(ip, path, zagModernCandidateCallback)
                }
            }
            if !started { finishModernCandidate("Could not start candidate verification. Existing pairing unchanged.", failure: .tunnelUnavailable) }
        } catch {
            finishModernCandidate("Could not read or stage candidate. Existing pairing unchanged.", failure: .storage)
        }
    }

    fileprivate func receiveModernCandidate(code: Int32, message: String) {
        guard modernCandidateRunning, transportOwner == modernCandidateOwner else { return }
        switch code {
        case 405:
            modernCandidateUDIDMatches = message.uppercased() == modernCandidateExpectedUDID
        case 402:
            if let bundle = message.split(separator: "\t", omittingEmptySubsequences: false).first,
               String(bundle) == Bundle.main.bundleIdentifier {
                modernCandidateSelfFound = true
            }
        case 403:
            if modernCandidateUDIDMatches && modernCandidateSelfFound {
                if modernCandidateActivate {
                    activateVerifiedModernCandidate()
                } else {
                    finishModernCandidate("PASS: RemotePairing, Zag VPN tunnel, authenticated device identity and app inventory verified. Existing pairing unchanged.")
                }
            } else {
                finishModernCandidate("FAIL: Device identity or running app did not match. Existing pairing unchanged.", failure: .identityMismatch)
            }
        case -6:
            let kind = ZagRPPairingFailure.classify(message, installationStarted: false)
            finishModernCandidate("FAIL: Candidate tunnel or inventory check failed (" + String(describing: kind) + "). Existing pairing unchanged.",
                                  failure: .from(kind))
        default:
            break
        }
    }

    private func activateVerifiedModernCandidate() {
        guard modernCandidateRunning, modernCandidateActivate,
              modernCandidatePermit?() ?? true,
              modernCandidateUDIDMatches, modernCandidateSelfFound,
              !transport.isLegacy, !localPairingCleanupPending,
              !pairingFileExists, pairedIdentity == nil,
              let directory = modernCandidateDirectory,
              let expected = modernCandidateExpectedUDID,
              let digest = modernCandidateDigest,
              let identity = ZagPairedDeviceIdentity(name: "", model: "", udid: expected) else {
            finishModernCandidate("FAIL: Initial activation is unavailable. Existing pairing unchanged.", failure: .busy)
            return
        }
        let candidate = directory.appendingPathComponent("candidate.plist")
        do {
            let data = try Data(contentsOf: candidate)
            guard data.count <= 64 * 1024, SHA256.hash(data: data) == digest else {
                finishModernCandidate("FAIL: Candidate changed after verification.", failure: .storage)
                return
            }
            try Self.savedPairing.installVerifiedInitial(from: candidate, device: identity)
            guard Self.savedPairing.restore(cleanupPending: false) == identity else {
                finishModernCandidate("FAIL: Saved pairing could not be restored. Do not repeat activation until checked.", failure: .storage)
                return
            }
            pairedIdentity = identity
            modernCandidateActivated = true
            restorePairingStatus()
            finishModernCandidate("PASS: Computer pairing verified, saved and activated.")
            startGate2Probe()
        } catch {
            finishModernCandidate("FAIL: Initial activation could not be completed. Existing pairing was not overwritten.", failure: .storage)
        }
    }

    private func finishModernCandidate(_ result: String, failure: ModernDesktopActivationFailure? = nil) {
        modernCandidateFailure = failure
        modernCandidateActivate = false
        modernCandidateDigest = nil
        modernCandidatePermit = nil
        if let directory = modernCandidateDirectory {
            do { try FileManager.default.removeItem(at: directory) }
            catch {
                modernCandidateResult = result + " Temporary candidate cleanup failed; remove the private test file after closing the app."
                modernCandidateDirectory = nil
                modernCandidateExpectedUDID = nil
                modernCandidateRunning = false
                releaseTransport(modernCandidateOwner)
                return
            }
        }
        modernCandidateDirectory = nil
        modernCandidateExpectedUDID = nil
        modernCandidateRunning = false
        modernCandidateResult = result
        releaseTransport(modernCandidateOwner)
    }

	private var installedAppsEndpoint: String?
	private var installedAppsIdentityMismatch = false
	private var installedAppsCompletion: ((Result<Set<String>, Error>) -> Void)?
	// All native RPPairing workers open their own socket. Never overlap them.
	// Gate2 is queued behind an automatic inventory request for diagnostics.
	private var transportOwner: String?
	/// True while any native RPPairing worker owns the transport.
	var isTransportBusy: Bool { transportOwner != nil }
	/// Timed, redacted steps of the latest health check, for the report.
	private(set) var gate2Steps: [ZagDiagnosticStep] = []
	private(set) var gate2Failure: String?
	private var gate2StartedAt = Date()
	private var pendingGate2Endpoint: ZagRPPairingEndpoint?
	/// The endpoint of the current or most recent health check. Fixed when a
	/// check starts; every check without an explicit endpoint uses Zag VPN.
	@Published private(set) var gate2Endpoint: ZagRPPairingEndpoint = .zagVPN
	@Published private(set) var gate2ControlPort: UInt16 = ZagDeviceLink.rsdPort
	private func acquireTransport(_ operation: String) -> Bool {
        guard !localPairingCleanupPending, !isRunning else { return false }
		guard transportOwner == nil else {
			ZagLogger.shared.warning("RPPairing", "Transport busy | requested=\(operation) owner=\(transportOwner ?? "unknown")")
			return false
		}
		transportOwner = operation
		ZagLogger.shared.info("RPPairing", "Transport acquired | owner=\(operation)")
		return true
	}
	private func releaseTransport(_ operation: String) {
		guard transportOwner == operation else { return }
		transportOwner = nil
		ZagLogger.shared.info("RPPairing", "Transport released | owner=\(operation)")
		if let endpoint = pendingGate2Endpoint {
			pendingGate2Endpoint = nil
			gate2State = .idle
			startGate2Probe(endpoint: endpoint)
		}
	}

	enum Gate2State: Equatable {
		case idle
		case starting
		case lockdown(String)
		case pairing(String)
		case pairRecord(String)
		case coreDevice(String)
		case rsd(String)
		case deviceInfo(name: String, model: String, version: String, build: String)
		case installationProxy(String)
		case installedApps(userAppCount: Int, zagStoreFound: Bool)
		case afc(String)
		case stagingWrite(String)
		case stagingVerify(String)
		case complete(name: String, model: String, version: String, build: String, userAppCount: Int, zagStoreFound: Bool)
		case failed(String)
	}

	@Published private(set) var gate2State: Gate2State = .idle

	enum Gate4State: Equatable {
		case idle
		case starting
		case pairVerified
		case tunnel
		case rsd
		case installing
		case uploading(Int)
		case staged
		case upgradeSubmitted
		case progress(Int)
		case complete
		case failed(String)
	}

	/// The exact native state. Views observing the whole core are invalidated
	/// for every stage change but for a percentage only every ten points: one
	/// publication per transfer callback re-evaluated the tab hierarchy up to
	/// a hundred times while the update control was animating. Every exact
	/// value still reaches gate4StatePublisher.
	private(set) var gate4State: Gate4State = .idle {
		willSet {
			if Self.gate4StateInvalidatesViews(from: gate4State, to: newValue) { objectWillChange.send() }
		}
		didSet { gate4StateSubject.send(gate4State) }
	}
	private let gate4StateSubject = CurrentValueSubject<Gate4State, Never>(.idle)
	/// Every native state, including each percentage, after it is stored.
	var gate4StatePublisher: AnyPublisher<Gate4State, Never> { gate4StateSubject.eraseToAnyPublisher() }

	nonisolated static func gate4StateInvalidatesViews(from old: Gate4State, to new: Gate4State) -> Bool {
		switch (old, new) {
		case let (.uploading(previous), .uploading(next)), let (.progress(previous), .progress(next)):
			return ZagGate4PublicationPolicy.invalidatesViews(fromPercent: previous, toPercent: next)
		default:
			return old != new
		}
	}
	@Published private(set) var gate4SelfUpdateCommandSent = false
	/// First error-free reply to the streamed Upgrade command. Not completion.
	private(set) var gate4UpgradeAcknowledged = false
	/// Callbacks received for the current or most recent Gate4 attempt, in
	/// order. Used to tell whether a failure happened before the Upgrade request.
	private(set) var gate4AttemptEvents: [ZagGate4Event] = []
	@Published private(set) var gate4LastEvent = "No Gate4 activity this session"
	private static let gate4HistoryKey = "ZagStore.Gate4LastRecordedEvent.v1"
	var gate4PreviousEvent: String {
		UserDefaults.standard.string(forKey: Self.gate4HistoryKey) ?? "No recorded Gate4 attempt"
	}
	private func recordGate4Event(_ event: String) {
		gate4LastEvent = event
		UserDefaults.standard.set(
			ISO8601DateFormatter().string(from: Date()) + " | " + event,
			forKey: Self.gate4HistoryKey
		)
	}
	private var gate4Completion: ((Result<Void, Error>) -> Void)?
	private var gate4Progress: ((Int) -> Void)?
	private var gate4Staged: (() -> Void)?
	/// Retries apply only to user installs that opt in, and only to failures
	/// before installation began on the device (see ZagRPPairingFailure).
	private var gate4RetryPlan = ZagGate4RetryPlan()
	private var gate4RetryEnabled = false
	private var gate4StagedIPA: URL?
	private var gate4DeviceIP = ZagDeviceLink.peerAddress
	/// Callback codes that mean the device has started changing state.
	private static let gate4InstallationCodes: Set<Int32> = [205, 206, 208, 209, 210, 211]
	private var gate4UninstallCompletion: ((Result<Void, Error>) -> Void)?
	private var gate4UninstallRunning = false
	private var gate2DeviceInfo: (name: String, model: String, version: String, build: String)?
	private var gate2LastAppResult: (Int, Bool)?
	private let advertiser = ZagPairableHostAdvertiser()
    private var pairingSessionCounter: UInt64 = 0
    private var activePairingSession: UInt64?
	private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
	private var backgroundTaskGeneration = UUID()

	static var version: String {
		guard let pointer = zag_rppairing_core_version() else { return "Unavailable" }
		defer { zag_rppairing_string_free(pointer) }
		return String(cString: pointer)
	}

	var isRunning: Bool {
		switch state {
		case .starting, .advertising, .connected, .pin: return true
		default: return false
		}
	}

	var isGate2Running: Bool {
		switch gate2State {
		case .starting, .lockdown, .pairing, .pairRecord, .coreDevice, .rsd, .deviceInfo, .installationProxy, .installedApps, .afc, .stagingWrite, .stagingVerify:
			return true
		default:
			return false
		}
	}


	var isGate4Running: Bool {
		switch gate4State {
		case .starting, .pairVerified, .tunnel, .rsd, .installing, .uploading, .staged, .upgradeSubmitted, .progress: return true
		default: return false
		}
	}

	func installGate4IPA(
		at sourceURL: URL,
		deviceIP: String = ZagDeviceLink.peerAddress,
		retryTransientFailures: Bool = false,
		progress: ((Int) -> Void)? = nil,
		staged: (() -> Void)? = nil,
		completion: ((Result<Void, Error>) -> Void)? = nil
	) throws {
		guard hasSavedPairing else { throw InstalledAppsError.notPaired }
		guard !isGate4Running, acquireTransport("Gate4 install") else {
			throw Gate4InstallError.alreadyRunning
		}
		_ = gate4RetryPlan.begin()
		gate4RetryEnabled = retryTransientFailures
		gate4DeviceIP = deviceIP
		gate4AttemptEvents = []
		gate4SelfUpdateCommandSent = false
		gate4UpgradeAcknowledged = false
		gate4Completion = completion
		gate4Progress = progress
		gate4Staged = staged
		let localURL: URL
		do {
			let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
				.appendingPathComponent("ZagStore/Gate4", isDirectory: true)
			try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
			localURL = directory.appendingPathComponent("gate4-test.ipa")
			try? FileManager.default.removeItem(at: localURL)
			let scoped = sourceURL.startAccessingSecurityScopedResource()
			defer { if scoped { sourceURL.stopAccessingSecurityScopedResource() } }
			try FileManager.default.copyItem(at: sourceURL, to: localURL)
		} catch {
			// No worker was started, so no callback will ever run these.
			// The caller reports the thrown error instead.
			releaseTransport("Gate4 install")
			gate4RetryPlan.end()
			gate4Completion = nil
			gate4Progress = nil
			gate4Staged = nil
			throw error
		}

		ZagLogger.shared.info("RPPairing", "Gate4 install starting | deviceIP=\(deviceIP) | ipa=\(sourceURL.lastPathComponent)")
		gate4StagedIPA = localURL
		gate4State = .starting
		recordGate4Event("IPA staged; requesting native Gate4 worker startup")
		if !startGate4Worker(deviceIP: deviceIP, ipa: localURL) {
			releaseTransport("Gate4 install")
			gate4RetryPlan.end()
			recordGate4Event("Native Gate4 worker failed to start")
			ZagLogger.shared.error("RPPairing", gate4LastEvent)
			let error = Gate4InstallError.couldNotStart
			gate4State = .failed(error.localizedDescription)
			gate4Completion = nil
			gate4Progress = nil
			gate4Staged = nil
			throw error
		}
		recordGate4Event("Native Gate4 worker accepted startup; awaiting callback")
		ZagLogger.shared.info("RPPairing", gate4LastEvent)
	}

	private func startGate4Worker(deviceIP: String, ipa: URL) -> Bool {
		if transport.isLegacy {
			return legacyWorker.install(ipa: ipa, emit: zagLegacyEmit { $0.receiveGate4(code: $1, message: $2) })
		}
		return ZagDeviceLink.controlEndpoint(address: deviceIP).withCString { ip in
			Self.pairingFileURL.path.withCString { pairingPath in
				ipa.path.withCString { ipaPath in
					zag_gate4_install(ip, pairingPath, ipaPath, zagGate4Callback)
				}
			}
		}
	}

	/// Runs the same staged IPA again after a transient, pre-installation
	/// failure. The transport stays owned throughout, so nothing else can
	/// start in between, and the caller still receives exactly one result.
	private func retryGate4(after delay: TimeInterval, kind: ZagRPPairingFailureKind, message: String) {
		guard let ipa = gate4StagedIPA else { return }
		recordGate4Event("Gate4 \(kind) before installation; retry \(gate4RetryPlan.retriesUsed) in \(Int(delay)) s: \(message)")
		ZagLogger.shared.warning("RPPairing", gate4LastEvent)
		gate4State = .starting
		NotificationCenter.default.post(name: .zagDeviceLinkRecheckRequested, object: nil)
		Task { @MainActor [weak self] in
			try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
			// Retry only while the tunnel is plausibly there. With no tunnel
			// interface and no answer, the tunnel is off: fail now rather than
			// spend another full connection timeout.
			let tunnel = ZagTunnelInterface.containsLocalTunnel(ZagTunnelInterface.current())
			let probe = await ZagEndpointProbe.connect(host: self?.gate4DeviceIP ?? ZagDeviceLink.peerAddress, timeout: 2)
			guard let self, self.gate4RetryPlan.active else { return }
			if ZagDeviceLinkModel.tunnelIsDown(probe, interfacePresent: tunnel) {
				self.gate4RetryPlan.end()
				self.receiveGate4(code: -4, message: message)
				return
			}
			self.gate4AttemptEvents = []
			self.gate4SelfUpdateCommandSent = false
			self.gate4UpgradeAcknowledged = false
			if !self.startGate4Worker(deviceIP: self.gate4DeviceIP, ipa: ipa) {
				self.gate4RetryPlan.end()
				self.receiveGate4(code: -4, message: Gate4InstallError.couldNotStart.localizedDescription)
			}
		}
	}

	private func publishReadiness(_ readiness: ZagRPPairingReadiness) {
		NotificationCenter.default.post(name: .zagRPPairingReadinessDidChange, object: readiness)
	}

	/// Health checks on an experimental endpoint never change the toolbar.
	private func publishGate2Readiness(_ readiness: ZagRPPairingReadiness) {
		guard gate2Endpoint.publishesReadiness else { return }
		publishReadiness(readiness)
	}

	fileprivate func receiveGate4(code: Int32, message: String) {
		gate4AttemptEvents.append(ZagGate4Event(code: code, message: message))
		// Percentages arrive up to a hundred times per phase on the main
		// thread. Keep the diagnostic record and log at the same ten-point
		// cadence as view invalidation; the retry policy still sees every event.
		var percentage: Gate4State?
		if code == 208 { percentage = Int(message).map { .uploading($0) } }
		if code == 206 { percentage = Int(message).map { .progress($0) } }
		if percentage == nil || Self.gate4StateInvalidatesViews(from: gate4State, to: percentage!) {
			recordGate4Event("Gate4 callback \(code): \(message)")
			// Record native installation stages for diagnostics.
			if code == 206 {
				ZagLogger.shared.info("RPPairing", "Gate4 install progress: \(message)%")
			} else {
				ZagLogger.shared.info("RPPairing", "Gate4 callback stage=\(code) detail=\(message)")
			}
		}
		switch code {
		case 201: gate4State = .starting
		case 202:
			gate4State = .pairVerified
			publishReadiness(.verified(Date()))
		case 203: gate4State = .tunnel
		case 204: gate4State = .rsd
		case 205: gate4State = .installing
		case 208:
			if let percent = Int(message), (0...100).contains(percent) {
				gate4State = .uploading(percent)
			}
		case 209:
			gate4State = .staged
			// Same main-thread turn as the stage change, so the screen never
			// renders the stage without the attempt's handoff state.
			gate4Staged?()
		case 210:
			gate4SelfUpdateCommandSent = true
			gate4State = .upgradeSubmitted
		case 211:
			// The native worker has received an error-free installer reply.
			// Keep the lease: iOS may still need the connection.
			if gate4SelfUpdateCommandSent && isGate4Running {
				gate4UpgradeAcknowledged = true
			}
		case 206:
			if let percent = Int(message), (0...100).contains(percent) {
				gate4State = .progress(percent)
				gate4Progress?(percent)
			}
		case 207:
			ZagLogger.shared.info("RPPairing", "Gate4 install completed")
			gate4State = .complete
			gate4UpgradeAcknowledged = false
			gate4SelfUpdateCommandSent = false
			gate4RetryPlan.end()
			releaseTransport("Gate4 install")
			gate4Completion?(.success(()))
			gate4Completion = nil
			gate4Progress = nil
			gate4Staged = nil
		case -4:
			let installationStarted = gate4AttemptEvents.contains { Self.gate4InstallationCodes.contains($0.code) }
			let kind = ZagRPPairingFailure.classify(message, installationStarted: installationStarted)
			if gate4RetryEnabled, let delay = gate4RetryPlan.delayAfterFailure(kind) {
				retryGate4(after: delay, kind: kind, message: message)
				return
			}
			gate4RetryPlan.end()
			if kind != .installation && kind != .other { publishReadiness(.failed(kind, Date())) }
			releaseTransport("Gate4 install")
			gate4SelfUpdateCommandSent = false
			gate4UpgradeAcknowledged = false
			ZagLogger.shared.error("RPPairing", "Gate4 install failed (\(kind)): \(message)")
			gate4State = .failed(message)
			let error: Gate4InstallError = gate4RetryEnabled
				? .classifiedFailure(message, kind)
				: .installFailed(message)
			gate4Completion?(.failure(error))
			gate4Completion = nil
			gate4Progress = nil
			gate4Staged = nil
		default: break
		}
	}

	/// Persist the deliberate stop separately from a native success callback.
	func recordSelfUpdateVPNShutdown() {
		recordGate4Event("Upgrade transmitted; no acknowledgement after 3 seconds; requesting Zag VPN shutdown for replacement")
		_ = UserDefaults.standard.synchronize()
	}

    func recordSelfUpdateRestartReady() {
        recordGate4Event("Zag VPN disconnected; restart available; replacement not yet verified")
        _ = UserDefaults.standard.synchronize()
    }

	/// A user-initiated exit is allowed only once the exact self-update
	/// Upgrade request has been transmitted. It is not proof of acceptance.
	/// Caller may terminate the process only after this record is flushed.
	func recordConfirmedSelfUpdateClose() -> Bool {
		guard gate4SelfUpdateCommandSent, isGate4Running else { return false }
		recordGate4Event("User chose to close Zag Store after Upgrade transmission")
		return UserDefaults.standard.synchronize()
	}


	func uninstallGate4App(
		bundleID: String,
		deviceIP: String = ZagDeviceLink.peerAddress,
		completion: @escaping (Result<Void, Error>) -> Void
	) throws {
		guard !gate4UninstallRunning else {
			throw Gate4UninstallError.alreadyRunning
		}
		guard !bundleID.isEmpty else {
			throw Gate4UninstallError.invalidBundleID
		}
		guard acquireTransport("Gate4 uninstall") else { throw Gate4UninstallError.alreadyRunning }

		gate4UninstallRunning = true
		gate4UninstallCompletion = completion
		let started = transport.isLegacy
			? legacyWorker.uninstall(bundleID: bundleID, emit: zagLegacyEmit { $0.receiveGate4Uninstall(code: $1, message: $2) })
			: ZagDeviceLink.controlEndpoint(address: deviceIP).withCString { ip in
			Self.pairingFileURL.path.withCString { pairingPath in
				bundleID.withCString { bundleID in
					zag_gate4_uninstall(ip, pairingPath, bundleID, zagGate4UninstallCallback)
				}
			}
		}
		if !started {
			releaseTransport("Gate4 uninstall")
			gate4UninstallRunning = false
			gate4UninstallCompletion = nil
			throw Gate4UninstallError.couldNotStart
		}
	}

	fileprivate func receiveGate4Uninstall(code: Int32, message: String) {
		switch code {
		case 307:
			releaseTransport("Gate4 uninstall")
			gate4UninstallRunning = false
			let completion = gate4UninstallCompletion
			gate4UninstallCompletion = nil
			completion?(.success(()))
		case -5:
			releaseTransport("Gate4 uninstall")
			gate4UninstallRunning = false
			let completion = gate4UninstallCompletion
			gate4UninstallCompletion = nil
			completion?(.failure(Gate4UninstallError.uninstallFailed(message)))
		default:
			break
		}
	}

	func installPairingFileInSideStore(
		bundleID: String = "com.SideStore.SideStore",
		deviceIP: String = ZagDeviceLink.peerAddress
	) throws {
		guard !houseArrestPairingInstallRunning else { return }
		if let reason = transport.unsupportedReason(.sideStorePairingTransfer) {
			houseArrestPairingInstallError = reason
			return
		}
		guard pairingFileExists else { throw InstalledAppsError.notPaired }
		guard acquireTransport("SideStore pairing transfer") else { throw InstalledAppsError.alreadyRunning }

		houseArrestPairingInstallRunning = true
		houseArrestPairingInstallStatus = "Starting…"
		houseArrestPairingInstallError = nil
		let started = ZagDeviceLink.controlEndpoint(address: deviceIP).withCString { ip in
			Self.pairingFileURL.path.withCString { pairingPath in
				bundleID.withCString { bundleID in
					zag_house_arrest_install_pairing_file(ip, pairingPath, bundleID, zagHouseArrestPairingInstallCallback)
				}
			}
		}
		if !started {
			releaseTransport("SideStore pairing transfer")
			houseArrestPairingInstallRunning = false
			houseArrestPairingInstallError = "The pairing file transfer could not be started."
		}
	}

	fileprivate func receiveHouseArrestPairingInstall(code: Int32, message: String) {
		switch code {
		case 611, 612, 613, 614, 615:
			houseArrestPairingInstallRunning = true
			houseArrestPairingInstallStatus = message
		case 616:
			releaseTransport("SideStore pairing transfer")
			houseArrestPairingInstallRunning = false
			houseArrestPairingInstallStatus = message
			ZagLogger.shared.info("RPPairing", "SideStore pairing transfer complete | \(message)")
		case -9:
			releaseTransport("SideStore pairing transfer")
			houseArrestPairingInstallRunning = false
			houseArrestPairingInstallError = message
			ZagLogger.shared.error("RPPairing", "SideStore pairing transfer failed: \(message)")
		default:
			break
		}
	}

	func listSharedDocuments(
		bundleID: String,
		deviceIP: String = ZagDeviceLink.peerAddress
	) throws {
		guard !houseArrestRunning else { return }
		if let reason = transport.unsupportedReason(.sharedDocuments) {
			houseArrestError = reason
			return
		}
		guard pairingFileExists else { throw InstalledAppsError.notPaired }
		guard !bundleID.isEmpty else { return }
		guard acquireTransport("House Arrest") else { throw InstalledAppsError.alreadyRunning }

		houseArrestRunning = true
		houseArrestBundleID = nil
		houseArrestDocuments = []
		houseArrestError = nil
		let started = ZagDeviceLink.controlEndpoint(address: deviceIP).withCString { ip in
			Self.pairingFileURL.path.withCString { pairingPath in
				bundleID.withCString { bundleID in
					zag_house_arrest_list_documents(ip, pairingPath, bundleID, zagHouseArrestCallback)
				}
			}
		}
		if !started {
			releaseTransport("House Arrest")
			houseArrestRunning = false
			houseArrestError = "The House Arrest probe could not be started."
		}
	}

	fileprivate func receiveHouseArrest(code: Int32, message: String) {
		switch code {
		case 601:
			houseArrestRunning = true
		case 602:
			houseArrestBundleID = message
		case 603, 604:
			ZagLogger.shared.info("RPPairing", "House Arrest | \(message)")
		case 605:
			houseArrestDocuments = message.isEmpty ? [] : message.split(separator: "\t").map(String.init)
		case 606:
			releaseTransport("House Arrest")
			houseArrestRunning = false
			ZagLogger.shared.info("RPPairing", "House Arrest probe complete | \(message)")
		case -8:
			releaseTransport("House Arrest")
			houseArrestRunning = false
			houseArrestError = message
			ZagLogger.shared.error("RPPairing", "House Arrest probe failed: \(message)")
		default:
			break
		}
	}

	func refreshInstalledApps(
		deviceIP: String = ZagDeviceLink.peerAddress,
		joinExisting: Bool = false,
		completion: ((Result<Set<String>, Error>) -> Void)? = nil
	) throws {
		guard hasSavedPairing else { throw InstalledAppsError.notPaired }
		if installedAppsState == .refreshing {
			guard joinExisting, installedAppsEndpoint == deviceIP else { throw InstalledAppsError.alreadyRunning }
			let previous = installedAppsCompletion
			installedAppsCompletion = { result in
				previous?(result)
				completion?(result)
			}
			return
		}
		guard acquireTransport("Installed apps inventory") else { throw InstalledAppsError.alreadyRunning }

		pendingInstalledApps.removeAll(keepingCapacity: true)
		installedAppsEndpoint = deviceIP
		installedAppsIdentityMismatch = false
		installedAppsCompletion = completion
		ZagLogger.shared.info("RPPairing", "Installed-app inventory refresh starting | deviceIP=\(deviceIP)")
		installedAppsState = .refreshing
		pendingLegacyDescriptor = nil
		let started = transport.isLegacy
			? legacyWorker.installedApps(emit: zagLegacyEmit { $0.receiveInstalledApps(code: $1, message: $2) })
			: ZagDeviceLink.controlEndpoint(address: deviceIP).withCString { ip in
				Self.pairingFileURL.path.withCString { pairingPath in
					zag_installed_apps(ip, pairingPath, zagInstalledAppsCallback)
				}
			}
		if !started {
			releaseTransport("Installed apps inventory")
			installedAppsState = .failed(InstalledAppsError.couldNotStart.localizedDescription)
			installedAppsCompletion = nil
			throw InstalledAppsError.couldNotStart
		}
	}

	fileprivate func receiveInstalledApps(code: Int32, message: String) {
		switch code {
		case 401:
			pendingInstalledApps.removeAll(keepingCapacity: true)
			installedAppsState = .refreshing
		case 402:
			let fields = message.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
			guard let bundleID = fields.first, !bundleID.isEmpty else { break }
			let info = InstalledAppInfo(
				bundleID: bundleID,
				version: fields.indices.contains(1) ? fields[1] : "",
				build: fields.indices.contains(2) ? fields[2] : "",
				name: fields.indices.contains(3) ? fields[3] : "",
				executable: fields.indices.contains(4) ? fields[4] : "",
				minimumOSVersion: fields.indices.contains(5) ? fields[5] : "",
				applicationType: fields.indices.contains(6) ? fields[6] : "",
				signerIdentity: fields.indices.contains(7) ? fields[7] : ""
			)
			pendingInstalledApps[bundleID] = info
		case 404:
			installedAppsDebugKeys = message
			ZagLogger.shared.info("RPPairing", "Installed-app metadata keys | \(message)")
		case 406:
			// Lockdown only: the session's device name and model, sent before 405.
			let fields = message.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
			pendingLegacyDescriptor = (fields.first ?? "", fields.count > 1 ? fields[1] : "")
		case 405:
			guard installedAppsEndpoint == ZagDeviceLink.peerAddress,
				  let device = ZagPairedDeviceIdentity(
					name: pairedIdentity?.name ?? pendingLegacyDescriptor?.name ?? "",
					model: pairedIdentity?.model ?? pendingLegacyDescriptor?.model ?? "",
					udid: message) else { break }
			// A lockdown record that names a device must name this one.
			if transport.isLegacy, let claimed = legacyRecord?.claimedUDID,
			   claimed.caseInsensitiveCompare(device.udid) != .orderedSame {
				installedAppsIdentityMismatch = true
				break
			}
			if let known = pairedIdentity {
				installedAppsIdentityMismatch = known.udid != device.udid
			} else {
				savePairedIdentity(device)
			}
		case 403:
			if installedAppsIdentityMismatch {
				receiveInstalledApps(code: -6, message: "The connected \(ZagDeviceWording.noun) does not match the saved pairing identity.")
				return
			}
			releaseTransport("Installed apps inventory")
			ZagLogger.shared.info("RPPairing", "Installed-app inventory loaded | count=\(Int(message) ?? pendingInstalledApps.count)")
			installedApps = pendingInstalledApps
			installedBundleIDs = Set(installedApps.keys)
			installedAppsState = .loaded(Int(message) ?? installedBundleIDs.count)
			let completion = installedAppsCompletion
			installedAppsCompletion = nil
			completion?(.success(installedBundleIDs))
		case -6:
			releaseTransport("Installed apps inventory")
			ZagLogger.shared.error("RPPairing", "Installed-app inventory failed: \(message)")
			pendingInstalledApps.removeAll(keepingCapacity: true)
			installedAppsState = .failed(message)
			let completion = installedAppsCompletion
			installedAppsCompletion = nil
			completion?(.failure(InstalledAppsError.refreshFailed(message)))
		default:
			break
		}
	}

	func refreshInstalledAppIcons(
		bundleIDs: [String],
		deviceIP: String = ZagDeviceLink.peerAddress
	) throws {
		guard !installedAppIconsRefreshing else { return }
		guard pairingFileExists else { throw InstalledAppsError.notPaired }

		let requested = Array(Set(bundleIDs.filter { !$0.isEmpty })).sorted()
		guard !requested.isEmpty else { return }
		guard acquireTransport("Installed app icons") else { throw InstalledAppsError.alreadyRunning }

		let directory = FileManager.default.urls(
			for: .cachesDirectory,
			in: .userDomainMask
		).first!
			.appendingPathComponent("ZagStore/InstalledAppIcons", isDirectory: true)
		do {
			try FileManager.default.createDirectory(
				at: directory,
				withIntermediateDirectories: true
			)
		} catch {
			releaseTransport("Installed app icons")
			throw error
		}

		installedAppIconsRefreshing = true
		let joined = requested.joined(separator: "\t")
		let started = transport.isLegacy
			? legacyWorker.icons(bundleIDs: requested, output: directory, emit: zagLegacyEmit { $0.receiveInstalledAppIcons(code: $1, message: $2) })
			: ZagDeviceLink.controlEndpoint(address: deviceIP).withCString { ip in
			Self.pairingFileURL.path.withCString { pairingPath in
				joined.withCString { bundleIDs in
					directory.path.withCString { outputDirectory in
						zag_installed_app_icons(
							ip,
							pairingPath,
							bundleIDs,
							outputDirectory,
							zagInstalledAppIconsCallback
						)
					}
				}
			}
		}

		if !started {
			releaseTransport("Installed app icons")
			installedAppIconsRefreshing = false
			throw InstalledAppsError.couldNotStart
		}
	}

	fileprivate func receiveInstalledAppIcons(code: Int32, message: String) {
		switch code {
		case 501:
			installedAppIconsRefreshing = true
		case 502:
			let fields = message.split(
				separator: "\t",
				maxSplits: 1,
				omittingEmptySubsequences: false
			).map(String.init)
			guard fields.count == 2, !fields[0].isEmpty else { break }
			installedAppIconURLs[fields[0]] = URL(fileURLWithPath: fields[1])
		case 503, -7:
			releaseTransport("Installed app icons")
			installedAppIconsRefreshing = false
		default:
			break
		}
	}

	/// The provisioning profiles installed on the device, exactly as it
	/// returns them (misagent, read only). Used to confirm which profile, and
	/// so which expiry, an app signed by Zag Store was installed with.
	func readInstalledProfiles(
		deviceIP: String = ZagDeviceLink.peerAddress,
		completion: @escaping (Result<[Data], Error>) -> Void
	) {
		manageProfiles(deviceIP: deviceIP, installing: nil, completion: completion)
	}

	func installProfiles(_ profiles: [Data], deviceIP: String = ZagDeviceLink.peerAddress) async throws -> [Data] {
		let input = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		try FileManager.default.createDirectory(at: input, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
		defer { try? FileManager.default.removeItem(at: input) }
		for (index, profile) in profiles.enumerated() {
			try profile.write(to: input.appendingPathComponent("\(index).mobileprovision"), options: .atomic)
		}
		return try await withCheckedThrowingContinuation { continuation in
			manageProfiles(deviceIP: deviceIP, installing: input) { continuation.resume(with: $0) }
		}
	}

	private func manageProfiles(deviceIP: String, installing input: URL?, completion: @escaping (Result<[Data], Error>) -> Void) {
		guard installedProfilesCompletion == nil else { return completion(.failure(InstalledAppsError.alreadyRunning)) }
		guard pairingFileExists else { return completion(.failure(InstalledAppsError.notPaired)) }
		guard acquireTransport("Installed profiles") else { return completion(.failure(InstalledAppsError.alreadyRunning)) }

		let directory = FileManager.default.temporaryDirectory
			.appendingPathComponent("ZagStore-InstalledProfiles-\(UUID().uuidString)", isDirectory: true)
		installedProfilesDirectory = directory
		installedProfilesCompletion = completion
		let started = transport.isLegacy
			? legacyWorker.profiles(output: directory, installing: input, emit: zagLegacyEmit { $0.receiveInstalledProfiles(code: $1, message: $2) })
			: ZagDeviceLink.controlEndpoint(address: deviceIP).withCString { ip in
			Self.pairingFileURL.path.withCString { pairingPath in
				directory.path.withCString { outputDirectory in
					if let input {
						return input.path.withCString {
							zag_install_profiles(ip, pairingPath, outputDirectory, $0, zagInstalledProfilesCallback)
						}
					}
					return zag_installed_profiles(ip, pairingPath, outputDirectory, zagInstalledProfilesCallback)
				}
			}
		}
		if !started {
			finishInstalledProfiles(.failure(InstalledAppsError.couldNotStart))
		}
	}

	fileprivate func receiveInstalledProfiles(code: Int32, message: String) {
		switch code {
		case 603:
			// Read every file the core wrote, in order, then remove the folder.
			guard let count = Int(message), (0...10_000).contains(count) else {
				finishInstalledProfiles(.failure(InstalledAppsError.refreshFailed("Invalid installed-profile count.")))
				return
			}
			let profiles = (0..<count).compactMap { index in
				installedProfilesDirectory.flatMap { try? Data(contentsOf: $0.appendingPathComponent("\(index).mobileprovision")) }
			}
			finishInstalledProfiles(profiles.count == count ? .success(profiles) : .failure(InstalledAppsError.refreshFailed("An installed profile could not be read.")))
		case -8:
			ZagLogger.shared.error("RPPairing", "Installed-profile listing failed: \(message)")
			finishInstalledProfiles(.failure(InstalledAppsError.refreshFailed(message)))
		default:
			break
		}
	}

	private func finishInstalledProfiles(_ result: Result<[Data], Error>) {
		releaseTransport("Installed profiles")
		if let directory = installedProfilesDirectory { try? FileManager.default.removeItem(at: directory) }
		installedProfilesDirectory = nil
		let completion = installedProfilesCompletion
		installedProfilesCompletion = nil
		completion?(result)
	}

	func isInstalled(bundleID: String) -> Bool {
		installedBundleIDs.contains(bundleID)
	}

	func installedAppInfo(bundleID: String) -> InstalledAppInfo? {
		installedApps[bundleID]
	}

	/// Change only the TCP control port; keep the paired device and credentials.
	/// No running worker or device operation may be interrupted.
	private var canChangeControlPort: Bool {
		!isRunning && !isGate2Running && !isTransportBusy && !localPairingCleanupPending &&
		!ZagDeviceOperationCoordinator.shared.isBusy
	}

	func selectControlPort(_ port: UInt16) -> Bool {
		guard port != 0, canChangeControlPort else { return false }
		UserDefaults.standard.set(true, forKey: ZagDeviceLink.manualControlPortKey)
		return changeControlPort(port)
	}

	func useAutomaticControlPort() -> Bool {
		guard canChangeControlPort else { return false }
		UserDefaults.standard.removeObject(forKey: ZagDeviceLink.manualControlPortKey)
		ZagLocalVPNMonitor.shared.requestPortDiscovery()
		return true
	}

	func acceptDiscoveredControlPort(_ port: UInt16) -> Bool {
		guard ZagDeviceLink.automaticControlPort, hasSavedPairing,
		      canChangeControlPort, port != 0, port != ZagDeviceLink.rsdPort else { return false }
		return changeControlPort(port, refreshImmediately: false)
	}

	private func changeControlPort(_ port: UInt16, refreshImmediately: Bool = true) -> Bool {
		guard port != ZagDeviceLink.rsdPort else { return true }
		UserDefaults.standard.set(Int(port), forKey: ZagDeviceLink.controlPortKey)
		gate2Steps = []
		gate2Failure = nil
		gate2ControlPort = port
		gate2Endpoint = .zagVPN
		gate2State = .idle
		ZagLocalVPNMonitor.shared.controlPortChanged(refreshImmediately: refreshImmediately)
		return true
	}

	func startGate2Probe(endpoint: ZagRPPairingEndpoint = .zagVPN) {
        guard !localPairingCleanupPending else {
            gate2State = .failed("Retry Local Cleanup before checking pairing again.")
            return
        }
		guard !isRunning, !isGate2Running else { return }
		let deviceIP = endpoint.address
		guard acquireTransport("Gate2 health probe") else {
			// Manual diagnostics should run after background inventory finishes.
			pendingGate2Endpoint = endpoint
			gate2State = .starting
			ZagLogger.shared.info("RPPairing", "Gate2 health probe queued behind active transport")
			return
		}
		ZagLogger.shared.info("RPPairing", "Gate2 health probe starting | deviceIP=\(deviceIP)")
		gate2Endpoint = endpoint
		gate2ControlPort = ZagDeviceLink.rsdPort
		gate2Steps = []
		gate2Failure = nil
		gate2DeviceInfo = nil
		gate2LastAppResult = nil
		gate2StartedAt = Date()
		gate2State = .starting
		if transport.isLegacy { gate2ControlPort = ZagDeviceTransport.lockdownPort }
		let started = transport.isLegacy
			? legacyWorker.healthCheck(emit: zagLegacyEmit { $0.receiveGate2(code: $1, message: $2) })
			: ZagDeviceLink.controlEndpoint(address: deviceIP, port: gate2ControlPort).withCString { ip in
			Self.pairingFileURL.path.withCString { pairingPath in
				(Bundle.main.bundleIdentifier ?? "").withCString { bundle in
					zag_gate2_probe(ip, pairingPath, bundle, zagGate2Callback)
				}
			}
		}
		if !started {
			releaseTransport("Gate2 health probe")
			gate2State = .failed("The Gate 2 probe could not be started.")
		}
	}

	fileprivate func receiveGate2(code: Int32, message: String) {
		guard transportOwner == "Gate2 health probe" else { return }
		recordGate2Step(code: code, message: message)
		switch code {
		case 101:
			gate2State = .starting
		case 102:
			gate2State = .lockdown(message)
		case 103:
			gate2State = .pairing(message)
		case 114:
			// Diagnostic sessions only: the unauthenticated handshake finished.
			gate2State = .pairing(message)
		case 104:
			gate2State = .pairRecord(message)
			// The iPhone accepted the saved credentials over the real transport.
			publishGate2Readiness(.verified(Date()))
		case 105:
			gate2State = .coreDevice(message)
		case 106:
			gate2State = .rsd(message)
		case 107:
			let fields = message.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
			let info = (
				name: fields.indices.contains(0) ? fields[0] : "This \(ZagDeviceWording.noun)",
				model: fields.indices.contains(1) ? fields[1] : "",
				version: fields.indices.contains(2) ? fields[2] : "",
				build: fields.indices.contains(3) ? fields[3] : ""
			)
			gate2DeviceInfo = info
			if transport.isLegacy {
				legacyDeveloperMode = fields.indices.contains(4) ? (fields[4] == "1" ? true : fields[4] == "0" ? false : nil) : nil
			}
			gate2State = .deviceInfo(name: info.name, model: info.model, version: info.version, build: info.build)
		case 108:
			gate2State = .installationProxy(message)
		case 109:
			let fields = message.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
			let result = (
				fields.indices.contains(0) ? (Int(fields[0]) ?? 0) : 0,
				fields.indices.contains(1) ? fields[1] == "true" : false
			)
			gate2LastAppResult = result
			gate2State = .installedApps(userAppCount: result.0, zagStoreFound: result.1)
		case 110:
			gate2State = .afc(message)
		case 111:
			gate2State = .stagingWrite(message)
		case 112:
			gate2State = .stagingVerify(message)
		case 113:
			releaseTransport("Gate2 health probe")
			ZagLogger.shared.info("RPPairing", "Gate2 health probe completed")
			let previous = gate2DeviceInfo ?? (name: "This \(ZagDeviceWording.noun)", model: "", version: "", build: "")
			let appResult: (Int, Bool)
			switch gate2LastAppResult {
			case .some(let result): appResult = result
			case .none: appResult = (0, false)
			}
			publishGate2Readiness(.verified(Date()))
			gate2State = .complete(
				name: previous.name,
				model: previous.model,
				version: previous.version,
				build: previous.build,
				userAppCount: appResult.0,
				zagStoreFound: appResult.1
			)
		case -2:
			releaseTransport("Gate2 health probe")
			ZagLogger.shared.error("RPPairing", "Gate2 health probe failed: \(message)")
			gate2Failure = message
			let kind = ZagRPPairingFailure.classify(message, installationStarted: false)
			if kind != .other { publishGate2Readiness(.failed(kind, Date())) }
			gate2State = .failed(message)
			if kind == .deviceUnreachable, gate2Endpoint == .zagVPN, ZagDeviceLink.automaticControlPort {
				ZagLocalVPNMonitor.shared.startIfNeeded()
				ZagLocalVPNMonitor.shared.refresh()
			}
		default:
			break
		}
	}

	private func recordGate2Step(code: Int32, message: String) {
		let stage: String
		var detail = message
		switch code {
		case 101:
			stage = "Start"
			let networks = ZagLocalVPNMonitor.shared.physicalNetworks
			let tunnels = ZagLocalVPNMonitor.tunnelInterfaceNames()
			detail = "endpoint \(gate2Endpoint.address):\(gate2ControlPort) (\(gate2Endpoint.label)); network \(networks.isEmpty ? "none" : networks.joined(separator: ", ")); tunnel interface \(tunnels.isEmpty ? "not present" : tunnels.joined(separator: ", "))"
		case 102: stage = "TCP connection to \(gate2Endpoint.address):\(gate2ControlPort)"
		case 103: stage = "Handshake started"
		case 114: stage = "Handshake completed; Pair-Verify started"
		case 104: stage = "Pair-Verify succeeded (credentials accepted)"
		case 105: stage = "TLS-PSK device tunnel"
		case 106: stage = "RSD"
		case 107:
			stage = "Device information"
			// Never record the device name.
			let fields = message.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
			detail = fields.dropFirst().filter { !$0.isEmpty }.joined(separator: ", ")
		case 108: stage = "Installation Proxy"
		case 109: stage = "Installed Apps Lookup"
		case 110: stage = "AFC"
		case 111: stage = "PublicStaging Write"
		case 112: stage = "PublicStaging Verify"
		case 113: stage = "Complete"
		case -2:
			let reached = gate2Steps.last?.stage ?? "Start"
			stage = "After \(reached)"
		default: return
		}
		let elapsed = Int(Date().timeIntervalSince(gate2StartedAt) * 1000)
		gate2Steps.append(ZagDiagnosticStep(stage: stage, detail: detail, elapsedMilliseconds: elapsed, failed: code == -2))
	}

	#if ZAG_BYOC_HANDOFF
	var hasAnyStoredPairingForHandoff: Bool {
		Self.legacyPairingStore.hasPairingFile || Self.legacyPairingStore.hasPendingReplacement
			|| FileManager.default.fileExists(atPath: Self.pairingFileURL.path) || localPairingCleanupPending
	}
	#endif

	var pairingFileExists: Bool {
		if transport.isLegacy { return Self.legacyPairingStore.hasPairingFile }
		return FileManager.default.fileExists(atPath: Self.pairingFileURL.path)
	}

	func pairingFileForExport() throws -> URL {
		guard pairingFileExists else {
			throw PairingExportError.notPaired
		}

		let exportURL = FileManager.default.temporaryDirectory
			.appendingPathComponent("ZagStore.mobiledevicepairing", isDirectory: false)

		try? FileManager.default.removeItem(at: exportURL)
		try FileManager.default.copyItem(at: transport.isLegacy ? Self.legacyPairingStore.pairingURL : Self.pairingFileURL, to: exportURL)
		return exportURL
	}

	func start() {
		if let reason = transport.unsupportedReason(.createPairing) {
			state = .failed(reason)
			return
		}
        guard !localPairingCleanupPending else {
            state = .failed("Retry Local Cleanup before starting pairing again.")
            return
        }
		guard !isRunning else { return }
		guard !isTransportBusy else {
			state = .failed("An installation or device check is in progress. Try again when it finishes.")
			return
		}
		ZagLogger.shared.info("RPPairing", "Pairing session starting")
		// The PIN is generated after iOS connects while the user is normally in
		// Settings > Developer Mode. Ask for notification permission up front so
		// the code can be surfaced without forcing a blind app switch.
		Task { @MainActor in
			_ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
		}
		let returnAction = UNNotificationAction(
			identifier: "zag-rppairing-return",
			title: "Return to Zag Store",
			options: [.foreground]
		)
		let category = UNNotificationCategory(
			identifier: "zag-rppairing-pin-category",
			actions: [returnAction],
			intentIdentifiers: [],
			options: []
		)
		ZagAppleIDExpirationNotifications.shared.registerCategory(category)
		advertiser.stop()
		beginPairingBackgroundTime()
		state = .starting
		pendingGate2Endpoint = nil
		gate2Steps = []
		gate2Failure = nil
		gate2State = .idle

        pairingSessionCounter &+= 1
        if pairingSessionCounter == 0 { pairingSessionCounter = 1 }
        let session = pairingSessionCounter
        activePairingSession = session
		let started = Self.resolvePairingHostName().withCString { hostName in
			Self.pairingFileURL.path.withCString { outputPath in
				zag_rppairing_start_scoped(hostName, outputPath, session, zagRPPairingCallback)
			}
		}
		if !started {
            activePairingSession = nil
			endPairingBackgroundTime()
			state = .failed("The pairing engine is unavailable or a previous attempt is closing. Try again.")
			return
		}
	}

	func resetStatus() {
		guard !isRunning else { return }
		advertiser.stop()
		endPairingBackgroundTime()
		pairedIdentity = transport.isLegacy
			? Self.restoreLegacyIdentity()
			: Self.savedPairing.restore(cleanupPending: localPairingCleanupPending)
		restorePairingStatus()
	}

    /// Forgets only this app's local material; system trust must be removed in Settings.
	func forgetPairing() throws {
        guard !isRunning && !isGate2Running && !isGate4Running && !isTransportBusy else {
            throw PairingResetError.busy
        }
        advertiser.stop()
        endPairingBackgroundTime()
        if transport.isLegacy {
            HeartbeatManager.shared.stop()
            defer { legacyPairingChanged() }
            do { try Self.legacyPairingStore.remove() } catch {
                invalidateLocalPairingStatus()
                throw error
            }
            invalidateLocalPairingStatus()
            return
        }
        let removal = ZagLocalPairingRemoval(pairingRecord: Self.pairingFileURL, hostIdentity: Self.hostIdentityURL, env: .init(
            exists: ZagLocalPairingRemoval.fileExists,
            remove: ZagLocalPairingRemoval.removeFile,
            setPending: { pending in
                UserDefaults.standard.set(pending, forKey: ZagLocalPairingRemoval.pendingKey)
                self.localPairingCleanupPending = pending
            }
        ))
        do { try removal.run() } catch {
            invalidateLocalPairingStatus()
            throw error
        }
        invalidateLocalPairingStatus()
    }

    private func invalidateLocalPairingStatus() {
        pairedIdentity = nil
        try? FileManager.default.removeItem(at: Self.savedPairing.metadata)
        gate2DeviceInfo = nil
        gate2LastAppResult = nil
        gate2State = .idle
        gate4State = .idle
        state = .idle
        publishReadiness(.failed(.pairingFile, Date()))
    }

	fileprivate func receive(session: UInt64, code: Int32, message: String) {
        // A callback from a cancelled or previous worker cannot affect this attempt.
        guard activePairingSession == session, isRunning else { return }
		switch code {
		case 1:
			state = .starting
		case 2:
			startNativeBonjour(from: message)
		case 3:
			state = .connected
		case 4:
			state = .pin(message)
            guard let content = ZagPairingCodeNotification.content(for: message) else { return }
			UNUserNotificationCenter.current().add(
				UNNotificationRequest(
					identifier: "zag-rppairing-pin",
					content: content,
					trigger: nil
				)
			)
		case 5:
            activePairingSession = nil
			ZagLogger.shared.info("RPPairing", "Pairing completed")
			advertiser.stop()
			let fields = message.split(separator: "|", omittingEmptySubsequences: false)
			let deviceName = fields.first.map(String.init) ?? "This \(ZagDeviceWording.noun)"
			if fields.count == 3, let identity = ZagPairedDeviceIdentity(name: deviceName, model: String(fields[1]), udid: String(fields[2])) {
				savePairedIdentity(identity)
			}
			restorePairingStatus()
			guard hasSavedPairing, case .paired = state else {
				endPairingBackgroundTime()
				state = .failed("Pairing completed, but the saved device identity could not be verified.")
				return
			}
			ZagAppOperationRecorder.record(ZagAppOperationEvent(kind: .devicePaired, name: "This \(ZagDeviceWording.noun)"))

			// The PIN notification has served its purpose once iOS accepts the code.
			// Replace it with a fresh completion notification so the user still has
			// a foreground action back to Zag Store while Settings remains open.
			UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ["zag-rppairing-pin"])
			UNUserNotificationCenter.current().removeDeliveredNotifications(
				withIdentifiers: ["zag-rppairing-pin"]
			)
			let content = UNMutableNotificationContent()
			content.title = "Pairing Complete"
			content.body = "\(deviceName) is paired with Zag Store. Tap to return."
			content.sound = .default
			content.categoryIdentifier = "zag-rppairing-pin-category"
			if #available(iOS 15.0, *) {
				content.interruptionLevel = .timeSensitive
			}
			let generation = backgroundTaskGeneration
			let request = UNNotificationRequest(identifier: "zag-rppairing-complete", content: content, trigger: nil)
			Task { @MainActor [weak self] in
				// Keep the assertion through notification submission. A return
				// notification must not start a new pairing or mutate navigation.
				do {
					try await UNUserNotificationCenter.current().add(request)
				} catch {
					ZagLogger.shared.warning("RPPairing", "Pairing completion notification could not be delivered")
				}
				guard let self, self.backgroundTaskGeneration == generation else { return }
				self.endPairingBackgroundTime()
			}
		case -1:
            activePairingSession = nil
            UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ["zag-rppairing-pin"])
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["zag-rppairing-pin"])
			ZagLogger.shared.error("RPPairing", "Pairing failed: \(message)")
			advertiser.stop()
			endPairingBackgroundTime()
			state = .failed(message)
		default:
			break
		}
	}

	private func startNativeBonjour(from payload: String) {
		let lines = payload.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
		guard lines.count >= 2, let rustPort = UInt16(lines[0]), rustPort > 0 else {
			failPairingAdvertisement("RPPairing returned invalid listener metadata.")
			return
		}
		let identifier = lines[1]
		guard !identifier.isEmpty else {
			failPairingAdvertisement("RPPairing returned an empty service identifier.")
			return
		}

		var txt: [String: String] = [:]
		for line in lines.dropFirst(2) {
			guard let separator = line.firstIndex(of: "=") else { continue }
			let key = String(line[..<separator])
			let value = String(line[line.index(after: separator)...])
			if !key.isEmpty { txt[key] = value }
		}

		do {
			try advertiser.publish(
				rustPort: rustPort,
				identifier: identifier,
				txt: txt,
                ready: { [weak self] in
                    guard let self, case .starting = self.state else { return }
                    self.state = .advertising
                },
                failure: { [weak self] message in
                    guard let self else { return }
                    // Once a local TCP peer connected, loss of advertising
                    // cannot invalidate its already-in-progress handshake.
                    switch self.state {
                    case .starting, .advertising: self.failPairingAdvertisement(message)
                    default: break
                    }
                }
            )
        } catch {
            failPairingAdvertisement(error.localizedDescription)
        }
    }

    private func failPairingAdvertisement(_ message: String) {
        if let session = activePairingSession { zag_rppairing_cancel_scoped(session) }
        activePairingSession = nil
        advertiser.stop()
        endPairingBackgroundTime()
        state = .failed(message)
    }

	private func beginPairingBackgroundTime() {
		guard backgroundTask == .invalid else { return }
		let generation = UUID()
		backgroundTaskGeneration = generation
		backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Zag RPPairing") { [weak self] in
			Task { @MainActor in
				guard let self, self.backgroundTaskGeneration == generation else { return }
				let remaining = UIApplication.shared.backgroundTimeRemaining
				zagRPPairingLog.notice("background assertion expired; remaining=\(remaining, privacy: .public)s state=\(String(describing: self.state), privacy: .public)")
				// Expiration means iOS may suspend Zag Store; it does not mean the
				// RPPairing transaction itself has failed. In particular, once Settings
				// has connected and displayed the PIN, tearing down Bonjour here only
				// destroys a transaction that can resume when Zag Store is foregrounded.
				self.endPairingBackgroundTime()
			}
		}
		zagRPPairingLog.notice("background assertion armed; remaining=\(UIApplication.shared.backgroundTimeRemaining, privacy: .public)s")
	}

	func refreshPairingBackgroundTime() {
		guard isRunning else { return }
		endPairingBackgroundTime()
		beginPairingBackgroundTime()
	}

	private func endPairingBackgroundTime() {
		// Invalidate before ending the assertion so a queued expiration callback
		// from an earlier background/foreground cycle cannot end a new task.
		backgroundTaskGeneration = UUID()
		let task = backgroundTask
		backgroundTask = .invalid
		guard task != .invalid else { return }
		UIApplication.shared.endBackgroundTask(task)
	}

	// The production pairing identity ("Pair with Zag Store"). Records an
	// earlier isolated VPN test build left under ZagVPNResearchPairing belong
	// to a different host identity: they are never read, reused or removed.
	//
	// The Rust core derives the RemotePairing host identifier (also the mDNS
	// instance name) as UUIDv3(DNS, hostName) when it creates a pairing file,
	// and iOS keys trusted hosts by that identifier. Every *new* pairing
	// therefore gets a name unique to this installation: the app's display
	// name plus a random tag fixed (and persisted) before the first attempt,
	// so retries reuse it. Existing records are never re-derived: a saved
	// pairing file keeps its stored identifier, and one created before this
	// change (no saved name) keeps the original "Zag Store" name, so its
	// identifier, sendingHost and on-device trust are exactly unchanged.
	static let legacyPairingHostName = "Zag Store"

	static func newPairingHostName(displayName: String?, tag: String) -> String {
		let label = displayName.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 } ?? legacyPairingHostName
		return "\(label) · \(tag)"
	}

	static func isValidSavedHostName(_ name: String) -> Bool {
		!name.isEmpty && name.utf8.count <= 128 && !name.contains(where: \.isNewline)
	}

	private static var hostNameURL: URL {
		pairingFileURL.deletingLastPathComponent().appendingPathComponent("rppairing-host-name.txt", isDirectory: false)
	}

	/// Resolved once per pairing session. Never removes or rewrites a record.
	private static func resolvePairingHostName() -> String {
		if let saved = try? String(contentsOf: hostNameURL, encoding: .utf8), isValidSavedHostName(saved) { return saved }
		// A pre-existing pairing file without a saved name predates per-install
		// names: keep the name it was created under.
		if FileManager.default.fileExists(atPath: pairingFileURL.path) { return legacyPairingHostName }
		var bytes = [UInt8](repeating: 0, count: 4)
		guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { return fallbackSessionHostName }
		let name = newPairingHostName(
			displayName: Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String,
			tag: bytes.map { String(format: "%02X", $0) }.joined())
		do {
			try FileManager.default.createDirectory(at: hostNameURL.deletingLastPathComponent(), withIntermediateDirectories: true)
			// withoutOverwriting: a concurrent writer's name wins; reread it.
			try Data(name.utf8).write(to: hostNameURL, options: [.withoutOverwriting, .completeFileProtectionUntilFirstUserAuthentication])
		} catch {
			if let saved = try? String(contentsOf: hostNameURL, encoding: .utf8), isValidSavedHostName(saved) { return saved }
			return fallbackSessionHostName
		}
		return name
	}

	/// Unique for this process if the name could not be persisted; the next
	/// session may choose another, which is safe while no file exists.
	private static let fallbackSessionHostName = newPairingHostName(
		displayName: Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String,
		tag: String(UUID().uuidString.prefix(8)))
	private static let nativePairingDirectory = "ZagStore"

	private static var hostIdentityURL: URL {
		let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
		return base
			.appendingPathComponent(nativePairingDirectory, isDirectory: true)
			.appendingPathComponent("rppairing-host-identity.bin", isDirectory: false)
	}

	private static var savedPairing: ZagSavedPairing {
		let credentials = pairingFileURL
		return ZagSavedPairing(credentials: credentials, metadata: credentials.deletingLastPathComponent()
			.appendingPathComponent("rppairing-device.plist"))
	}

	static let legacyPairingStore = ZagLegacyPairingStore(
		pairingURL: URL(fileURLWithPath: HeartbeatManager.pairingFile()),
		identityURL: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
			.appendingPathComponent("ZagStore", isDirectory: true)
			.appendingPathComponent("lockdown-pairing-device.plist", isDirectory: false)
	)

	private static func restoreLegacyIdentity() -> ZagPairedDeviceIdentity? {
		legacyPairingStore.restoreIdentity().flatMap { ZagPairedDeviceIdentity(name: $0.name, model: $0.model, udid: $0.udid) }
	}

	private var legacyWorker: ZagLegacyLockdownWorker {
		ZagLegacyLockdownWorker(operations: ZagLegacyLockdownDevice(), selfBundleID: Bundle.main.bundleIdentifier ?? "")
	}

	/// Validates and installs a lockdown pairing file (iOS 16). The previous
	/// file stays in place unless the new one is valid. The device identity
	/// is then read over an authenticated session, never taken from the file.
	func importLegacyPairing(from url: URL) throws {
		guard transport.isLegacy else { throw InstalledAppsError.notPaired }
		guard !isTransportBusy, !isGate4Running else { throw InstalledAppsError.alreadyRunning }
		let directory = Self.legacyPairingStore.identityURL.deletingLastPathComponent()
		try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
		try Self.legacyPairingStore.importRecord(from: url) { LegacyLockdown.libraryAcceptsPairing(at: $0.path) }
		ZagLogger.shared.info("Lockdown", "Pairing file imported")
		legacyPairingChanged()
		pairedIdentity = Self.restoreLegacyIdentity()
		restorePairingStatus()
		HeartbeatManager.shared.start(true)
		// Establishes and binds the identity; a failure leaves the file in place.
		try? refreshInstalledApps(joinExisting: true)
	}

	enum LegacyVerification: Equatable {
		/// A session confirmed the exact device; its identity is now bound.
		case verified(ZagPairedDeviceIdentity)
		/// The device could not be reached (Zag VPN, device services).
		case unreachable(String)
		/// The device refused this pairing record.
		case rejected(String)
		/// The session reached a different device than expected.
		case mismatch
		case busy
		case noPairing
	}

	/// Confirms the installed lockdown record with one bounded session.
	/// With `expectedUDID`, any other device is a mismatch, and nothing is
	/// bound. The identity always comes from the session, never the file.
	func verifyLegacyPairing(expectedUDID: String?) async -> LegacyVerification {
		guard transport.isLegacy else { return .noPairing }
		guard let record = legacyRecord else { return .noPairing }
		guard acquireTransport("Pairing verification") else { return .busy }
		let result = await withCheckedContinuation { (continuation: CheckedContinuation<Result<ZagLegacyDeviceInfo, ZagLegacyDeviceFailure>, Never>) in
			legacyWorker.verify { continuation.resume(returning: $0) }
		}
		releaseTransport("Pairing verification")
		switch result {
		case .failure(let failure):
			switch failure.kind {
			case .pairingRejected, .invalidPairing: return .rejected(failure.message)
			default: return .unreachable(failure.message)
			}
		case .success(let info):
			guard let device = ZagPairedDeviceIdentity(name: info.name, model: info.productType, udid: info.udid) else {
				return .rejected("The device reported an invalid identifier.")
			}
			if let expectedUDID, !ZagPairingHandoff.sameDevice(expectedUDID, device.udid) { return .mismatch }
			if let claimed = record.claimedUDID, !ZagPairingHandoff.sameDevice(claimed, device.udid) { return .mismatch }
			// An identity bound to this host is never re-bound silently.
			if let known = pairedIdentity, known.udid != device.udid { return .mismatch }
			guard legacyRecord?.hostID == record.hostID else { return .busy }
			do {
				try Self.legacyPairingStore.saveIdentity(udid: device.udid, name: device.name, model: device.model, forHost: record.hostID)
			} catch {
				return .busy
			}
			legacyDeveloperMode = info.developerModeEnabled
			pairedIdentity = device
			legacyPairingChanged()
			restorePairingStatus()
			return .verified(device)
		}
	}

	enum DesktopPairingOutcome: Equatable {
		case activated(ZagPairedDeviceIdentity)
		case staged
		case unchanged(verified: Bool)
		case rejected(ZagPairingHandoff.RejectReason)
		/// A different pairing is installed and replacing was not authorised.
		case needsReplaceConsent
	}

	/// Installs a lockdown record delivered by the trusted Mac for
	/// `expectedUDID`. A replacement is confirmed with a live session before
	/// it is kept; otherwise the previous pairing is restored. A first
	/// pairing that cannot be confirmed yet is kept as staged.
	func activateDesktopPairing(_ data: Data, expectedUDID: String, replacing: Bool) async -> DesktopPairingOutcome {
		guard transport.isLegacy else { return .rejected(.format) }
		guard !isTransportBusy, !isGate4Running, !isRunning else { return .rejected(.busy) }
		let delivered: ZagLegacyPairingRecord
		do { delivered = try ZagLegacyPairingRecord.parse(data) } catch { return .rejected(.record) }
		if let claimed = delivered.claimedUDID, !ZagPairingHandoff.sameDevice(claimed, expectedUDID) {
			return .rejected(.device)
		}
		switch ZagPairingHandoff.decide(installedHostID: legacyRecord?.hostID, deliveredHostID: delivered.hostID) {
		case .unchanged:
			if case .verified = await verifyLegacyPairing(expectedUDID: expectedUDID) { return .unchanged(verified: true) }
			return .unchanged(verified: false)
		case .needsReplaceConsent where !replacing:
			return .needsReplaceConsent
		case .install, .needsReplaceConsent:
			break
		}
		let wasReplacement = legacyRecord != nil
		do {
			let directory = Self.legacyPairingStore.identityURL.deletingLastPathComponent()
			try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
			try Self.legacyPairingStore.install(data, keepPrevious: wasReplacement) { LegacyLockdown.libraryAcceptsPairing(at: $0.path) }
		} catch ZagLegacyPairingStore.ImportError.rejectedByLibrary {
			return .rejected(.library)
		} catch ZagLegacyPairingStore.ImportError.invalid {
			return .rejected(.record)
		} catch {
			return .rejected(.storage)
		}
		legacyPairingChanged()
		pairedIdentity = nil
		ZagLogger.shared.info("Lockdown", "Desktop pairing installed; confirming with the device")
		let verification = await verifyLegacyPairing(expectedUDID: expectedUDID)
		let outcome: DesktopPairingOutcome
		switch verification {
		case .verified(let device):
			Self.legacyPairingStore.commitReplacement()
			outcome = .activated(device)
		case .unreachable where !wasReplacement:
			outcome = .staged
		case .mismatch:
			outcome = .rejected(.device)
		case .rejected:
			outcome = .rejected(.trust)
		case .unreachable, .busy, .noPairing:
			outcome = .rejected(.busy)
		}
		if case .rejected = outcome {
			if wasReplacement {
				_ = try? Self.legacyPairingStore.rollBackReplacement()
			} else {
				try? Self.legacyPairingStore.remove()
			}
			ZagLogger.shared.warning("Lockdown", "Desktop pairing not kept; previous state restored")
		}
		if case .activated = outcome {
			// No device name or identifier: the event says only what happened.
			ZagAppOperationRecorder.record(ZagAppOperationEvent(kind: wasReplacement ? .pairingReplaced : .devicePaired,
				name: "This \(ZagDeviceWording.noun)"))
		}
		legacyPairingChanged()
		pairedIdentity = Self.restoreLegacyIdentity()
		restorePairingStatus()
		HeartbeatManager.shared.start(true)
		return outcome
	}

	private func legacyPairingChanged() {
		legacyRecordCache = nil
		legacyPairingRevision += 1
	}

	private static var pairingFileURL: URL {
		let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
		return base
			.appendingPathComponent(nativePairingDirectory, isDirectory: true)
			.appendingPathComponent("rppairing.plist", isDirectory: false)
	}
}

@MainActor
/// Publishes the pairable host on the loopback interface (lo0) only.
///
/// kDNSServiceInterfaceIndexLocalOnly is not usable here: it registers, but a
/// TXT-record browse (which the Developer Mode pairing list needs for the
/// host's name, model and authTag) never returns LocalOnly services. A
/// registration bound to lo0 is returned by such browses, resolves to lo0's
/// addresses, and its multicast never leaves the device, so neighbouring
/// devices cannot see it.
private final class ZagPairableHostAdvertiser {
    private var service: DNSServiceRef?
    private var ready: (() -> Void)?
    private var failure: ((String) -> Void)?
    private var confirmation: DispatchWorkItem?
    private static let confirmationTimeout: TimeInterval = 10

    private static func description(_ code: DNSServiceErrorType) -> String {
        switch code {
        case -65570:
            return "Device-local pairing advertisement blocked by Local Network policy (DNS-SD \(code)). Check Zag Store’s Local Network permission and retry."
        case -65548:
            return "A previous pairing advertisement is still registered (DNS-SD \(code)). Wait a few seconds and retry."
        default:
            return "Device-local pairing advertisement failed (DNS-SD \(code)). Retry from Zag Store."
        }
    }

    func publish(rustPort: UInt16, identifier: String, txt: [String: String],
                 ready: @escaping () -> Void, failure: @escaping (String) -> Void) throws {
        stop()
        let txtRecord = NetService.data(fromTXTRecord: txt.mapValues { Data($0.utf8) })
        guard let length = UInt16(exactly: txtRecord.count) else {
            throw NSError(domain: "ZagLocalBonjour", code: -1,
                          userInfo: [NSLocalizedDescriptionKey: "Invalid pairing TXT record length."])
        }
        let loopback = if_nametoindex("lo0")
        guard loopback != 0 else {
            throw NSError(domain: "ZagLocalBonjour", code: -2,
                          userInfo: [NSLocalizedDescriptionKey: "The device-local network interface is unavailable. Restart the device and retry."])
        }
        var registered: DNSServiceRef?
        let status = txtRecord.withUnsafeBytes { bytes in
            DNSServiceRegister(&registered, DNSServiceFlags(kDNSServiceFlagsNoAutoRename),
                               loopback,
                               identifier, "_remotepairing-pairable-host._tcp", "local.", nil,
                               rustPort.bigEndian, length, bytes.baseAddress,
                               { ref, _, error, _, _, _, context in
                                   guard let context else { return }
                                   // DNSServiceSetDispatchQueue below guarantees the main queue.
                                   MainActor.assumeIsolated {
                                       let owner = Unmanaged<ZagPairableHostAdvertiser>.fromOpaque(context).takeUnretainedValue()
                                       owner.registrationResult(ref, error: error)
                                   }
                               }, Unmanaged.passUnretained(self).toOpaque())
        }
        guard status == 0, let registered else {
            throw NSError(domain: "ZagLocalBonjour", code: Int(status),
                          userInfo: [NSLocalizedDescriptionKey: Self.description(status)])
        }
        service = registered
        self.ready = ready
        self.failure = failure
        let scheduled = DNSServiceSetDispatchQueue(registered, DispatchQueue.main)
        if scheduled != 0 {
            stop()
            throw NSError(domain: "ZagLocalBonjour", code: Int(scheduled),
                          userInfo: [NSLocalizedDescriptionKey: Self.description(scheduled)])
        }
        // mDNSResponder normally confirms within a second. Without a
        // confirmation the service is not discoverable; fail instead of
        // leaving the attempt to run silently until the engine deadline.
        let pending = DispatchWorkItem { [weak self] in
            guard let self, self.service == registered, self.ready != nil else { return }
            let callback = self.failure
            zagRPPairingLog.error("lo0 Bonjour registration unconfirmed after \(Self.confirmationTimeout, privacy: .public)s")
            ZagLogger.shared.error("RPPairing", "Device-local advertisement unconfirmed | interface=lo0")
            self.stop()
            callback?("This device did not confirm the device-local pairing advertisement. Retry from Zag Store.")
        }
        confirmation = pending
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.confirmationTimeout, execute: pending)
        zagRPPairingLog.notice("lo0 Bonjour registration requested; interface=\(loopback, privacy: .public) port=\(rustPort, privacy: .public)")
    }

    func stop() {
        let previous = service
        service = nil
        ready = nil
        failure = nil
        confirmation?.cancel()
        confirmation = nil
        if let previous { DNSServiceRefDeallocate(previous) }
    }

    private func registrationResult(_ ref: DNSServiceRef?, error: DNSServiceErrorType) {
        guard let ref, ref == service else { return }
        if error == 0 {
            zagRPPairingLog.notice("lo0 Bonjour registration confirmed")
            ZagLogger.shared.info("RPPairing", "Device-local advertisement confirmed | interface=lo0")
            confirmation?.cancel()
            confirmation = nil
            let callback = ready
            ready = nil
            callback?()
        } else {
            let callback = failure
            zagRPPairingLog.error("lo0 Bonjour registration failed: \(error, privacy: .public)")
            ZagLogger.shared.error("RPPairing", "Device-local advertisement failed | dnssd=\(error)")
            stop()
            callback?(Self.description(error))
        }
    }
}


private enum PairingResetError: LocalizedError {
	case busy

	var errorDescription: String? {
		"Stop the current RPPairing operation before removing local pairing credentials."
	}
}


private enum InstalledAppsError: LocalizedError {
	case alreadyRunning
	case notPaired
	case couldNotStart
	case refreshFailed(String)

	var errorDescription: String? {
		switch self {
		case .alreadyRunning: return ZagAppLanguage.localized("An installed-app refresh is already running.")
		case .notPaired: return "Pair this \(ZagDeviceWording.noun) with Zag Store before refreshing installed apps."
		case .couldNotStart: return ZagAppLanguage.localized("The installed-app refresh could not be started.")
		case .refreshFailed(let message): return message
		}
	}
}


private enum Gate4InstallError: LocalizedError, CustomNSError {
	case alreadyRunning
	case couldNotStart
	case installFailed(String)
	/// User installs: the raw error plus what it means and whether anything
	/// changed on the device.
	case classifiedFailure(String, ZagRPPairingFailureKind)

	static let errorDomain = "ZagStore.RPPairing.Install"

	var errorCode: Int {
		switch self {
		case .alreadyRunning: -1
		case .couldNotStart: -2
		case .installFailed, .classifiedFailure: -4
		}
	}

	var errorUserInfo: [String: Any] {
		[NSLocalizedDescriptionKey: errorDescription ?? "Installation failed."]
	}

	var errorDescription: String? {
		switch self {
		case .alreadyRunning:
			return "Another RPPairing installation is already running."
		case .couldNotStart:
			return ZagAppLanguage.localized("The RPPairing installer could not be started.")
		case .installFailed(let message):
			if message.localizedCaseInsensitiveContains("pair-verify failed") &&
				message.localizedCaseInsensitiveContains("socket io failed") {
				return message + "\n\nThe \(ZagDeviceWording.noun)'s RPPairing connection closed before installation. " +
				"Check that Zag VPN is connected and the device is reachable at \(ZagDeviceLink.peerAddress), " +
				"then retry. If it persists, run the RPPairing health probe and verify the saved pairing file. " +
				"No installation was confirmed."
			}
			return message
		case .classifiedFailure(let message, let kind):
			return ZagRPPairingFailure.explanation(kind) + "\n\nDetails: " + message
		}
	}
}

extension Notification.Name {
	/// Ask the device-link monitor to check the device link now.
	static let zagDeviceLinkRecheckRequested = Notification.Name("ZagDeviceLinkRecheckRequested")
	/// Posted with a ZagRPPairingReadiness object after a real RPPairing session.
	static let zagRPPairingReadinessDidChange = Notification.Name("ZagRPPairingReadinessDidChange")
}


private enum Gate4UninstallError: LocalizedError {
	case alreadyRunning
	case invalidBundleID
	case couldNotStart
	case uninstallFailed(String)

	var errorDescription: String? {
		switch self {
		case .alreadyRunning:
			return ZagAppLanguage.localized("Another RPPairing uninstall is already running.")
		case .invalidBundleID:
			return "The app does not have a valid bundle identifier."
		case .couldNotStart:
			return ZagAppLanguage.localized("The RPPairing uninstaller could not be started.")
		case .uninstallFailed(let message):
			return message
		}
	}
}


private enum PairingExportError: LocalizedError {
	case notPaired

	var errorDescription: String? {
		"Pair this \(ZagDeviceWording.noun) before exporting its pairing file."
	}
}
