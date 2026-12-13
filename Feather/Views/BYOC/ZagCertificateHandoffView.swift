#if ZAG_BYOC_HANDOFF
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Owns the one certificate handoff flow and whether its sheet is shown.
@MainActor
final class ZagCertificateHandoffCenter: ObservableObject {
	static let shared = ZagCertificateHandoffCenter()

	let flow = ZagCertificateHandoffFlow(vault: ZagKeychainHandoffVault()) { await ZagCertificateHandoffImport.run($0) }
	@Published var isPresented = false

	func open(_ link: ZagCertificateHandoff.Link) {
		isPresented = true
		Task { await flow.open(link) }
	}

	/// On launch and on every return to the foreground: show an unfinished
	/// transaction again (Zag Store may have been terminated while Safari was
	/// in front).
	func resumeIfPending() {
		guard flow.hasPendingTransaction else { return }
		isPresented = true
		Task { await flow.resume() }
	}
}

struct ZagCertificateHandoffPresenter: ViewModifier {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@ObservedObject private var center = ZagCertificateHandoffCenter.shared
	@Environment(\.scenePhase) private var scenePhase

	func body(content: Content) -> some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		content
			.sheet(isPresented: $center.isPresented) {
				ZagCertificateHandoffView(flow: center.flow)
					.environment(\.managedObjectContext, Storage.shared.context)
			}
			.onChange(of: scenePhase) { if $0 == .active { center.resumeIfPending() } }
			.onAppear { if scenePhase == .active { center.resumeIfPending() } }
	}
}

