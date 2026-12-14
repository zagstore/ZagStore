#if canImport(SwiftUI)
import SwiftUI

// Option B — the standalone native Apple Account sign-in. This path drives the
// authoritative native engine (ZagAppleAuthMachine): its own on-device ADI
// anisette, its own GrandSlam SRP + interactive two-factor (via the existing
// ZagTwoFactorCoordinator), its own developer-session persistence, and the
// read-only Developer Services inventory (ZagNativeDeveloperPortal). It has NO
// dependency on ZagIsideloadAuthenticationService or a remote anisette server:
// the bridge (zag_bridge_*) is never touched here.
//
// The session token stays in the machine's own Keychain and is never exported
// to this model, to the directory, or to any caller. "Signed in" means the
// machine holds a valid developer session; its validity is re-checked through
// ZagAppleAuthMachine.developerHeaders(), never by holding the token.
//
// Device-only: ZagAppleAuthMachine.signInWith2FA is backed by the ZagAppleAuth
// xcframework, present only in the physical-iPhone build. Off-device the engine
// is `unavailable` and this model reports exactly that; the controller selects
// this native model only when ZagAppleAuthMachine.isLinked.

// MARK: - The native sign-in model

@MainActor
final class ZagNativeSignInModel: ObservableObject {
	@Published var appleID = ""
	@Published var password = ""
	/// The 2FA verification code, kept as a six-character STRING so leading zeros
	/// are preserved (never parsed to an Int). Input is sanitized to digits and
	/// capped at six, so AutoFill, manual entry and a pasted code (possibly with
	/// surrounding text or spaces) all converge on the bare six digits.
	@Published var code = "" {
		didSet {
			let sanitized = String(code.filter { "0123456789".contains($0) }.prefix(6))
			if sanitized != code { code = sanitized }
		}
	}
	@Published private(set) var phase: ZagNativeSignInPhase = .signedOut
	@Published private(set) var failure: ZagNativeSignInFailure?
	@Published private(set) var isBusy = false
	@Published private(set) var verificationPresented = false
	@Published private(set) var phoneChoices: [ZagTwoFactorCoordinator.PhoneChoice] = []
	@Published private(set) var teams: [ZagDeveloperTeam] = []
	@Published private(set) var notice: String?

	@Published private(set) var accountID: UUID?
	private let requestedAccount: ZagNativeAppleID?
	private static var authenticating = false
	private var attempt: ZagNativeAuthenticationAttempt?
	var emailLocked: Bool { requestedAccount?.email != nil }
	private var coordinator = ZagTwoFactorCoordinator()
	private var stageObservation: Task<Void, Never>?


	init(account: ZagNativeAppleID? = nil) {
		requestedAccount = account
		accountID = account?.id
		appleID = account?.email ?? ""
	}

	var canSubmitCredentials: Bool {
		!isBusy &&
		!appleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
		password.count >= 4 &&
		(phase == .signedOut || phase == .failed)
	}
	// Awaiting the code is NOT "busy" from the user's side: sign-in is blocked on
	// the coordinator waiting for this input, so `isBusy` stays true throughout.
	// Validation therefore depends only on the phase and a complete six-digit
	// code (the didSet guarantees digits), never on `isBusy`.
	var canSubmitCode: Bool { phase == .awaitingCode && code.count == 6 }

	/// Restores a prior signed-in state with no network: if the machine still
	/// holds a usable developer session, we are signed in. The token itself is
	/// never read into this model — only its validity.
	func restore() async {
		guard let accountID else { return }
		if ZagNativeAppleIDs.shared.connectedToken(accountID) == nil {
			guard await restoreDeveloperSession(accountID) else { return }
		}
		if ZagNativeAppleIDs.shared.connectedToken(accountID) != nil {
			await refreshInventory()
			if !Task.isCancelled { finishSignedIn() }
		}
	}

