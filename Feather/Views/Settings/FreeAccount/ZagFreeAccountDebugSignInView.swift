#if DEBUG
import SwiftUI

// Debug builds only: the Apple Account sign-in screen driven by the real
// authenticator against simulated services. Release builds compile none of
// this file and show no entry point.

/// Owns the simulated service, clock and sign-in model for the screen.
@MainActor
final class ZagFreeAccountDebugLab: ObservableObject {
	let clock = ZagSimulationClock()
	let service: ZagSimulatedAuthenticationService
	let model: ZagFreeAccountSignInModel
	@Published var scenario: ZagFreeAccountSimulation.Scenario = .trustedDeviceCode {
		didSet { Task { await service.setScenario(scenario) } }
	}

	init() {
		service = ZagSimulatedAuthenticationService(scenario: .trustedDeviceCode, clock: clock)
		let diagnostics = ZagFreeAccountDiagnostics()
		model = ZagFreeAccountSignInModel(
			authenticator: ZagFreeAccountSimulation.makeAuthenticator(service: service, clock: clock, diagnostics: diagnostics),
			diagnostics: diagnostics
		)
	}

	/// Changes the scenario and waits until the service uses it.
	func select(_ scenario: ZagFreeAccountSimulation.Scenario) async {
		await service.setScenario(scenario)
		self.scenario = scenario
	}

	func fillSyntheticAccount() {
		model.appleID = ZagFreeAccountSimulation.appleID
		model.password = ZagFreeAccountSimulation.password
	}

	/// Apple stops accepting the stored session (as after a password change).
	func revokeSession() async {
		await service.setRejectsSessions(true)
		await model.checkSession()
	}

	/// Jumps 31 days ahead and relaunches, past the 30-day session expiry.
	func relaunchAfter31Days() async {
		clock.advance(31 * 86_400)
		await model.restore()
	}
}

struct ZagFreeAccountDebugSignInView: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	@StateObject private var lab = ZagFreeAccountDebugLab()
	var runsDemo = false

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		ZagFreeAccountDebugSignInContent(lab: lab, model: lab.model)
			.task {
				await lab.model.restore()
				if runsDemo { await ZagFreeAccountDebugDemo(lab: lab).run() }
			}
	}
}