struct ZagCertificateHandoffView: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@ObservedObject var flow: ZagCertificateHandoffFlow
	@Environment(\.dismiss) private var dismiss
	@Environment(\.accessibilityReduceMotion) private var reduceMotion
	@Environment(\.scenePhase) private var scenePhase
	@AppStorage("Feather.userTintColor") private var tintHex = "#0090FF"
	@State private var showsManualImport = false
	@State private var usedCertificate = false
	@State private var manualImportSucceeded = false
	@State private var showsSafariReturn = false
	@State private var copyFeedback: UUID?
	@State private var contentHeight: CGFloat = 0
	/// Drives the code cells' entrance; set once per code.
	@State private var revealedCode: String?

	private var tint: Color { ZagWideGamutTint.color(hex: tintHex) }

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		NavigationStack {
			ScrollView {
				VStack(spacing: 22) {
					content
				}
				.tint(tint)
				.frame(maxWidth: 420)
				.padding(.horizontal, 24)
				.padding(.top, 8)
				.padding(.bottom, 20)
				.frame(maxWidth: .infinity)
				.zagMeasuredHeight($contentHeight)
				.animation(reduceMotion ? nil : .easeInOut(duration: 0.32), value: phaseKey)
			}
			.scrollBounceBehavior(.basedOnSize)
			.navigationTitle(ZagAppLanguage.localized("Signing Setup"))
			.navigationBarTitleDisplayMode(.inline)
			.zagSetupToolbar(toolbarAction)
		}
		.tint(.primary)
		.zagAdaptiveSheet(contentHeight: contentHeight)
		.presentationDragIndicator(isWaiting ? .hidden : .visible)
		.interactiveDismissDisabled(isWaiting)
		.zagSuppressesProfileBadge()
		// Reads once on every return, then every 2 s while Zag Store is in front; never in the background.
		.task(id: scenePhase) {
			guard scenePhase == .active else { return }
			while !Task.isCancelled, isWaiting {
				// Claim the transaction in an independent task so putting Safari
				// in front cannot cancel a redeem after the gateway has consumed it.
				await Task { await flow.resume() }.value
				try? await Task.sleep(nanoseconds: 2_000_000_000)
			}
		}
		.onChange(of: flow.phase) { _ in copyFeedback = nil }
		.task(id: copyFeedback) {
			guard let feedback = copyFeedback else { return }
			try? await Task.sleep(nanoseconds: 2_000_000_000)
			if !Task.isCancelled && copyFeedback == feedback {
				withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { copyFeedback = nil }
			}
		}
		.sheet(isPresented: $showsManualImport, onDismiss: {
			if manualImportSucceeded { dismiss() }
		}) {
			CertificatesAddView(onImported: { manualImportSucceeded = true })
		}
		.alert(ZagAppLanguage.localized("Return to Safari"), isPresented: $showsSafariReturn) {
			Button(ZagAppLanguage.localized("OK"), role: .cancel) {}
		} message: {
			Text(verbatim: ZagAppLanguage.localized("Switch back to Safari using the app switcher or the system back button. Keep the original tab open."))
		}
	}

	private var isWaiting: Bool {
		switch flow.phase {
		case .registering, .code, .finishing: true
		default: false
		}
	}

	private var toolbarAction: ZagSetupToolbarAction {
		if isWaiting {
			return .cancel(enabled: flow.phase != .finishing) { Task { await flow.cancel() } }
		}
		return .close { dismiss() }
	}

	/// One value per visible state, for the state cross-fade.
	private var phaseKey: String {
		switch flow.phase {
		case .idle, .registering: "connecting"
		case .code: "code"
		case .finishing: "finishing"
		case .done(.imported): "imported"
		case .done(.duplicate): "duplicate"
		case .done(.invalid), .failed: "failed"
		}
	}

	@ViewBuilder private var content: some View {
		switch flow.phase {
		case .idle, .registering:
			progress("Connecting to Safari…")
		case .code(let code):
			ZagSetupHeader(symbol: "lock.shield", title: "Verification Code",
						   message: "Enter this code in the Safari tab where you started setup.")
			Button { copyCode(code) } label: {
				verificationCode(code)
			}
			.buttonStyle(ZagCodePressStyle())
			.accessibilityHint(ZagAppLanguage.localized("Copies the six-digit code"))
			Button { copyCode(code) } label: {
				Label(copyFeedback == nil ? ZagAppLanguage.localized("Copy Code") : ZagAppLanguage.localized("Copied"),
					  systemImage: copyFeedback == nil ? "doc.on.doc" : "checkmark")
					.font(.body.weight(.semibold))
					.id(copyFeedback != nil)
					.transition(.opacity.combined(with: .scale(scale: 0.94)))
					.frame(maxWidth: .infinity, minHeight: 30)
			}
			.buttonStyle(.borderedProminent)
			.buttonBorderShape(.capsule)
			.controlSize(.large)
			returnToSafariButton
		case .finishing:
			progress("Configuring signing…")
		case .done(.imported(let selected, let profile)):
			if selected || usedCertificate {
				ZagSetupHeader(symbol: "checkmark.seal.fill", tone: .success, title: "Signing Configured",
							   message: "Your certificate is selected for signing.")
			} else {
				ZagSetupHeader(symbol: "checkmark.seal.fill", tone: .success, title: "Certificate Saved",
							   message: "Your current signing settings are unchanged.")
				Button {
					ZagCertificateHandoffImport.select(profile)
					withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.3)) { usedCertificate = true }
				} label: {
					Text(verbatim: ZagAppLanguage.localized("Use This Certificate")).font(.body.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 30)
				}
				.buttonStyle(.borderedProminent)
				.buttonBorderShape(.capsule)
				.controlSize(.large)
			}
			returnToSafariButton
		case .done(.duplicate):
			ZagSetupHeader(symbol: "checkmark.circle.fill", title: "Already Imported",
						   message: "This certificate is already in Zag Store. Nothing was changed.")
			returnToSafariButton
		case .done(.invalid(let message)), .failed(let message):
			ZagSetupHeader(symbol: "exclamationmark.triangle.fill", tone: .warning, title: "Setup Not Completed",
						   message: message)
			Button { showsManualImport = true } label: {
				Text(verbatim: ZagAppLanguage.localized("Import Manually")).font(.body.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 30)
			}
			.buttonStyle(.borderedProminent)
			.buttonBorderShape(.capsule)
			.controlSize(.large)
		}
	}

	private func progress(_ title: String) -> some View {
		VStack(spacing: 14) {
			ProgressView().controlSize(.large)
			Text(title).font(.callout).foregroundStyle(.secondary)
		}
		.frame(maxWidth: .infinity, minHeight: 140)
	}

	private func copyCode(_ code: String) {
		let digits = code.filter { $0.isASCII && $0.isNumber }
		let now = Date()
		guard digits.count == 6, flow.phase == .code(code),
			  let transactionExpiry = flow.verificationCodeExpiry, transactionExpiry > now else { return }
		UIPasteboard.general.setItems(
			[[UTType.utf8PlainText.identifier: digits]],
			options: [.localOnly: true, .expirationDate: min(transactionExpiry, now.addingTimeInterval(60))]
		)
		UINotificationFeedbackGenerator().notificationOccurred(.success)
		withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { copyFeedback = UUID() }
	}

	private var returnToSafariButton: some View {
		Button {
			showsSafariReturn = true
		} label: {
			Label(ZagAppLanguage.localized("Return to Safari"), systemImage: "safari")
				.font(.body.weight(.medium))
				.frame(maxWidth: .infinity, minHeight: 30)
		}
		.buttonStyle(.bordered)
		.buttonBorderShape(.capsule)
		.controlSize(.large)
	}

	private func verificationCode(_ code: String) -> some View {
		let digits = Array(code.filter { $0.isASCII && $0.isNumber })
		let copied = copyFeedback != nil
		return HStack(spacing: 10) {
			digitGroup(digits, range: 0..<3, copied: copied)
			Capsule()
				.fill(Color.secondary.opacity(0.35))
				.frame(width: 8, height: 3)
				.accessibilityHidden(true)
			digitGroup(digits, range: 3..<6, copied: copied)
		}
		.onAppear {
			guard revealedCode != code else { return }
			withAnimation(reduceMotion ? nil : .spring(response: 0.42, dampingFraction: 0.8)) { revealedCode = code }
		}
		.accessibilityElement(children: .ignore)
		.accessibilityLabel(ZagAppLanguage.template("Verification code: {0}", arguments: [digits.map(String.init).joined(separator: " ")]))
	}

	private func digitGroup(_ digits: [Character], range: Range<Int>, copied: Bool) -> some View {
		HStack(spacing: 6) {
			ForEach(range, id: \.self) { index in
				ZagCodeCell(digit: index < digits.count ? String(digits[index]) : "",
							highlighted: copied, tint: tint)
					.opacity(revealedCode == nil ? 0 : 1)
					.offset(y: revealedCode == nil ? 8 : 0)
					.animation(reduceMotion ? nil : .spring(response: 0.42, dampingFraction: 0.8)
						.delay(Double(index) * 0.035), value: revealedCode)
			}
		}
	}
}

