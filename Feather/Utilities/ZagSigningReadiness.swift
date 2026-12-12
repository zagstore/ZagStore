import Foundation

// Whether Zag Store can sign right now, from the authoritative local state
// only: the native Apple ID catalog (its Active Apple ID and whether that
// account still holds a usable developer session), the imported
// certificates and the selected Signing Method. No network and no Apple
// authentication. Pure, so every combination is tested on the host.
//
// Signing readiness is separate from pairing and from the Zag VPN
// connection: Devices shows each on its own row.

struct ZagSigningReadiness: Equatable, Sendable {
	enum Preference: Equatable, Sendable {
		case appleID, certificate, askEveryTime, external
	}

	struct AppleIDs: Equatable, Sendable {
		/// Accounts listed as signed in.
		var signedIn = 0
		/// Signed-in accounts whose developer session is still usable.
		var usable = 0
		/// The Active Apple ID is set and its session is usable.
		var activeUsable = false
		/// The Active Apple ID's label, for display.
		var activeLabel: String?
	}

	struct Certificates: Equatable, Sendable {
		/// Imported certificates that are neither revoked nor expired.
		var valid = 0
		/// The selected certificate exists and is valid.
		var selectedValid = false
		var selectedName: String?
	}

	enum State: Equatable, Sendable {
		case ready(String)
		case needsAction(String)
	}

	let preference: Preference
	let appleIDs: AppleIDs
	let certificates: Certificates
	let appleIDSigningAvailable: Bool

	var appleIDReady: Bool { appleIDSigningAvailable && appleIDs.activeUsable }
	var certificateReady: Bool { certificates.selectedValid || certificates.valid > 0 }

	var isReady: Bool {
		if case .ready = state { return true }
		return false
	}

	/// Short names of every method that can sign now.
	var usableMethods: [String] {
		var result: [String] = []
		if appleIDReady { result.append(appleIDs.activeLabel.map { "Apple ID (\($0))" } ?? "Apple ID") }
		if certificates.valid > 0 {
			result.append(certificates.valid == 1 ? "1 certificate" : "\(certificates.valid) certificates")
		}
		return result
	}

	var state: State {
		switch preference {
		case .external:
			return .ready("Signing method set to an external installer")
		case .appleID:
			return appleIDState
		case .certificate:
			if certificates.selectedValid {
				return .ready(certificates.selectedName.map { "Certificate: \($0)" } ?? "Certificate")
			}
			if certificates.valid > 0 { return .needsAction("Select a valid certificate in Settings.") }
			return .needsAction("Import a certificate, or switch Signing Method to Apple ID.")
		case .askEveryTime:
			if appleIDReady || certificateReady {
				return .ready(usableMethods.joined(separator: ", "))
			}
			if case .needsAction(let reason) = appleIDState, appleIDs.signedIn > 0 { return .needsAction(reason) }
			return .needsAction("Sign in to an Apple ID or import a certificate in Settings.")
		}
	}

	private var appleIDState: State {
		guard appleIDSigningAvailable else {
			return .needsAction("Apple ID signing is not available in this build. Import a certificate instead.")
		}
		if appleIDs.activeUsable {
			return .ready(appleIDs.activeLabel.map { "Apple ID: \($0)" } ?? "Apple ID")
		}
		if appleIDs.usable > 0 { return .needsAction("Choose an Active Apple ID in Apple IDs.") }
		if appleIDs.signedIn > 0 { return .needsAction("Your Apple ID session expired. Sign in again in Apple IDs.") }
		return .needsAction("Sign in to an Apple ID in Settings.")
	}
}

#if canImport(UIKit) && !ZAG_HOST_TESTS
import SwiftUI
import CoreData
import UIKit

/// Publishes signing readiness and recomputes it whenever an input changes:
/// sign-in, sign-out, Active Apple ID, certificate import, deletion or
/// selection, Signing Method, and returning to the app (sessions expire).
@MainActor
final class ZagSigningReadinessMonitor: ObservableObject {
	static let shared = ZagSigningReadinessMonitor()

	@Published private(set) var readiness: ZagSigningReadiness
	private var observers: [NSObjectProtocol] = []
	private var pending: Task<Void, Never>?

	private init() {
		readiness = Self.evaluate()
		let center = NotificationCenter.default
		let names: [Notification.Name] = [.zagSigningStateDidChange, UserDefaults.didChangeNotification,
										   UIApplication.didBecomeActiveNotification]
		for name in names {
			observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
				Task { @MainActor in self?.scheduleRefresh() }
			})
		}
		observers.append(center.addObserver(forName: .NSManagedObjectContextObjectsDidChange, object: nil, queue: .main) { [weak self] note in
			let keys = [NSInsertedObjectsKey, NSUpdatedObjectsKey, NSDeletedObjectsKey, NSRefreshedObjectsKey]
			let touchesCertificates = keys.contains { key in
				(note.userInfo?[key] as? Set<NSManagedObject>)?.contains { $0 is CertificatePair } == true
			}
			guard touchesCertificates else { return }
			Task { @MainActor in self?.scheduleRefresh() }
		})
	}

	/// Recomputes now.
	func refresh() {
		pending?.cancel()
		pending = nil
		let next = Self.evaluate()
		if next != readiness { readiness = next }
	}

	/// Coalesces bursts (UserDefaults posts often) into one evaluation.
	private func scheduleRefresh() {
		pending?.cancel()
		pending = Task { @MainActor [weak self] in
			try? await Task.sleep(nanoseconds: 150_000_000)
			guard !Task.isCancelled else { return }
			self?.refresh()
		}
	}

	static func evaluate(now: Date = Date()) -> ZagSigningReadiness {
		let preference: ZagSigningReadiness.Preference
		switch ZagCertificateSelection.preference {
		case .appleAccount: preference = .appleID
		case .importedCertificate: preference = .certificate
		case .askEveryTime: preference = .askEveryTime
		case .trollStore: preference = .external
		}

		var appleIDs = ZagSigningReadiness.AppleIDs()
		if ZagSigningMethodAvailability.freeAccountEnabled,
		   let snapshot = try? ZagNativeAppleIDs.shared.readinessSnapshot(now: now) {

			let catalog = snapshot.catalog

			appleIDs.signedIn = catalog.accounts.count
			appleIDs.usable = snapshot.usableAccountIDs.count

			if let active = catalog.activeID,
			   snapshot.usableAccountIDs.contains(active),
			   let account = catalog.accounts.first(where: { $0.id == active }) {
				appleIDs.activeUsable = true
				appleIDs.activeLabel = account.email
			}
		}

		var certificates = ZagSigningReadiness.Certificates()
		let all = Storage.shared.getAllCertificates()
		let isValid: (CertificatePair) -> Bool = { !$0.revoked && ($0.expiration ?? .distantPast) > now }
		certificates.valid = all.filter(isValid).count
		if let selected = ZagCertificateSelection.activeCertificate(), isValid(selected) {
			certificates.selectedValid = true
			certificates.selectedName = selected.nickname
		}

		return ZagSigningReadiness(preference: preference, appleIDs: appleIDs, certificates: certificates,
								   appleIDSigningAvailable: ZagSigningMethodAvailability.freeAccountEnabled)
	}
}
#endif