private struct ZagFreeAccountDebugSignInContent: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	@ObservedObject var lab: ZagFreeAccountDebugLab
	@ObservedObject var model: ZagFreeAccountSignInModel
	@AppStorage("Feather.userTintColor") private var tintHex = "#0090FF"
	@FocusState private var focusedField: Field?

	private enum Field { case appleID, password }

	private var tint: Color { ZagWideGamutTint.color(hex: tintHex) }

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		Form {
			Section {
				ZagFreeAccountStatusCard(model: model, tint: tint)
					.listRowInsets(EdgeInsets())
					.listRowBackground(Color.clear)
			}

			switch model.phase {
			case .signedIn, .expired:
				sessionSection
			default:
				credentialsSection
			}

			if let notice = model.notice {
				Section {
					Label(notice, systemImage: "exclamationmark.circle")
						.foregroundStyle(.orange)
						.accessibilityIdentifier("freeAccount.notice")
				}
			}

			simulationSection
			diagnosticsSection
		}
		.navigationTitle(ZagAppLanguage.localized("Apple Account"))
		.navigationBarTitleDisplayMode(.inline)
		.zagWallpaperSurface()
		.sheet(isPresented: Binding(
			get: { model.prompt != nil },
			set: { presented in
				if !presented, model.prompt != nil { Task { await model.cancel() } }
			}
		)) {
			ZagFreeAccountCodeSheet(model: model, tint: tint)
		}
	}

	// MARK: Sections

	@ViewBuilder
	private var credentialsSection: some View {
		Section {
			TextField(ZagAppLanguage.localized("Apple Account"), text: $model.appleID, prompt: Text(verbatim: "name\(ZagFreeAccountSimulation.accountDomain)"))
				.textContentType(nil)
				.keyboardType(.emailAddress)
				.textInputAutocapitalization(.never)
				.autocorrectionDisabled()
				.focused($focusedField, equals: .appleID)
				.submitLabel(.next)
				.onSubmit { focusedField = .password }
				.disabled(model.isBusy)
				.accessibilityIdentifier("freeAccount.appleID")
			SecureField(ZagAppLanguage.localized("Password"), text: $model.password)
				.textContentType(nil)
				.privacySensitive()
				.focused($focusedField, equals: .password)
				.submitLabel(.go)
				.onSubmit { Task { await model.signIn() } }
				.disabled(model.isBusy)
				.accessibilityIdentifier("freeAccount.password")
		} header: {
			Text(verbatim: ZagAppLanguage.localized("Sign In"))
		}

		Section {
			if model.isBusy {
				HStack(spacing: 12) {
					ProgressView()
					Text(verbatim: ZagAppLanguage.localized("Signing In…")).foregroundStyle(.secondary)
					Spacer()
					Button(ZagAppLanguage.localized("Cancel"), role: .cancel) { Task { await model.cancel() } }
						.accessibilityIdentifier("freeAccount.cancel")
				}
			} else {
				ZagFreeAccountPrimaryButton(title: model.phase == .failed ? "Try Again" : "Sign In", enabled: model.canSubmitCredentials) {
					focusedField = nil
					Task { await model.signIn() }
				}
				.listRowBackground(Color.clear)
				.listRowInsets(EdgeInsets())
			}
		} footer: {
			Text(verbatim: ZagAppLanguage.localized("Your password is used only while signing in and is never stored. Only the session is kept, in this device's Keychain."))
		}
	}

	@ViewBuilder
	private var sessionSection: some View {
		if let session = model.state.session {
			Section {
				LabeledContent(ZagAppLanguage.localized("Apple Account"), value: session.maskedAppleID)
				LabeledContent(ZagAppLanguage.localized("Team"), value: session.team.name)
				LabeledContent(ZagAppLanguage.localized("Team ID"), value: session.team.identifier)
				if let expiresAt = session.expiresAt {
					LabeledContent(ZagAppLanguage.localized("Session Expires")) {
						Text(expiresAt, style: .date)
					}
				}
			} header: {
				Text(verbatim: ZagAppLanguage.localized("Account"))
			}

			if model.phase == .expired {
				Section {
					ZagFreeAccountPrimaryButton(title: "Sign In Again", enabled: true) {
						Task { await model.signOut() }
					}
					.listRowBackground(Color.clear)
					.listRowInsets(EdgeInsets())
				}
			}

			Section {
				if model.phase != .expired {
					Button {
						Task { await model.checkSession() }
					} label: {
						Label(ZagAppLanguage.localized("Check Session"), systemImage: "arrow.triangle.2.circlepath")
					}
					.disabled(model.isBusy)
				}
				Button(role: .destructive) {
					Task { await model.signOut() }
				} label: {
					Label(ZagAppLanguage.localized("Sign Out"), systemImage: "rectangle.portrait.and.arrow.right")
				}
				.accessibilityIdentifier("freeAccount.signOut")
			} footer: {
				Text(verbatim: ZagAppLanguage.localized("Signing out removes the session from this device's Keychain."))
			}
		}
	}

	private var simulationSection: some View {
		Section {
			Picker(ZagAppLanguage.localized("Apple Responds"), selection: $lab.scenario) {
				ForEach(ZagFreeAccountSimulation.Scenario.allCases) { scenario in
					Text(scenario.title).tag(scenario)
				}
			}
			.disabled(model.isBusy)
			Button {
				lab.fillSyntheticAccount()
			} label: {
				Label(ZagAppLanguage.localized("Fill Test Account"), systemImage: "person.text.rectangle")
			}
			.disabled(model.isBusy || model.phase == .signedIn)
			Button {
				Task { await lab.revokeSession() }
			} label: {
				Label(ZagAppLanguage.localized("Revoke Session"), systemImage: "xmark.seal")
			}
			.disabled(model.phase != .signedIn || model.isBusy)
			Button {
				Task { await lab.relaunchAfter31Days() }
			} label: {
				Label(ZagAppLanguage.localized("Relaunch 31 Days Later"), systemImage: "calendar.badge.clock")
			}
			.disabled(model.phase != .signedIn || model.isBusy)
		} header: {
			Label(ZagAppLanguage.localized("Simulation"), systemImage: "testtube.2")
		} footer: {
			Text(verbatim: ZagAppLanguage.template("Debug build only. Nothing leaves this device: Apple and anisette are simulated. Only {0} addresses are accepted, with the password \"{1}\" and the code {2}. Never enter a real Apple Account here.", arguments: [ZagAppLanguage.argument(ZagFreeAccountSimulation.accountDomain), ZagAppLanguage.argument(ZagFreeAccountSimulation.password), ZagAppLanguage.argument(ZagFreeAccountSimulation.verificationCode)]))
		}
	}

	private var diagnosticsSection: some View {
		Section {
			if model.diagnosticEntries.isEmpty {
				Text(verbatim: ZagAppLanguage.localized("No events yet")).foregroundStyle(.secondary)
			}
			ForEach(Array(model.diagnosticEntries.suffix(8).reversed().enumerated()), id: \.offset) { _, entry in
				VStack(alignment: .leading, spacing: 2) {
					Text(entry.message).font(.footnote)
					Text(entry.at, style: .time).font(.caption2).foregroundStyle(.secondary)
				}
			}
		} header: {
			Text(verbatim: ZagAppLanguage.localized("Diagnostics"))
		} footer: {
			Text(verbatim: ZagAppLanguage.localized("Redacted. Passwords, codes and session tokens are never recorded."))
		}
	}
}

