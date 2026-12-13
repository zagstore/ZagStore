import SwiftUI

// Apple Accounts recovery screens, compiled in every build. Release builds
// show them only when `ZagAppleAccountsFeature.isEnabled` (off in this
// version); Debug builds reach them from the simulated Apple Accounts screen.

/// Settings → Apple Accounts → Stored Account Data, for Release builds: the
/// production directory, created when the screen opens.
struct ZagStoredAccountDataScreen: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	@StateObject private var model = ZagStoredAccountDataModel(source: ZagAppleAccountsFeature.makeDirectory())

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		ZagStoredAccountDataView(model: model) { EmptyView() }
	}
}

/// Zag Store's own Keychain items (and anisette state) that belong to no
/// account in the list. Shows which can be recovered by signing in again and
/// which can only be removed; removes only what the user confirms, after the
/// directory checks each item again. Never runs by itself.
struct ZagStoredAccountDataView<Extra: View>: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@ObservedObject var model: ZagStoredAccountDataModel
	@ViewBuilder var extra: () -> Extra

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let data = model.data
		let recoverable = data?.accounts.filter(\.isRecoverable) ?? []
		let unowned = data?.accounts.filter { !$0.isRecoverable } ?? []
		let scopes = data?.localStateScopes ?? []
		Form {
			if model.failed {
				Section {
					Label(ZagAppLanguage.localized("Stored account data could not be read. Nothing was removed."), systemImage: "exclamationmark.circle")
						.foregroundStyle(.orange)
				}
			} else if data?.isEmpty ?? true {
				Section {
					Text(verbatim: data == nil ? ZagAppLanguage.localized("Checking…") : ZagAppLanguage.localized("No stored data outside your accounts.")).foregroundStyle(.secondary)
				}
			}
			if !recoverable.isEmpty {
				Section {
					ForEach(recoverable, id: \.id) { account in
						item(account.maskedAppleID ?? "Apple Account", detail: "Sign in to this Apple Account again to recover its signing keys.") {
							model.prepareRemoval(accounts: [account], scopes: [])
						}
					}
				} header: {
					Text(verbatim: ZagAppLanguage.localized("Recoverable"))
				} footer: {
					Text(verbatim: ZagAppLanguage.localized("Signing in again restores these accounts with their keys, so their apps keep the same certificate."))
				}
			}
			if !unowned.isEmpty {
				Section {
					ForEach(unowned, id: \.id) { account in
						item("Unidentified account", detail: "No record says which Apple Account this was. It can only be removed.") {
							model.prepareRemoval(accounts: [account], scopes: [])
						}
					}
				} header: {
					Text(verbatim: ZagAppLanguage.localized("Not Recoverable"))
				}
			}
			if !scopes.isEmpty {
				Section {
					ForEach(scopes, id: \.self) { scope in
						item("Sign-in device data", detail: "Anisette state no account uses.") {
							model.prepareRemoval(accounts: [], scopes: [scope])
						}
					}
				} header: {
					Text(verbatim: ZagAppLanguage.localized("Anisette State"))
				}
			}
			if let data, !data.isEmpty {
				Section {
					Button(role: .destructive) {
						model.prepareRemoval(accounts: data.accounts, scopes: data.localStateScopes)
					} label: {
						Label(ZagAppLanguage.localized("Remove All Listed…"), systemImage: "trash").foregroundStyle(.red)
					}
					.accessibilityIdentifier("storedData.removeAll")
				}
			}
			if let result = model.result {
				Section { Text(result).font(.footnote).accessibilityIdentifier("storedData.result") }
			}
			Section {
				extra()
			} footer: {
				Text(verbatim: ZagAppLanguage.localized("Nothing here is removed automatically. Each item is checked again just before removal; one that changed is kept. Certificates are never revoked."))
			}
		}
		.navigationTitle(ZagAppLanguage.localized("Stored Account Data"))
		.navigationBarTitleDisplayMode(.inline)
		.zagWallpaperSurface()
		.task { await model.load() }
		.confirmationDialog(
			ZagAppLanguage.localized("Remove Stored Data?"),
			isPresented: Binding(get: { model.pendingRemoval != nil }, set: { if !$0 { model.cancelRemoval() } }),
			titleVisibility: .visible
		) {
			Button(ZagAppLanguage.localized("Remove"), role: .destructive) { Task { await model.confirmRemoval() } }
			Button(ZagAppLanguage.localized("Cancel"), role: .cancel) { model.cancelRemoval() }
		} message: {
			Text(verbatim: model.pendingRemoval?.accounts.contains(where: \.isRecoverable) == true
				 ? ZagAppLanguage.localized("A recoverable account's signing keys are deleted and cannot be recovered by signing in. Its certificates are not revoked.")
				 : ZagAppLanguage.localized("These items are deleted from this device. Certificates are not revoked."))
		}
	}

	private func item(_ title: String, detail: String, remove: @escaping () -> Void) -> some View {
		HStack {
			VStack(alignment: .leading, spacing: 2) {
				Text(title).font(.body.weight(.semibold))
				Text(detail).font(.caption).foregroundStyle(.secondary)
			}
			Spacer()
			Button(role: .destructive, action: remove) {
				Image(systemName: "trash")
			}
			.buttonStyle(.borderless)
			.accessibilityLabel(ZagAppLanguage.localized("Remove"))
		}
	}
}

