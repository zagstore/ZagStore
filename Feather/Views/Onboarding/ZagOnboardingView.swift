import SwiftUI
import CoreData

/// First-launch setup: Welcome, signing method, Apple ID or certificate,
/// Zag VPN permission, pairing where it is still needed, then Zag Store. Steps already satisfied
/// are skipped or shown as done; every step except Welcome can be left for
/// later in Settings.
struct ZagOnboardingView: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	/// This launch's live check found the saved pairing no longer accepted.
	var pairingRejected = false
	/// Set when opened as the Setup Guide (from Settings, or for pairing after
	/// it was removed): a Close button is shown and nothing is required.
	var close: (() -> Void)? = nil
	let finish: () -> Void

	@StateObject private var model: ZagOnboardingModel

	init(pairingRejected: Bool = false, start: ZagOnboardingModel.Step = .welcome,
		 close: (() -> Void)? = nil, finish: @escaping () -> Void) {
		self.pairingRejected = pairingRejected
		self.close = close
		self.finish = finish
		_model = StateObject(wrappedValue: ZagOnboardingModel(start: start))
	}
	@ObservedObject private var pairing = ZagRPPairingCore.shared
	@AppStorage("Feather.userTintColor") private var tintHex = "#0090FF"
	@Environment(\.accessibilityReduceMotion) private var reduceMotion
	@Environment(\.scenePhase) private var scenePhase
	@Environment(\.dynamicTypeSize) private var dynamicTypeSize
	@State private var showsCertificateImport = false
	@State private var showsAppleIDSignIn = false
	@State private var showsPairingSetup = false

	private var tint: Color { ZagWideGamutTint.color(hex: tintHex) }

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		NavigationStack {
			GeometryReader { proxy in
				let compact = proxy.size.width <= 375 || proxy.size.height < 600
				ScrollView {
					page(compact: compact)
						.frame(maxWidth: 540)
						.padding(.horizontal, compact ? 16 : 24)
						.padding(.vertical, compact ? 8 : 20)
						.frame(maxWidth: .infinity, minHeight: proxy.size.height)
				}
				.scrollBounceBehavior(.basedOnSize)
				.id(model.step)
				.transition(pageTransition)
			}
			.animation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.46, dampingFraction: 0.88), value: model.step)
			.background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
			.safeAreaInset(edge: .top, spacing: 0) { header }
			.safeAreaInset(edge: .bottom, spacing: 0) { actions }
			.toolbar(.hidden, for: .navigationBar)
			.navigationDestination(isPresented: $showsAppleIDSignIn) {
				ZagAppleAccountSignInView()
					.navigationTitle(ZagAppLanguage.localized("Apple ID"))
			}
			.navigationDestination(isPresented: $showsPairingSetup) {
				InstallationView()
			}
		}
		.tint(tint)
		.zagSuppressesProfileBadge()
		.sheet(isPresented: $showsCertificateImport, onDismiss: refresh) { CertificatesAddView() }
		.onAppear(perform: refresh)
		.onChange(of: showsAppleIDSignIn) { if !$0 { refresh() } }
		.onChange(of: showsPairingSetup) { if !$0 { refresh() } }
		.onChange(of: scenePhase) { if $0 == .active { refresh() } }
		.onChange(of: pairingRejected) { _ in refresh() }
		.onReceive(pairing.objectWillChange) { DispatchQueue.main.async { refresh() } }
		// A certificate from Safari, or an Apple ID from Zag Loader, arrives
		// in a setup sheet over this screen.
		.onReceive(NotificationCenter.default.publisher(for: .NSManagedObjectContextDidSave)) { _ in
			DispatchQueue.main.async { refresh() }
		}
		.onReceive(NotificationCenter.default.publisher(for: .zagUpdatesSheetVisibilityDidChange)) { _ in
			DispatchQueue.main.async { refresh() }
		}
	}

	private func refresh() {
		model.refresh(pairingRejected: pairingRejected)
	}

	private var pageTransition: AnyTransition {
		guard !reduceMotion else { return .opacity }
		let edge: Edge = model.forward ? .trailing : .leading
		return .asymmetric(insertion: .move(edge: edge).combined(with: .opacity),
						   removal: .move(edge: edge == .trailing ? .leading : .trailing).combined(with: .opacity))
	}

	// MARK: Chrome

	private var header: some View {
		HStack {
			// Fixed-width ends keep the progress dots centred.
			ZStack {
				if model.canGoBack {
					Button { model.back() } label: {
						Image(systemName: "chevron.backward")
							.font(.system(size: 17, weight: .semibold))
							.frame(width: 44, height: 44)
					}
					.accessibilityLabel(ZagAppLanguage.localized("Back"))
				}
			}
			.frame(width: 44, height: 44)
			Spacer()
			if model.step != .welcome {
				ZagOnboardingProgressDots(steps: model.progressSteps, current: model.step, tint: tint)
			}
			Spacer()
			ZStack {
				if let close {
					Button(action: close) {
						Image(systemName: "xmark")
							.font(.system(size: 15, weight: .semibold))
							.foregroundStyle(.secondary)
							.frame(width: 30, height: 30)
							.background(Color(uiColor: .tertiarySystemFill), in: Circle())
							.frame(width: 44, height: 44)
					}
					.accessibilityLabel(ZagAppLanguage.localized("Close"))
				}
			}
			.frame(width: 44, height: 44)
		}
		.padding(.horizontal, 8)
		.frame(height: 44)
	}

	private var actions: some View {
		VStack(spacing: 6) {
			primaryButton
			if let secondary = secondaryAction {
				Button(ZagAppLanguage.localized(secondary.title), action: secondary.perform)
					.font(.body.weight(.medium))
					.frame(maxWidth: .infinity, minHeight: 44)
			}
		}
		.padding(.horizontal, 24)
		.padding(.top, 10)
		.padding(.bottom, 8)
		.frame(maxWidth: 540)
		.frame(maxWidth: .infinity)
		.background(alignment: .top) {
			LinearGradient(colors: [Color(uiColor: .systemGroupedBackground).opacity(0), Color(uiColor: .systemGroupedBackground)],
						   startPoint: .top, endPoint: .center)
				.ignoresSafeArea()
				.allowsHitTesting(false)
		}
	}

	@ViewBuilder private var primaryButton: some View {
		let (title, enabled) = primaryAction
		let label = Text(verbatim: ZagAppLanguage.localized(title)).font(.headline).frame(maxWidth: .infinity, minHeight: 34)
		if #available(iOS 26.0, *) {
			Button(action: primary) { label }
				.buttonStyle(.glassProminent)
				.controlSize(.large)
				.disabled(!enabled)
		} else {
			Button(action: primary) { label }
				.buttonStyle(.borderedProminent)
				.buttonBorderShape(.capsule)
				.controlSize(.large)
				.disabled(!enabled)
		}
	}

	private var primaryAction: (String, Bool) {
		switch model.step {
		case .welcome: ("Get Started", true)
		case .signing: ("Continue", model.method != nil)
		case .account:
			if model.methodReady { ("Continue", true) }
			else { (model.method == .appleID ? "Sign In with Apple ID" : "Import Certificate", true) }
		case .vpn where !model.vpnAvailable: ("Continue", true)
		case .vpn: (model.vpnReady ? "Continue" : (model.vpnRequesting ? "Waiting for iOS…" : (model.vpnDenied ? "Try Again" : "Allow Zag VPN")), !model.vpnRequesting)
		case .pairing: (model.pairingReady ? "Continue" : "Set Up Pairing", true)
		case .done: ("Open Zag Store", true)
		}
	}

	private func primary() {
		switch model.step {
		case .account where !model.methodReady:
			if model.method == .appleID { showsAppleIDSignIn = true } else { showsCertificateImport = true }
		case .vpn where model.vpnAvailable && !model.vpnReady:
			model.requestVPNPermission()
		case .pairing where !model.pairingReady:
			showsPairingSetup = true
		case .done:
			model.applyChoice()
			finish()
		default:
			model.advance()
		}
	}

	private var secondaryAction: (title: String, perform: () -> Void)? {
		switch model.step {
		case .signing, .account where !model.methodReady: ("Set Up Later", { model.skipSigning() })
		case .vpn where model.vpnAvailable && !model.vpnReady: ("Not Now", { model.deferVPN() })
		case .pairing where !model.pairingReady: ("Not Now", { model.deferPairing() })
		default: nil
		}
	}

	// MARK: Pages

	@ViewBuilder private func page(compact: Bool) -> some View {
		switch model.step {
		case .welcome: welcome(compact: compact)
		case .signing: signing(compact: compact)
		case .account: account
		case .vpn: vpnPage
		case .pairing: pairingPage
		case .done: done
		}
	}

	private func welcome(compact: Bool) -> some View {
		VStack(spacing: compact ? 16 : 30) {
			ZagOnboardingArtwork(compact: compact)
			VStack(spacing: 10) {
				Text(verbatim: ZagAppLanguage.localized("Initial Setup"))
					.font(.largeTitle.weight(.bold))
					.multilineTextAlignment(.center)
					.accessibilityAddTraits(.isHeader)
				VStack(spacing: 2) {
					Text(verbatim: ZagAppLanguage.localized("Discover, sign and install apps"))
						.lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
						.minimumScaleFactor(0.8)
					Text(verbatim: ZagAppLanguage.localized("from your favourite repositories"))
						.lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
						.minimumScaleFactor(0.8)
				}
				.font(.title3)
				.foregroundStyle(.secondary)
				.multilineTextAlignment(.center)
			}
			VStack(alignment: .leading, spacing: compact ? 12 : 20) {
				feature("square.stack.3d.up.fill", "Your repositories",
						"Altstore compatible sources.")
				feature("signature", "Signed your way",
						"Own certificate or free Apple IDs.")
				feature("iphone.gen3.radiowaves.left.and.right", ZagAppLanguage.template("Installed on this {0}", arguments: [ZagAppLanguage.argument(ZagDeviceWording.noun)]),
						"No computer needed.")
			}
			.padding(compact ? 14 : 22)
			.background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
		}
	}

	private func signing(compact: Bool) -> some View {
		VStack(spacing: compact ? 16 : 24) {
			VStack(spacing: 8) {
				ZagSetupHeader(symbol: "signature", title: "Choose How to Sign")
				VStack(spacing: 4) {
					Text(verbatim: ZagAppLanguage.localized("Apps must be signed before they install."))
						.lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
						.minimumScaleFactor(0.72)
					Text(verbatim: ZagAppLanguage.localized("You can change this anytime in Settings."))
				}
				.font(.callout)
				.foregroundStyle(.secondary)
				.multilineTextAlignment(.center)
				.fixedSize(horizontal: false, vertical: true)
			}
			VStack(spacing: 12) {
				methodCard(.certificate, symbol: "checkmark.seal.fill", title: "Certificate",
						   detail: "Use a .p12 and .mobileprovision. Apps last as long as the certificate.",
						   status: model.certificateReady ? "Imported" : nil)
				methodCard(.appleID, symbol: "person.crop.circle.fill", title: "Apple IDs",
						   detail: "Sign with free Apple IDs. Apps renew every 7 days, up to 3 at a time.",
						   status: model.appleIDName.map { ZagAppLanguage.template("Signed in as {0}", arguments: [ZagAppLanguage.argument($0)]) })
			}
		}
	}

	@ViewBuilder private var account: some View {
		if model.method == .appleID {
			VStack(spacing: 22) {
				ZagSetupHeader(symbol: model.appleIDReady ? "checkmark.seal.fill" : "person.crop.circle.badge.plus",
							   tone: model.appleIDReady ? .success : .accent,
							   title: model.appleIDReady ? "Apple ID Ready" : "Sign In with Apple ID",
							   message: model.appleIDName.map { ZagAppLanguage.template("Signed in as {0}. Zag Store signs and renews your apps with it.", arguments: [ZagAppLanguage.argument($0)]) }
								?? ZagAppLanguage.template("Your password and codes stay on this {0}. Zag Store uses your Personal Team to sign apps.", arguments: [ZagAppLanguage.argument(ZagDeviceWording.noun)]))
				if !model.appleIDReady {
					note("laptopcomputer.and.iphone", "Installed Zag Store with Zag Loader? Your Apple ID transfers from your computer automatically when you open Zag Store.")
				}
			}
		} else {
			VStack(spacing: 22) {
				ZagSetupHeader(symbol: model.certificateReady ? "checkmark.seal.fill" : "doc.badge.plus",
							   tone: model.certificateReady ? .success : .accent,
							   title: model.certificateReady ? "Certificate Ready" : "Import Your Certificate",
							   message: model.certificateReady
								? "Your certificate is saved and ready for signing."
								: "Choose your .p12 certificate, its password and the matching provisioning profile.")
				if !model.certificateReady {
					note("safari", "Setting up from zagstore.app? Turn on automatic signing setup there, and your certificate arrives here securely.")
				}
			}
		}
	}

	@ViewBuilder private var vpnPage: some View {
		if model.vpnAvailable { zagVPNPage } else { externalTunnelPage }
	}

	/// This copy's signature can't run Zag VPN: the same step introduces
	/// the external tunnel, with the real reason and the tunnel's state.
	private var externalTunnelPage: some View {
		VStack(spacing: 22) {
			ZagVPNGlobe(visual: model.externalTunnelOn ? .limited : .disconnected, tint: tint, size: 170)
			ZagSetupHeader(symbol: model.externalTunnelOn ? "checkmark.seal.fill" : "point.3.connected.trianglepath.dotted",
						   tone: model.externalTunnelOn ? .success : .accent,
						   title: model.externalTunnelOn ? "External Tunnel Found" : "Use an External Tunnel",
						   message: ZagVPNController.shared.externalTunnelReason)
			VStack(alignment: .leading, spacing: 14) {
				feature("point.3.connected.trianglepath.dotted", "Your local tunnel app", "Connect it whenever Zag Store installs, updates or renews apps. Zag Store never changes or disconnects it.")
				feature("checkmark.shield", "Checked, not assumed", ZagAppLanguage.template("Zag Store shows the tunnel as ready only after this {0}'s services answer through it.", arguments: [ZagAppLanguage.argument(ZagDeviceWording.noun)]))
				feature("globe", "Same Zag VPN page", "Its status, device services and history stay in Zag VPN in Settings.")
			}
			.padding(20)
			.background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
		}
		.task {
			await ZagVPNController.shared.reload()
			model.refresh()
		}
	}

	private var zagVPNPage: some View {
		VStack(spacing: 22) {
			ZagVPNGlobe(visual: model.vpnReady ? .connected : (model.vpnDenied ? .limited : .disconnected), tint: tint, size: 170)
			ZagSetupHeader(symbol: model.vpnReady ? "checkmark.seal.fill" : "globe",
						   tone: model.vpnReady ? .success : .accent,
						   title: model.vpnReady ? "Zag VPN Ready" : "Allow Zag VPN",
						   message: model.vpnReady
							? "Zag VPN connects by itself when Zag Store installs, updates or removes apps."
							: ZagAppLanguage.template("Zag Store reaches this {0}'s installation services through Zag VPN, a local tunnel built into the app.", arguments: [ZagAppLanguage.argument(ZagDeviceWording.noun)]))
			VStack(alignment: .leading, spacing: 14) {
				feature("lock.shield", "Not a privacy VPN", "It doesn't hide your location or route your browsing. Websites and other apps keep using your normal connection.")
				feature("iphone.gen3.radiowaves.left.and.right", ZagAppLanguage.template("Stays on this {0}", arguments: [ZagAppLanguage.argument(ZagDeviceWording.noun)]), ZagAppLanguage.template("Traffic only goes between Zag Store and this {0}'s own services.", arguments: [ZagAppLanguage.argument(ZagDeviceWording.noun)]))
				feature("bolt.horizontal.circle", "Connects when needed", "On while apps install or renew, then back off. You can change this in Zag VPN.")
			}
			.padding(20)
			.background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
			if model.vpnDenied {
				note("hand.raised", "iOS didn't allow the configuration. Tap Try Again and choose Allow, or set it up later in Zag VPN.")
			} else if !model.vpnReady {
				note("checkmark.shield", "iOS asks once to add a VPN configuration. Choose Allow.")
			}
		}
	}

	private var pairingPage: some View {
		VStack(spacing: 22) {
			ZagSetupHeader(symbol: model.pairingReady ? "checkmark.seal.fill" : "iphone.gen3.radiowaves.left.and.right",
						   tone: model.pairingReady ? .success : .accent,
						   title: model.pairingReady ? "Pairing Ready" : ZagAppLanguage.template("Pair This {0}", arguments: [ZagAppLanguage.argument(ZagDeviceWording.noun)]),
						   message: model.pairingReady
							? ZagAppLanguage.template("Zag Store can install and renew apps on this {0}.", arguments: [ZagAppLanguage.argument(ZagDeviceWording.noun)])
							: "Pairing lets Zag Store install and renew apps directly. You can browse and sign without it.")
			if !model.pairingReady {
				VStack(alignment: .leading, spacing: 16) {
					if model.isLegacyDevice {
						step(1, ZagAppLanguage.template("Create a pairing file for this {0} on a computer with Zag Loader", arguments: [ZagAppLanguage.argument(ZagDeviceWording.noun == "iPhone" ? "phone" : ZagDeviceWording.noun)]))
						step(2, ZagAppLanguage.template("Save the file to Files on this {0}, then import it in Pairing setup.", arguments: [ZagAppLanguage.argument(ZagDeviceWording.noun)]))
						step(3, model.vpnAvailable
							 ? ZagAppLanguage.template("Connect Zag VPN so Zag Store can reach this {0}'s services.", arguments: [ZagAppLanguage.argument(ZagDeviceWording.noun)])
							 : ZagAppLanguage.template("Connect your local tunnel app so Zag Store can reach this {0}'s services.", arguments: [ZagAppLanguage.argument(ZagDeviceWording.noun)]))
					} else if model.vpnAvailable {
						step(1, "Tap Set Up Pairing. Zag VPN connects for it.")
						step(2, ZagAppLanguage.template("This {0} pairs with itself; no computer is needed.", arguments: [ZagAppLanguage.argument(ZagDeviceWording.noun)]))
						step(3, "Afterwards Zag VPN connects by itself whenever apps install or renew.")
					} else {
						step(1, "Connect your local tunnel app, then tap Set Up Pairing.")
						step(2, ZagAppLanguage.template("This {0} pairs with itself; no computer is needed.", arguments: [ZagAppLanguage.argument(ZagDeviceWording.noun)]))
						step(3, "Keep the tunnel connected whenever apps install or renew.")
					}
					if model.method == .appleID {
						note("hammer.fill", "Settings › Privacy & Security › Developer Mode.")
					}
				}
				.padding(20)
				.background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
			}
		}
	}

	private var done: some View {
		VStack(spacing: 26) {
			ZagSetupHeader(symbol: "checkmark.seal.fill", tone: .success, title: "You're All Set",
						   message: "Zag Store is ready!")
			VStack(spacing: 0) {
				summaryRow("signature", "Signing", value: signingSummary.0, ready: signingSummary.1)
				Divider().padding(.leading, 52)
				if model.vpnAvailable {
					summaryRow("globe", "Zag VPN", value: ZagAppLanguage.localized(model.vpnReady ? "Allowed" : "Set up later"), ready: model.vpnReady)
				} else {
					summaryRow("globe", "External Tunnel", value: ZagAppLanguage.localized(model.externalTunnelOn ? "Connected" : "Connect when needed"), ready: model.externalTunnelOn)
				}
				Divider().padding(.leading, 52)
				summaryRow("iphone.gen3.radiowaves.left.and.right", "Pairing",
						   value: ZagAppLanguage.localized(model.pairingReady ? "Ready" : "Set up later"), ready: model.pairingReady)
			}
			.background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
		}
	}

	private var signingSummary: (String, Bool) {
		switch model.method {
		case .certificate where model.certificateReady: (ZagAppLanguage.localized("Certificate"), true)
		case .appleID where model.appleIDReady: (model.appleIDName ?? ZagAppLanguage.localized("Apple ID"), true)
		default: (ZagAppLanguage.localized("Set up later"), false)
		}
	}

	// MARK: Parts

	private func feature(_ symbol: String, _ title: String, _ detail: String) -> some View {
		HStack(alignment: .top, spacing: 16) {
			Image(systemName: symbol)
				.font(.system(size: 22, weight: .semibold))
				.symbolRenderingMode(.hierarchical)
				.foregroundStyle(tint)
				.frame(width: 32)
				.accessibilityHidden(true)
			VStack(alignment: .leading, spacing: 3) {
				Text(verbatim: ZagAppLanguage.localized(title)).font(.headline)
				Text(verbatim: ZagAppLanguage.localized(detail)).font(.subheadline).foregroundStyle(.secondary)
					.fixedSize(horizontal: false, vertical: true)
			}
		}
		.accessibilityElement(children: .combine)
	}

	private func methodCard(_ method: ZagOnboardingModel.Method, symbol: String, title: String,
							detail: String, status: String?) -> some View {
		let selected = model.method == method
		return Button {
			UISelectionFeedbackGenerator().selectionChanged()
			model.method = method
		} label: {
			HStack(alignment: .top, spacing: 14) {
				Image(systemName: symbol)
					.font(.system(size: 24, weight: .semibold))
					.symbolRenderingMode(.hierarchical)
					.foregroundStyle(tint)
					.frame(width: 34, height: 34)
				VStack(alignment: .leading, spacing: 4) {
					Text(verbatim: ZagAppLanguage.localized(title)).font(.headline).foregroundStyle(.primary)
					Text(verbatim: ZagAppLanguage.localized(detail)).font(.subheadline).foregroundStyle(.secondary)
						.multilineTextAlignment(.leading)
						.fixedSize(horizontal: false, vertical: true)
					if let status {
						Label(ZagAppLanguage.localized(status), systemImage: "checkmark.circle.fill")
							.font(.footnote.weight(.semibold))
							.foregroundStyle(.green)
							.lineLimit(1)
					}
				}
				.frame(maxWidth: .infinity, alignment: .leading)
				Image(systemName: selected ? "checkmark.circle.fill" : "circle")
					.font(.system(size: 22))
					.foregroundStyle(selected ? tint : Color(uiColor: .tertiaryLabel))
			}
			.padding(18)
			.background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
			.overlay {
				RoundedRectangle(cornerRadius: 20, style: .continuous)
					.strokeBorder(selected ? tint : Color.clear, lineWidth: 2)
			}
			.contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
		}
		.buttonStyle(.plain)
		.animation(.easeInOut(duration: 0.18), value: selected)
		.accessibilityAddTraits(selected ? .isSelected : [])
	}

	private func note(_ symbol: String, _ text: String) -> some View {
		HStack(alignment: .top, spacing: 12) {
			Image(systemName: symbol)
				.font(.system(size: 17, weight: .semibold))
				.foregroundStyle(.secondary)
				.frame(width: 24)
				.accessibilityHidden(true)
			Text(verbatim: ZagAppLanguage.localized(text))
				.font(.footnote)
				.foregroundStyle(.secondary)
				.fixedSize(horizontal: false, vertical: true)
			Spacer(minLength: 0)
		}
	}

	private func step(_ number: Int, _ text: String) -> some View {
		HStack(alignment: .firstTextBaseline, spacing: 12) {
			Text("\(number)")
				.font(.subheadline.weight(.bold).monospacedDigit())
				.foregroundStyle(tint)
				.frame(width: 26, height: 26)
				.background(tint.opacity(0.14), in: Circle())
				.accessibilityHidden(true)
			Text(verbatim: ZagAppLanguage.localized(text))
				.font(.subheadline)
				.fixedSize(horizontal: false, vertical: true)
		}
		.accessibilityElement(children: .combine)
		.accessibilityLabel(ZagAppLanguage.template("Step {0}. {1}", arguments: [String(describing: number), String(describing: text)]))
	}

	private func summaryRow(_ symbol: String, _ title: String, value: String, ready: Bool) -> some View {
		HStack(spacing: 14) {
			Image(systemName: symbol)
				.font(.system(size: 17, weight: .semibold))
				.foregroundStyle(tint)
				.frame(width: 24)
				.accessibilityHidden(true)
			Text(verbatim: ZagAppLanguage.localized(title)).font(.body.weight(.semibold))
			Spacer(minLength: 8)
			Text(verbatim: value)
				.font(.subheadline)
				.foregroundStyle(ready ? Color.primary : Color.secondary)
				.multilineTextAlignment(.trailing)
			Image(systemName: ready ? "checkmark.circle.fill" : "clock")
				.foregroundStyle(ready ? Color.green : Color.secondary)
				.accessibilityHidden(true)
		}
		.padding(.horizontal, 16)
		.padding(.vertical, 14)
		.accessibilityElement(children: .combine)
	}
}