// MARK: - Components

private struct ZagFreeAccountStatusCard: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	@ObservedObject var model: ZagFreeAccountSignInModel
	let tint: Color

	private var symbol: String {
		switch model.phase {
		case .signedOut: return "person.crop.circle.badge.plus"
		case .working: return "person.crop.circle.badge.clock"
		case .awaitingCode: return "lock.shield"
		case .signedIn: return "person.crop.circle.badge.checkmark"
		case .expired: return "person.crop.circle.badge.exclamationmark"
		case .failed: return "person.crop.circle.badge.xmark"
		}
	}

	private var colour: Color {
		switch model.phase {
		case .signedIn: return .green
		case .expired: return .orange
		case .failed: return .red
		default: return tint
		}
	}

	private var title: String {
		if model.isBusy, model.phase != .awaitingCode { return "Signing In…" }
		switch model.phase {
		case .signedOut: return ZagAppLanguage.localized("Not Signed In")
		case .working: return "Signing In…"
		case .awaitingCode: return ZagAppLanguage.localized("Verification Required")
		case .signedIn: return "Signed In"
		case .expired: return "Session Expired"
		case .failed: return "Sign-In Failed"
		}
	}

	private var detail: String {
		switch model.state {
		case .signedOut: return ZagAppLanguage.localized("Sign in with a free Apple Account to sign apps with your Personal Team.")
		case .authenticating: return ZagAppLanguage.localized("Contacting the simulated Apple service.")
		case .awaitingTwoFactor: return ZagAppLanguage.localized("Enter the verification code to finish signing in.")
		case .signedIn(let session): return "\(session.maskedAppleID) · \(session.team.name)"
		case .sessionExpired: return ZagAppLanguage.localized("Apple no longer accepts this session. Sign in again to keep signing apps.")
		case .failed(let failure): return "\(failure.message) \(failure.recovery)."
		}
	}

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		HStack(alignment: .top, spacing: 14) {
			Image(systemName: symbol)
				.font(.system(size: 34, weight: .regular))
				.symbolRenderingMode(.hierarchical)
				.foregroundStyle(colour)
				.frame(width: 44)
				.contentTransition(.opacity)
			VStack(alignment: .leading, spacing: 4) {
				HStack(spacing: 8) {
					Text(title).font(.headline)
					Text(verbatim: ZagAppLanguage.localized("SIMULATED"))
						.font(.caption2.weight(.bold))
						.padding(.horizontal, 6)
						.padding(.vertical, 2)
						.foregroundStyle(.orange)
						.background(Color.orange.opacity(0.15), in: Capsule())
				}
				Text(detail)
					.font(.subheadline)
					.foregroundStyle(.secondary)
					.fixedSize(horizontal: false, vertical: true)
			}
			Spacer(minLength: 0)
		}
		.padding(16)
		.zagFreeAccountGlass(in: RoundedRectangle(cornerRadius: 22, style: .continuous))
		.animation(.snappy, value: model.phase)
		.accessibilityElement(children: .combine)
		.accessibilityIdentifier("freeAccount.status")
	}
}

struct ZagFreeAccountPrimaryButton: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	let title: String
	let enabled: Bool
	let action: () -> Void

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		if #available(iOS 26, *) {
			Button(action: action) {
				Text(title).font(.headline).frame(maxWidth: .infinity, minHeight: 44)
			}
			.buttonStyle(.glassProminent)
			.disabled(!enabled)
		} else {
			Button(action: action) {
				Text(title).font(.headline).frame(maxWidth: .infinity, minHeight: 44)
			}
			.buttonStyle(.borderedProminent)
			.disabled(!enabled)
		}
	}
}