	private func restoreDeveloperSession(_ id: UUID) async -> Bool {
		let vault = ZagNativeAppleIDKeychain()
		let accountScope = ZagNativeAppleIDs.scope(id)
		guard !Self.authenticating, !Task.isCancelled,
			  let session = try? vault.session(accountScope) else { return false }
		let attempt = ZagNativeAuthenticationAttempt()
		self.attempt = attempt
		Self.authenticating = true
		isBusy = true
		phase = .authenticating
		let staging = "native-login-staging"
		defer {
			try? vault.deleteCredentials(staging)
			self.attempt = nil
			Self.authenticating = false
			isBusy = false
			phase = .signedOut
		}
		do {
			try vault.deleteCredentials(staging)
			try vault.saveSession(session, scope: staging)
			let report = try await ZagAppleAuthMachine.nativeLogin(temporaryScope: staging).developerSession()
			try attempt.checkpoint()
			guard report.outcome == .ok, try vault.session(accountScope) == session,
				  try vault.token(staging)?.nativeAccountID == id else { return false }
			_ = try ZagNativeAppleIDs.shared.completeAuthentication(
				temporaryScope: staging, email: requestedAccount?.email ?? "", expected: id, attempt: attempt)
			return true
		} catch is CancellationError {
			return false
		} catch {
			failure = .init(message: "The saved session could not be renewed. Sign in again.", recovery: .retry)
			return false
		}
	}

