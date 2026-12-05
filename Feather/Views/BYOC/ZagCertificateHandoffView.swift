#if ZAG_BYOC_HANDOFF
import SwiftUI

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
	@ObservedObject private var center = ZagCertificateHandoffCenter.shared
	@Environment(\.scenePhase) private var scenePhase

	func body(content: Content) -> some View {
		content
			.sheet(isPresented: $center.isPresented) {
				ZagCertificateHandoffView(flow: center.flow)
					.environment(\.managedObjectContext, Storage.shared.context)
			}
			.onChange(of: scenePhase) { if $0 == .active { center.resumeIfPending() } }
			.onAppear { center.resumeIfPending() }
	}
}

struct ZagCertificateHandoffView: View {
	@ObservedObject var flow: ZagCertificateHandoffFlow
	@Environment(\.dismiss) private var dismiss
	@Environment(\.scenePhase) private var scenePhase
	@State private var showsManualImport = false
	@State private var usedCertificate = false
	@State private var manualImportSucceeded = false

	var body: some View {
		NavigationView {
			VStack(spacing: 18) {
				content
				Spacer()
			}
			.padding(24)
			.navigationTitle("Signing Setup")
			.navigationBarTitleDisplayMode(.inline)
			.toolbar {
				ToolbarItem(placement: .cancellationAction) {
					Button(isWaiting ? "Cancel" : "Close") {
						if isWaiting { Task { await flow.cancel() } } else { dismiss() }
					}
				}
			}
		}
		.interactiveDismissDisabled(isWaiting)
		// Reads once on every return, then every 2 s while Zag Store is in front; never in the background.
		.task(id: scenePhase) {
			guard scenePhase == .active else { return }
			while !Task.isCancelled, isWaiting {
				await flow.resume()
				try? await Task.sleep(nanoseconds: 2_000_000_000)
			}
		}
		.sheet(isPresented: $showsManualImport, onDismiss: {
			if manualImportSucceeded { dismiss() }
		}) {
			CertificatesAddView(onImported: { manualImportSucceeded = true })
		}
	}

	private var isWaiting: Bool {
		switch flow.phase {
		case .registering, .code, .finishing: true
		default: false
		}
	}

	@ViewBuilder private var content: some View {
		switch flow.phase {
		case .idle, .registering:
			ProgressView("Connecting to Safari…")
		case .code(let code):
			Text("Return to Safari and enter this code").font(.headline).multilineTextAlignment(.center)
			Text(code).font(.system(size: 44, weight: .semibold, design: .monospaced)).accessibilityLabel(code.map(String.init).joined(separator: " "))
			Text("Enter it only on the Zag Store page in Safari where you chose your certificate. Then come back here.")
				.font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
		case .finishing:
			ProgressView("Configuring signing…")
		case .done(.imported(let selected, let profile)):
			Label("Signing configured", systemImage: "checkmark.seal.fill").font(.headline)
			if selected || usedCertificate {
				Text("Your certificate is imported and selected. Signing Method is set to Certificate.")
					.multilineTextAlignment(.center)
			} else {
				Text("Your certificate is imported. Your current certificate, signing method, Apple IDs and pairing are unchanged.")
					.multilineTextAlignment(.center)
				Button("Use This Certificate") {
					ZagCertificateHandoffImport.select(profile)
					usedCertificate = true
				}
				.buttonStyle(.borderedProminent)
			}
		case .done(.duplicate):
			Label("Already imported", systemImage: "checkmark.circle").font(.headline)
			Text("This certificate is already in Zag Store. Nothing was changed.").multilineTextAlignment(.center)
		case .done(.invalid(let message)), .failed(let message):
			Label("Setup not completed", systemImage: "exclamationmark.triangle").font(.headline)
			Text(message).multilineTextAlignment(.center)
			Button("Import Manually") { showsManualImport = true }.buttonStyle(.borderedProminent)
		}
	}
}
#endif