/// The original Zag Store artwork, sized to the screen so small iPhones keep
/// room for the text, with a gentle entrance.
private struct ZagOnboardingArtwork: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	var compact = false
	@Environment(\.colorScheme) private var colorScheme
	@Environment(\.accessibilityReduceMotion) private var reduceMotion
	@Environment(\.verticalSizeClass) private var verticalSizeClass
	@State private var shown = false

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let size: CGFloat = verticalSizeClass == .compact || compact ? 76 : min(124, max(88, UIScreen.main.bounds.height * 0.14))
		Image(colorScheme == .dark ? "ZagOriginalDark" : "ZagOriginalLight")
			.resizable()
			.interpolation(.high)
			.aspectRatio(contentMode: .fit)
			.frame(width: size, height: size)
			// The original 288px dark PNG has a bright edge at the right.
			// Overscan by two source pixels per edge before the rounded mask.
			// Keep the frame, corner radius and entrance animation unchanged.
			.scaleEffect(colorScheme == .dark ? 288.0 / 284.0 : 1)
			.clipShape(RoundedRectangle(cornerRadius: size * 0.2237, style: .continuous))
			.shadow(color: .black.opacity(colorScheme == .dark ? 0.5 : 0.16), radius: 18, y: 8)
			.scaleEffect(shown || reduceMotion ? 1 : 0.86)
			.opacity(shown || reduceMotion ? 1 : 0)
			.onAppear {
				withAnimation(.spring(response: 0.6, dampingFraction: 0.78).delay(0.1)) { shown = true }
			}
			.accessibilityLabel(ZagAppLanguage.localized("Zag Store"))
	}
}

/// The step indicator: one capsule per step, the current one wider.
private struct ZagOnboardingProgressDots: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	let steps: [ZagOnboardingModel.Step]
	let current: ZagOnboardingModel.Step
	let tint: Color

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		HStack(spacing: 6) {
			ForEach(steps, id: \.self) { step in
				Capsule()
					.fill(step.rawValue <= current.rawValue ? tint : Color(uiColor: .tertiarySystemFill))
					.frame(width: step == current ? 22 : 7, height: 7)
			}
		}
		.animation(.easeInOut(duration: 0.25), value: current)
		.accessibilityElement()
		.accessibilityLabel(ZagAppLanguage.template("Step {0} of {1}", arguments: [String(describing: (steps.firstIndex(of: current) ?? 0) + 1), String(describing: steps.count)]))
	}
}