	func signIn() async {
		guard canSubmitCredentials, !Task.isCancelled else { return }
		guard !Self.authenticating else {
			finish(failure: .init(message: "Another Apple ID is signing in. Try again when it finishes.", recovery: .retry))
			return
		}
		Self.authenticating = true
		let attempt = ZagNativeAuthenticationAttempt()
		self.attempt = attempt
		let temporaryScope = "native-login-staging"
		let vault = ZagNativeAppleIDKeychain()
		defer {
			try? vault.deleteCredentials(temporaryScope)
			self.attempt = nil
			Self.authenticating = false
			if attempt.cancelled || Task.isCancelled {
				finish(failure: nil)
			}
		}
		do { try vault.deleteCredentials(temporaryScope) }
		catch {
			finish(failure: .init(message: error.localizedDescription, recovery: .retry))
			return
		}
		let email = appleID.trimmingCharacters(in: .whitespacesAndNewlines)
		let secret = password
		let expectedAccount = accountID
		password = ""
		let machine = ZagAppleAuthMachine.nativeLogin(temporaryScope: temporaryScope)
		failure = nil
		notice = nil
		// Native Apple Account sign-in is a standard Zag Store feature. Pressing
		// Sign In is the owner's consent to authenticate and to the one-time
		// on-device ADI provisioning it needs. No campaign arming, expiry, nonce
		// or experiment build is involved. It stays standalone: on-device ADI
		// only, never a remote anisette server, and it reaches Apple's GrandSlam
		// and Developer Services read-only — it signs, installs, issues and
		// revokes nothing (irreversible certificate operations keep their own
		// separate consent elsewhere).
		isBusy = true
		phase = .authenticating
		coordinator = ZagTwoFactorCoordinator()
		observeStage()

		#if canImport(ZagAppleAuth)
		// On-device ADI provisioning. signInWith2FA requires a provisioned
		// machine; provisioning happens here, once, if it has not already.
		// Pressing Sign In is the consent. This contacts only Apple's ADI
		// endpoint to identify this iPhone — it signs, installs, issues and
		// revokes nothing — and it leaves all other app data intact.
		// Always refresh the on-device ADI session through the provisioning
		// transport (not the gated sign-in transport) before authenticating. This
		// rewrites the stored ADI state so the sign-in's own provisioning step
		// derives its one-time password locally and issues no gated network
		// request. A stale profile (e.g. upgraded from an earlier build) would
		// otherwise force that request onto the gated transport, where it is
		// refused before any password is sent. The round-trip is local and fast
		// once provisioned; the first time it establishes this iPhone's identity.
		let firstTime = !(await machine.isProvisioned())
		notice = firstTime ? "Setting up this \(ZagDeviceWording.noun) with Apple (one-time)…" : "Preparing this \(ZagDeviceWording.noun)…"
		do {
			_ = try await machine.anisetteHeaders(allowProvisioning: true)
			notice = nil
			// Whether this sign-in runs on a newly provisioned identity is a
			// variable of every later stage, so it is logged with its trace.
			let setup = await (machine.lastRequestCount, machine.lastHTTPTrace, machine.lastProvisionRecovered)
			ZagLogger.shared.warning("Apple Sign-In", "Device identity \(firstTime ? "provisioned now" : "existing")"
				+ (setup.2 ? ", replaced" : "") + ". requests \(setup.0)"
				+ (setup.1.isEmpty ? "" : ": " + ZagNativeSignInClassifier.traceSummary(setup.1)))
		} catch let error as ZagAppleAuthError {
			var failure = ZagNativeSignInClassifier.failure(error: error)
			// Expose the actual sanitized native fault (operation, status code,
			// provisioning stage, HTTP status) rather than a bare message.
			if case .provisioningFailed(let code) = error {
				failure.detail = await machine.provisioningDiagnostic(code: code)
			}
			finish(failure: failure)
			return
		} catch {
			finish(failure: ZagNativeSignInFailure(message: "On-device setup with Apple could not complete.", recovery: .provisionADI))
			return
		}
		#endif

		guard (try? attempt.checkpoint()) != nil, !coordinator.didCancel else { finish(failure: nil); return }
		let report: ZagAppleAuthSignInReport
		do {
			let challenge = coordinator
			report = try await withTaskCancellationHandler {
				try await machine.signInWith2FA(email: email, password: secret, coordinator: challenge,
												allowNetwork: true, includeDeveloperSession: true)
			} onCancel: {
				challenge.cancel()
			}
		} catch let error as ZagAppleAuthError {
			finish(failure: ZagNativeSignInClassifier.failure(error: error))
			return
		} catch {
			finish(failure: ZagNativeSignInFailure(message: "Sign-in could not complete.", recovery: .retry))
			return
		}

		if coordinator.didCancel || (try? attempt.checkpoint()) == nil {
			finish(failure: nil)   // user cancelled; quietly return to signed-out
			return
		}
		let developerOK = report.developerOutcome == .ok
		let trace = "requests \(report.requestCount): " + ZagNativeSignInClassifier.traceSummary(report.httpTrace)
			+ " · developer session \(report.developerOutcome.map { "\($0)" } ?? "none")"
		if let f = ZagNativeSignInClassifier.failure(report: report, developerOK: developerOK) {
			ZagLogger.shared.warning("Apple Sign-In", "Sign-in failed. \(trace)")
			finish(failure: f)
			return
		}
		do {
			accountID = try ZagNativeAppleIDs.shared.completeAuthentication(
				temporaryScope: temporaryScope, email: email, expected: expectedAccount, attempt: attempt)
		} catch {
			finish(failure: .init(message: error.localizedDescription, recovery: .retry))
			return
		}
		#if canImport(ZagAppleAuth) && ZAG_ZSIGN_STRICT
		if let accountID { ZagNativeAppInventory.resolveAuthenticationFailure(account: accountID) }
		#endif
		ZagLogger.shared.warning("Apple Sign-In", "Sign-in succeeded. \(trace)")
		ZagAppleIDExpirationNotifications.shared.reconcile()
		await refreshInventory()

		guard (try? attempt.checkpoint()) != nil else {
			finish(failure: nil)
			return
		}

		finishSignedIn()
	}

	func submitCode() async {
		guard canSubmitCode else { return }
		let entered = code

		// Lock the submission before signalling the background worker.
		phase = .submitting
		code = ""
		coordinator.submitCode(entered)
	}

	func grantConsent(_ granted: Bool) {
		guard phase == .awaitingConsent else { return }

		if !granted {
			cancel()
			return
		}

		phase = .authenticating
		coordinator.resolveConsent(true)
	}

	func selectPhone(_ id: Int64?) {
		guard phase == .selectingPhone else { return }

		guard let id else {
			cancel()
			return
		}

		guard phoneChoices.contains(where: { $0.id == id }) else {
			return
		}

		phase = .authenticating
		coordinator.resolvePhone(id)
	}