/// A certificate request whose answer was lost and cannot be confirmed from
/// Apple's certificate list. Check Again only reads that list; Abandon gives
/// the request up after confirmation. Nothing is requested again, revoked or
/// retried in the background.
struct ZagCertificateRecoveryView: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	@ObservedObject var model: ZagCertificateRecoveryModel
	var teamName: String
	var onResolved: (() -> Void)? = nil
	@Environment(\.dismiss) private var dismiss

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		Form {
			Section {
				HStack(alignment: .top, spacing: 12) {
					Image(systemName: model.request == nil ? "checkmark.seal" : "questionmark.diamond")
						.font(.system(size: 28))
						.symbolRenderingMode(.hierarchical)
						.foregroundStyle(model.request == nil ? .green : .orange)
					VStack(alignment: .leading, spacing: 4) {
						Text(verbatim: model.request == nil ? ZagAppLanguage.localized("No Unresolved Request") : ZagAppLanguage.localized("Certificate Request Unresolved")).font(.headline)
						Text(verbatim: model.request == nil ? ZagAppLanguage.localized("Return to Sign App to continue.") : ZagAppLanguage.template("Zag Store could not confirm the result of a request for {0}. Apple may have issued a certificate. Check the inventory before requesting another.", arguments: [String(describing: teamName)]))
							.font(.subheadline)
							.foregroundStyle(.secondary)
							.fixedSize(horizontal: false, vertical: true)
					}
				}
				if let request = model.request {
					LabeledContent(ZagAppLanguage.localized("Sent")) { Text(request.startedAt, style: .date) }
					LabeledContent(ZagAppLanguage.localized("Attempts"), value: "\(request.attempts)")
				}
			}

			Section {
				if model.phase == .checking {
					HStack(spacing: 12) {
						ProgressView()
						Text(verbatim: ZagAppLanguage.localized("Checking Apple's certificate list…")).foregroundStyle(.secondary)
						Spacer()
						Button(ZagAppLanguage.localized("Cancel")) { model.cancelCheck() }
							.accessibilityIdentifier("certificateRecovery.cancelCheck")
					}
				} else {
					Button {
						Task { await model.checkAgain() }
					} label: {
						Label(ZagAppLanguage.localized("Check Again"), systemImage: "arrow.clockwise")
					}
					.disabled(model.request == nil || model.phase != .idle)
					.accessibilityIdentifier("certificateRecovery.checkAgain")
				}
				Button(role: .destructive) {
					model.requestAbandon()
				} label: {
					Label(ZagAppLanguage.localized("Abandon Request…"), systemImage: "xmark.bin").foregroundStyle(.red)
				}
				.disabled(model.request == nil || model.phase != .idle || ZagCertificateRecoveryModel.abandonDisabled)
				.accessibilityIdentifier("certificateRecovery.abandon")
			} footer: {
				Text(verbatim: ZagAppLanguage.localized("Check Again only reads the certificate list; it never requests a certificate. Zag Store never revokes a certificate and never retries this in the background."))
			}

			if let message = model.message {
				Section {
					Label(message, systemImage: model.isSettled ? "checkmark.circle" : "exclamationmark.circle")
						.foregroundStyle(model.isSettled ? Color.primary : Color.orange)
						.accessibilityIdentifier("certificateRecovery.result")
				} header: {
					Text(verbatim: ZagAppLanguage.localized("Result"))
				}
			}
		}
		.navigationTitle(ZagAppLanguage.localized("Certificate Request"))
		.navigationBarTitleDisplayMode(.inline)
		.zagWallpaperSurface()
		.task { await model.load() }
		.onChange(of: model.phase) { phase in
			guard phase == .idle, let onResolved else { return }
			switch model.outcome {
			case .recovered, .abandoned:
				dismiss()
				onResolved()
			default: break
			}
		}
		.confirmationDialog(
			ZagAppLanguage.localized("Abandon This Certificate Request?"),
			isPresented: Binding(get: { model.phase == .confirmingAbandon }, set: { if !$0 { model.cancelAbandon() } }),
			titleVisibility: .visible
		) {
			Button(ZagAppLanguage.localized("Abandon Request"), role: .destructive) { model.startAbandon() }
			Button(ZagAppLanguage.localized("Cancel"), role: .cancel) { model.cancelAbandon() }
		} message: {
			Text(verbatim: ZagAppLanguage.localized("Apple may already have issued a certificate for this request. If it did, that certificate keeps using one of the team's certificate slots until it expires or you revoke it. Zag Store will not revoke it. The next signing requests a new certificate."))
		}
	}
}