struct ZagFreeAccountCodeSheet: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	@ObservedObject var model: ZagFreeAccountSignInModel
	let tint: Color
	@FocusState private var focused: Bool

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		NavigationStack {
			VStack(spacing: 20) {
				if let prompt = model.prompt {
					Image(systemName: "lock.shield")
						.font(.system(size: 44))
						.symbolRenderingMode(.hierarchical)
						.foregroundStyle(tint)
					Text(prompt.message)
						.multilineTextAlignment(.center)
						.foregroundStyle(.secondary)
						.fixedSize(horizontal: false, vertical: true)
					TextField(ZagAppLanguage.localized("Code"), text: $model.code)
						.keyboardType(.numberPad)
						.textContentType(.oneTimeCode)
						.font(.system(size: 30, weight: .semibold, design: .monospaced))
						.multilineTextAlignment(.center)
						.padding(.vertical, 12)
						.zagFreeAccountGlass(in: RoundedRectangle(cornerRadius: 16, style: .continuous))
						.focused($focused)
						.disabled(model.isBusy)
						.accessibilityIdentifier("freeAccount.code")
					if prompt.isRetry {
						Text(verbatim: ZagAppLanguage.template("That code was not accepted. {0} {1} left.", arguments: [ZagAppLanguage.argument(prompt.attemptsRemaining), ZagAppLanguage.argument(prompt.attemptsRemaining == 1 ? "attempt" : "attempts")]))
							.font(.footnote)
							.foregroundStyle(.red)
					}
					if let notice = model.notice {
						Text(notice).font(.footnote).foregroundStyle(.orange)
					}
					if model.isBusy {
						ProgressView(ZagAppLanguage.localized("Verifying…"))
					} else {
						ZagFreeAccountPrimaryButton(title: "Verify", enabled: model.canSubmitCode) {
							Task { await model.submitCode() }
						}
						if let alternative = prompt.alternativeAction {
							Button(alternative) { Task { await model.requestCodeBySMS() } }
								.font(.subheadline)
						}
					}
				}
				Spacer(minLength: 0)
			}
			.padding(24)
			.navigationTitle(model.prompt?.title ?? ZagAppLanguage.localized("Verification Code"))
			.navigationBarTitleDisplayMode(.inline)
			.toolbar {
				ToolbarItem(placement: .cancellationAction) {
					Button(ZagAppLanguage.localized("Cancel")) { Task { await model.cancel() } }
						.accessibilityIdentifier("freeAccount.codeCancel")
				}
			}
			.onAppear { focused = true }
		}
		.presentationDetents([.medium, .large])
		.interactiveDismissDisabled()
	}
}

extension View {
	@ViewBuilder
	func zagFreeAccountGlass<S: Shape>(in shape: S) -> some View {
		if #available(iOS 26.0, *) {
			self.glassEffect(.regular, in: shape)
		} else {
			self.background(.ultraThinMaterial, in: shape)
		}
	}
}

// MARK: - Launch hook and scripted demo

/// `-ZagFreeAccountDebugSignIn` opens the screen at launch;
/// `-ZagFreeAccountDebugDemo` also plays the scripted walkthrough used for
/// screenshots and the simulator UI test.
struct ZagFreeAccountDebugLaunchHook: ViewModifier {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@State private var presented = ProcessInfo.processInfo.arguments.contains("-ZagFreeAccountDebugSignIn")
		|| ProcessInfo.processInfo.arguments.contains("-ZagFreeAccountDebugDemo")

	func body(content: Content) -> some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		content.fullScreenCover(isPresented: $presented) {
			NavigationStack {
				ZagFreeAccountDebugSignInView(runsDemo: ProcessInfo.processInfo.arguments.contains("-ZagFreeAccountDebugDemo"))
					.toolbar {
						ToolbarItem(placement: .topBarTrailing) {
							Button { presented = false } label: { Image(systemName: "xmark") }
								.accessibilityLabel(ZagAppLanguage.localized("Close"))
						}
					}
			}
		}
	}
}

/// Plays the flow through the same model calls the buttons make, typing
/// synthetic values only. Each step is written to a log in the app's
/// temporary directory so the UI test can take a screenshot and check it.
@MainActor
struct ZagFreeAccountDebugDemo {
	static let logName = "zag-free-account-demo.log"
	let lab: ZagFreeAccountDebugLab
	private var model: ZagFreeAccountSignInModel { lab.model }

	private func step(_ name: String, hold seconds: Double = 2.5) async {
		let line = "STEP \(name) phase=\(model.phase) busy=\(model.isBusy) prompt=\(model.prompt != nil) passwordField=\(model.password.isEmpty ? "empty" : "filled") codeField=\(model.code.isEmpty ? "empty" : "filled")\n"
		append(line)
		try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
	}

	private func check(_ ok: Bool, _ label: String) { append("\(ok ? "PASS" : "FAIL") \(label)\n") }