	func requestCodeBySMS() {
		// The engine follows the account's configured method automatically; an
		// explicit SMS request is surfaced only when Apple offered a choice.
		notice = "Apple decides the delivery method for this account."
	}

	func cancel() {
		password = ""
		code = ""
		verificationPresented = false
		stageObservation?.cancel()
		coordinator.cancel()

		if let attempt {
			attempt.cancel()

			// The synchronous native worker may still be unwinding.
			// Do not allow a new sign-in to race its staging cleanup.
			phase = .authenticating
			notice = "Cancelling sign-in…"
		} else {
			finish(failure: nil)
		}
	}

	func reauthenticate() {
		guard !isBusy else { return }
		failure = nil
		phase = .signedOut
	}

	func signOut() async {
		// The shared device ADI profile and installed-app ownership remain intact.
		do {
			if let accountID { try ZagNativeAppleIDs.shared.signOut(accountID) }
		} catch {
			notice = "Zag Store could not remove the current Apple Account session. Try signing out again before switching accounts."
			return
		}
		teams = []
		notice = nil
		phase = .signedOut
	}

	// MARK: - Internals

	private func observeStage() {
		stageObservation?.cancel()
		let coordinator = self.coordinator
		stageObservation = Task { @MainActor [weak self] in
			for await stage in coordinator.$stage.values {
				guard let self else { return }
				// Only reflect live intermediate stages, and never override a
				// terminal phase: once signIn() has finished (success or failure)
				// a late/buffered stage value must not resurrect "Signing in…"
				// alongside the result. finish()/finishSignedIn() cancel this
				// task; this guard closes the buffered-value race on top of that.
				if Task.isCancelled ||
				   coordinator.didCancel ||
				   self.attempt?.cancelled == true ||
				   self.phase == .failed ||
				   self.phase == .signedIn {
					continue
				}
				switch stage {
				case .idle:            continue
				case .authenticating:  self.phase = .authenticating
				case .awaitingConsent: self.phase = .awaitingConsent
				case .selectingPhone:  self.phase = .selectingPhone
				case .awaitingCode:    self.phase = .awaitingCode
				case .submitting:      self.phase = .submitting
				case .finished, .cancelled: continue
				}
				if case .selectingPhone(let choices) = stage {
					self.phoneChoices = choices
				}

				let presented = self.phase.verificationPresented(
					previouslyPresented: self.verificationPresented
				)

				if self.verificationPresented != presented {
					self.verificationPresented = presented
				}
			}
		}
	}

	private func refreshInventory() async {
		// The read-only Developer Services inventory exists only in the native
		// (xcframework) build; off-device there is nothing to read.
		#if canImport(ZagAppleAuth)
		guard let accountID, let token = ZagNativeAppleIDs.shared.connectedToken(accountID) else { teams = []; return }
		let native = ZagNativeDeveloperPortal.readOnlyInventory(machine: .nativeAccount(accountID: accountID), expectedAccountID: token.accountID)
		guard let discovered = try? await native.teams(), ZagNativeAppleIDs.shared.connectedToken(accountID) == token else {
			ZagLogger.shared.warning("Apple Sign-In", "Team inventory unavailable")
			return
		}
		ZagLogger.shared.warning("Apple Sign-In", "Teams \(discovered.count), Personal Team "
			+ (discovered.contains { $0.isPersonalTeam } ? "present" : "absent"))
		teams = discovered.map(\.signingTeam)
		try? ZagNativeAppleIDs.shared.storeTeams(teams, for: accountID)
		#endif
	}

	private func finish(failure: ZagNativeSignInFailure?) {
		let cancelled = attempt?.cancelled == true || Task.isCancelled
		let finalFailure = cancelled ? nil : failure

		stageObservation?.cancel()
		verificationPresented = false
		phoneChoices = []
		password = ""
		code = ""
		notice = nil
		self.failure = finalFailure
		phase = finalFailure == nil ? .signedOut : .failed
		isBusy = false
	}

