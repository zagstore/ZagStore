import Foundation
import CoreData

/// Whether first-launch setup has been completed, and whether pairing needs
/// setting up again after it was removed.
enum ZagOnboardingProgress {
	static let completedKey = "ZagStore.onboarding.completed"
	/// Set when the saved pairing is removed; cleared when pairing is set up
	/// again or the user chooses Not Now. Other setup progress is unaffected.
	static let pairingPendingKey = "ZagStore.onboarding.pairingPending"
	/// Set once the Zag VPN step was shown, to a new or an existing user.
	/// Existing users see only that step once; the rest of setup stays done.
	static let vpnIntroducedKey = "ZagStore.onboarding.zagVPNIntroduced"

	static var vpnIntroduced: Bool {
		get { UserDefaults.standard.bool(forKey: vpnIntroducedKey) }
		set { UserDefaults.standard.set(newValue, forKey: vpnIntroducedKey) }
	}

	static var isComplete: Bool { UserDefaults.standard.bool(forKey: completedKey) }

	static func markComplete() { UserDefaults.standard.set(true, forKey: completedKey) }

	static var pairingPending: Bool {
		get { UserDefaults.standard.bool(forKey: pairingPendingKey) }
		set { UserDefaults.standard.set(newValue, forKey: pairingPendingKey) }
	}

	/// Run before anything this launch can add data (such as a certificate
	/// arriving from Safari). Only this installation's own data counts:
	/// repositories, apps, certificates and saved settings. Keychain items
	/// (Apple IDs, the pairing record) survive deleting the app, so they only
	/// mark those steps as done and never skip the welcome.
	@MainActor static func adoptExistingInstallation() {
		guard !isComplete else { return }
		let storage = Storage.shared
		guard storage.storeLoadSucceeded else { return }
		func any(_ entity: String) -> Bool {
			let request = NSFetchRequest<NSManagedObject>(entityName: entity)
			request.fetchLimit = 1
			return ((try? storage.context.count(for: request)) ?? 0) > 0
		}
		let defaults = UserDefaults.standard
		let usedBefore = defaults.object(forKey: ZagSigningPreference.key) != nil
			|| defaults.object(forKey: "feather.selectedCert") != nil
			|| defaults.object(forKey: "Feather.userTintColor") != nil
		if any("AltSource") || any("Imported") || any("Signed") || any("CertificatePair") || usedBefore {
			markComplete()
		}
	}
}

/// What first-launch setup still needs, read from the app's real state so a
/// step already satisfied (a certificate from Safari, an Apple ID from Zag
/// Loader, a saved pairing) is shown as done or skipped.
@MainActor
final class ZagOnboardingModel: ObservableObject {
	enum Step: Int, CaseIterable, Identifiable {
		case welcome, signing, account, vpn, pairing, done
		var id: Int { rawValue }
	}

	enum Method: Equatable {
		case certificate, appleID
	}

	@Published private(set) var step: Step

	init(start: Step = .welcome) {
		step = start
	}
	@Published private(set) var forward = true
	@Published var method: Method?
	@Published private(set) var certificateReady = false
	@Published private(set) var appleIDName: String?
	@Published private(set) var pairingReady = false
	/// iOS allowed Zag VPN's configuration.
	@Published private(set) var vpnReady = false
	/// The user refused the iOS VPN prompt.
	@Published private(set) var vpnDenied = false
	@Published private(set) var vpnRequesting = false
	/// This copy can run Zag VPN. Without it the same step introduces the
	/// external tunnel this copy uses instead.
	var vpnAvailable: Bool { ZagVPNController.isAvailable }
	/// External tunnel mode: another app's local tunnel is connected.
	@Published private(set) var externalTunnelOn = false

	var appleIDReady: Bool { appleIDName != nil }
	var isLegacyDevice: Bool { ZagDeviceTransport.current.isLegacy }