	private func append(_ line: String) {
		let url = FileManager.default.temporaryDirectory.appendingPathComponent(Self.logName)
		if let handle = try? FileHandle(forWritingTo: url) {
			handle.seekToEndOfFile()
			handle.write(Data(line.utf8))
			try? handle.close()
		} else {
			try? Data(line.utf8).write(to: url)
		}
	}

	private func type(_ text: String, into keyPath: ReferenceWritableKeyPath<ZagFreeAccountSignInModel, String>) async {
		for character in text {
			model[keyPath: keyPath].append(character)
			try? await Task.sleep(nanoseconds: 35_000_000)
		}
	}

	/// No Keychain item or preference may hold the password or a code.
	private func nothingSecretStored() -> Bool {
		let defaults = UserDefaults.standard.dictionaryRepresentation().description
		let secrets = ZagKeychainFreeAccountSecretStore(service: ZagFreeAccountSimulation.keychainService)
		let session = UserDefaults.standard.data(forKey: ZagFreeAccountSimulation.sessionKey)
			.flatMap { try? JSONDecoder().decode(ZagFreeAccountSession.self, from: $0) }
		let stored = session.flatMap { try? secrets.load(.session, account: $0.accountID) }.map { String(decoding: $0, as: UTF8.self) } ?? ""
		return [ZagFreeAccountSimulation.password, ZagFreeAccountSimulation.verificationCode, "111111"].allSatisfy {
			!defaults.contains($0) && !stored.contains($0)
		}
	}

	func run() async {
		try? FileManager.default.removeItem(at: FileManager.default.temporaryDirectory.appendingPathComponent(Self.logName))
		if model.phase != .signedOut { await model.signOut() }
		await step("01-signed-out")

		// Wrong password.
		await lab.select(.trustedDeviceCode)
		await type(ZagFreeAccountSimulation.appleID, into: \.appleID)
		await type("wrong-password", into: \.password)
		await step("02-credentials-entered", hold: 1.5)
		await model.signIn()
		check(model.failure?.kind == .invalidCredentials && model.password.isEmpty, "incorrect password fails and clears the field")
		await step("03-incorrect-password")

		// Correct password, then a wrong code, then the right one.
		await type(ZagFreeAccountSimulation.password, into: \.password)
		await model.signIn()
		check(model.phase == .awaitingCode && model.prompt?.alternativeAction != nil, "verification code requested")
		await step("04-code-requested")
		await type("111111", into: \.code)
		await model.submitCode()
		check(model.prompt?.isRetry == true && model.prompt?.attemptsRemaining == 2 && model.code.isEmpty, "wrong code keeps the prompt with 2 attempts left")
		await step("05-code-retry")
		await type(ZagFreeAccountSimulation.verificationCode, into: \.code)
		await step("06-code-entered", hold: 1)
		await model.submitCode()
		check(model.phase == .signedIn && model.state.session?.team.kind == .personalFree, "signed in with the Personal Team")
		check(nothingSecretStored(), "no password or code in preferences or the Keychain")
		await step("07-signed-in")

		// Apple revokes the session.
		await lab.revokeSession()
		check(model.phase == .expired, "a revoked session shows as expired")
		await step("08-session-revoked")

		// Sign out.
		await model.signOut()
		check(model.phase == .signedOut && UserDefaults.standard.data(forKey: ZagFreeAccountSimulation.sessionKey) == nil, "sign-out removes the session")
		await step("09-signed-out-again")

		// Cancel at the code prompt.
		await type(ZagFreeAccountSimulation.password, into: \.password)
		await model.signIn()
		await step("10-code-requested-again", hold: 1.5)
		await model.cancel()
		check(model.failure?.kind == .cancelled && model.prompt == nil, "cancelling at the code prompt ends sign-in")
		await step("11-cancelled")

		// Sign in directly, then relaunch after the session's expiry.
		await lab.select(.signInSucceeds)
		await type(ZagFreeAccountSimulation.password, into: \.password)
		await model.signIn()
		await step("12-signed-in-direct", hold: 1.5)
		await lab.relaunchAfter31Days()
		check(model.phase == .expired, "a session past its expiry is expired after relaunch")
		await step("13-expired-after-relaunch")
		await model.signOut()

		// A failure Apple could return.
		await lab.select(.accountLocked)
		await type(ZagFreeAccountSimulation.password, into: \.password)
		await model.signIn()
		check(model.failure?.kind == .accountLocked, "a locked account explains what to do")
		await step("14-account-locked")
		await lab.select(.trustedDeviceCode)
		append("DONE\n")
	}
}
#endif