	private func finishSignedIn() {
		isBusy = false
		stageObservation?.cancel()
		verificationPresented = false
		phoneChoices = []
		password = ""
		code = ""
		notice = nil
		failure = nil
		phase = .signedIn
	}
}

// MARK: - The native sign-in screen

struct ZagNativeAccountSignInContent: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	@ObservedObject var model: ZagNativeSignInModel
	var showsSignOut = true
	var requiresOriginalAccount = false
	var identityPhoto: Data?
	@FocusState private var focus: Field?
	private enum Field { case appleID, password }

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		Form {
			statusSection
			switch model.phase {
			case .signedIn: sessionSection
			default:        credentialsSection
			}
			if let failure = model.failure { failureSection(failure) }
			else if let notice = model.notice {
				Section { Label(notice, systemImage: "info.circle").font(.footnote).foregroundStyle(.secondary) }
			}
			disclaimerSection
		}
		.sheet(isPresented: Binding(
			get: { model.verificationPresented },
			set: { _ in }
		)) {
			interactiveSheet
				.interactiveDismissDisabled()
		}
	}

	private var statusSection: some View {
		Section {
			HStack(spacing: 12) {
				if let identityPhoto, let image = UIImage(data: identityPhoto) {
					Image(uiImage: image).resizable().scaledToFill().frame(width: 38, height: 38)
						.clipShape(Circle()).accessibilityHidden(true)
				} else {
					Image(systemName: statusIcon).font(.title2).foregroundStyle(statusColor).frame(width: 30)
				}
				VStack(alignment: .leading, spacing: 2) {
					Text(verbatim: statusTitle).font(.headline)
					Text(verbatim: ZagAppLanguage.localized(statusDetail)).font(.footnote).foregroundStyle(.secondary)
				}
				if model.isBusy { Spacer(); ProgressView() }
			}
		}
	}

	private var credentialsSection: some View {
		Section(requiresOriginalAccount ? ZagAppLanguage.localized("Sign in with the Apple ID that signed this app") : ZagAppLanguage.localized("Sign in with your Apple ID")) {
			TextField(ZagAppLanguage.localized("Apple Account"), text: $model.appleID)
				.keyboardType(.emailAddress).textContentType(.username)
				.textInputAutocapitalization(.never).autocorrectionDisabled()
				.focused($focus, equals: .appleID).submitLabel(.next)
				.disabled(model.emailLocked || model.isBusy)
				.onSubmit { focus = .password }
			SecureField(ZagAppLanguage.localized("Password"), text: $model.password)
				.textContentType(.password)
				.disabled(model.isBusy)
				.focused($focus, equals: .password).submitLabel(.go)
				.onSubmit { if model.canSubmitCredentials { Task { await model.signIn() } } }
			Button {
				focus = nil
				Task { await model.signIn() }
			} label: {
				HStack { Spacer(); Text(verbatim: ZagAppLanguage.localized("Sign In")).fontWeight(.semibold); Spacer() }
			}
			.disabled(!model.canSubmitCredentials)
		}
	}

	private func failureSection(_ failure: ZagNativeSignInFailure) -> some View {
		Section {
			Label {
				VStack(alignment: .leading, spacing: 3) {
					Text(verbatim: ZagAppLanguage.localized(failure.message)).font(.footnote)
					if !failure.recoveryText.isEmpty {
						Text(failure.recoveryText).font(.caption).foregroundStyle(.secondary)
					}
					if let detail = failure.detail, !detail.isEmpty {
						Text(detail).font(.caption2.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
					}
				}
			} icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
		} header: { Text(verbatim: ZagAppLanguage.localized("Why sign-in did not complete")) }
	}

	private var sessionSection: some View {
		Section(ZagAppLanguage.localized("Session")) {
			Label(ZagAppLanguage.template("Signed in. The developer session is held in this {0}'s Keychain.", arguments: [String(describing: ZagDeviceWording.noun)]), systemImage: "checkmark.seal")
				.font(.footnote).foregroundStyle(.green)
			if !model.teams.isEmpty {
				ForEach(model.teams, id: \.identifier) { team in
					LabeledContent(team.name, value: team.identifier).font(.footnote)
				}
			}
			Button(ZagAppLanguage.localized("Reauthenticate")) { model.reauthenticate() }
			if showsSignOut {
				Button(ZagAppLanguage.localized("Sign Out"), role: .destructive) { Task { await model.signOut() } }
					.disabled(model.isBusy)
			}
		}
	}

	private var disclaimerSection: some View {
		Section {} footer: {
			Text(verbatim: ZagAppLanguage.template("Your Apple Account password, two-factor codes and developer token stay on this {0} and are never logged. Authentication is performed on-device; nothing is revoked, signed or installed from this screen.", arguments: [String(describing: ZagDeviceWording.noun)]))
		}
	}

	@ViewBuilder private var interactiveSheet: some View {
		NavigationStack {
			Form {
				switch model.phase {
				case .awaitingConsent:
					Section {
						Text(verbatim: ZagAppLanguage.localized("Apple will send a verification code to your trusted devices or phone number.")).font(.footnote)
						Button(ZagAppLanguage.localized("Send Code")) { model.grantConsent(true) }
					}
				case .selectingPhone:
					Section(ZagAppLanguage.localized("Choose where to receive the code")) {
						ForEach(model.phoneChoices) { choice in
							Button(choice.display) { model.selectPhone(choice.id) }
						}
					}
				case .awaitingCode:
					Section {
						TextField(ZagAppLanguage.localized("Verification code"), text: $model.code)
							.keyboardType(.numberPad).textContentType(.oneTimeCode)
					} header: { Text(verbatim: ZagAppLanguage.localized("Two-Factor")) }

					Section {
						Button(ZagAppLanguage.localized("Cancel"), role: .cancel) {
							model.cancel()
						}
					}

				case .authenticating, .submitting:
					Section {
						HStack(spacing: 12) {
							ProgressView()

							Text(verbatim: model.phase == .submitting
								? ZagAppLanguage.localized("Verifying with Apple…")
								: ZagAppLanguage.localized("Waiting for Apple…"))
								.font(.subheadline)
						}
					}

				default:
					EmptyView()
				}
			}
			.navigationTitle(ZagAppLanguage.localized("Verification"))
			.navigationBarTitleDisplayMode(.inline)
			// Cancellation is explicit; phase changes never dismiss the sheet.
			.zagSetupToolbar(model.phase == .awaitingCode
				? .verify(enabled: model.canSubmitCode) { Task { await model.submitCode() } }
				: .cancel { model.cancel() })
		}
		.presentationDetents([.medium])
		.zagSuppressesProfileBadge()
	}

	private var statusIcon: String {
		switch model.phase {
		case .signedIn:   return "person.crop.circle.badge.checkmark"
		case .failed:     return "person.crop.circle.badge.exclamationmark"
		case .awaitingCode, .awaitingConsent, .selectingPhone: return "ellipsis.bubble"
		default:          return "person.crop.circle"
		}
	}
	private var statusColor: Color {
		switch model.phase {
		case .signedIn: return .green
		case .failed:   return .orange
		default:        return .accentColor
		}
	}
	private var statusTitle: String {
		switch model.phase {
		case .signedOut:       return ZagAppLanguage.localized("Not signed in")
		case .authenticating:  return ZagAppLanguage.localized("Signing in…")
		case .awaitingConsent: return ZagAppLanguage.localized("Confirm delivery")
		case .selectingPhone:  return ZagAppLanguage.localized("Choose a number")
		case .awaitingCode:    return ZagAppLanguage.localized("Enter your code")
		case .submitting:      return ZagAppLanguage.localized("Verifying…")
		case .signedIn:        return ZagAppLanguage.localized("Signed in")
		case .failed:          return ZagAppLanguage.localized("Sign-in failed")
		}
	}
	private var statusDetail: String {
		switch model.phase {
		case .signedIn: return "Personal Team and certificate inventory are available."
		case .failed:   return model.failure?.message ?? "Sign-in did not complete."
		default:        return ZagAppLanguage.localized("Sign in to your Apple Account on this device.")
		}
	}
}
#endif