	var methodReady: Bool {
		switch method {
		case .certificate: certificateReady
		case .appleID: appleIDReady
		case nil: false
		}
	}

	/// The steps shown in the progress indicator (Welcome is not counted).
	var progressSteps: [Step] { [.signing, .account, .vpn, .pairing, .done] }

	/// `pairingRejected`: this launch's live check found the saved record
	/// no longer accepted, so it needs setting up again.
	func refresh(pairingRejected: Bool = false) {
		certificateReady = !Storage.shared.getAllCertificates().filter { !$0.revoked }.isEmpty
		let catalog = try? ZagNativeAppleIDs.shared.catalog()
		let connected = catalog?.accounts.filter { ZagNativeAppleIDs.shared.connectedToken($0.id) != nil } ?? []
		let active = connected.first { $0.id == catalog?.activeID } ?? connected.first
		appleIDName = active.map(\.label)
		pairingReady = ZagRPPairingCore.shared.hasSavedPairing && !pairingRejected
		let vpn = ZagVPNController.shared
		vpnReady = vpnAvailable && vpn.permission == .granted
		vpnDenied = vpnAvailable && vpn.permission == .denied
		externalTunnelOn = !vpnAvailable && vpn.otherVPN != .none
		if pairingReady && ZagOnboardingProgress.pairingPending { ZagOnboardingProgress.pairingPending = false }
		if method == nil {
			if certificateReady { method = .certificate } else if appleIDReady { method = .appleID }
		}
	}

	func advance() {
		switch step {
		case .welcome: go(.signing)
		case .signing: go(methodReady ? afterAccount : .account)
		case .account: go(afterAccount)
		case .vpn:
			ZagOnboardingProgress.vpnIntroduced = true
			go(afterVPN)
		case .pairing: go(.done)
		case .done: break
		}
	}

	/// "Not Now" on the pairing step: no reminder until pairing is removed again.
	func deferPairing() {
		ZagOnboardingProgress.pairingPending = false
		advance()
	}

	/// "Set Up Later" on the signing steps.
	func skipSigning() { go(afterAccount) }

	var canGoBack: Bool { !history.isEmpty && step != .done }

	func back() {
		guard let previous = history.popLast() else { return }
		forward = false
		step = previous
	}

	/// Steps visited, so Back returns along the path actually taken.
	private var history: [Step] = []

	private var afterAccount: Step {
		if vpnAvailable { return vpnReady ? afterVPN : .vpn }
		// External tunnel: introduced once; nothing to allow.
		return ZagOnboardingProgress.vpnIntroduced ? afterVPN : .vpn
	}
	private var afterVPN: Step { pairingReady ? .done : .pairing }

	/// Asks iOS to allow Zag VPN's configuration (the system VPN prompt).
	/// Only saves the configuration; nothing connects.
	func requestVPNPermission() {
		guard !vpnRequesting else { return }
		vpnRequesting = true
		Task { @MainActor in
			let vpn = ZagVPNController.shared
			vpn.start()
			_ = await vpn.installConfiguration()
			vpnRequesting = false
			vpnReady = vpn.permission == .granted
			vpnDenied = vpn.permission == .denied
			ZagOnboardingProgress.vpnIntroduced = true
		}
	}

	/// "Not Now" on the Zag VPN step.
	func deferVPN() {
		ZagOnboardingProgress.vpnIntroduced = true
		go(afterVPN)
	}

	private func go(_ next: Step) {
		history.append(step)
		forward = true
		step = next
	}

	/// Saves the chosen method as the default signing method.
	func applyChoice() {
		switch method {
		case .certificate where certificateReady:
			UserDefaults.standard.set(ZagSigningPreference.importedCertificate.rawValue, forKey: ZagSigningPreference.key)
		case .appleID where appleIDReady:
			UserDefaults.standard.set(ZagSigningPreference.appleAccount.rawValue, forKey: ZagSigningPreference.key)
		default:
			break
		}
	}
}