/// One digit of the verification code: monospaced, on a quiet material cell
/// whose edge takes the theme tint when the code is copied.
private struct ZagCodeCell: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	let digit: String
	let highlighted: Bool
	let tint: Color
	@ScaledMetric(relativeTo: .title) private var height: CGFloat = 58

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		Text(digit)
			.font(.system(.title, design: .rounded).weight(.semibold).monospacedDigit())
			.lineLimit(1)
			.minimumScaleFactor(0.6)
			.frame(maxWidth: 48)
			.frame(height: min(height, 76))
			.frame(minWidth: 34)
			.background(.thinMaterial, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
			.overlay {
				RoundedRectangle(cornerRadius: 13, style: .continuous)
					.strokeBorder(highlighted ? tint : Color.primary.opacity(0.08), lineWidth: highlighted ? 1.5 : 1)
			}
			.animation(.easeInOut(duration: 0.2), value: highlighted)
	}
}

/// The code dims slightly while pressed, as a tappable surface.
private struct ZagCodePressStyle: ButtonStyle {
	func makeBody(configuration: Configuration) -> some View {
		configuration.label
			.scaleEffect(configuration.isPressed ? 0.98 : 1)
			.opacity(configuration.isPressed ? 0.8 : 1)
			.animation(.easeOut(duration: 0.12), value: configuration.isPressed)
	}
}
#endif
