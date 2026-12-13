//
//  SigningOptionsView.swift
//  Feather
//
//  Created by samara on 15.04.2025.
//

import SwiftUI
import NimbleViews

// MARK: - View
struct ConfigurationView: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	@StateObject private var _optionsManager = OptionsManager.shared
	@State var isRandomAlertPresenting = false
	@State var randomString = ""
	@AppStorage(ZagAppleIDMaintenancePolicy.automaticKey) private var automaticRefresh = false
	@AppStorage(ZagAppleIDMaintenancePolicy.notificationsKey) private var expirationNotifications = false
	@AppStorage(ZagAppleIDMaintenancePolicy.lastSuccessKey) private var lastAutomaticRefresh = 0.0
	@AppStorage(ZagTrollStorePreference.key) private var trollStoreEnabled = false
	@AppStorage(ZagSigningPreference.key) private var signingPreference = ZagCertificateSelection.preference
	@State private var notificationPermissionDenied = false
	@AppStorage("Feather.userTintColor") private var themeColorHex = "#0090FF"
	
	// MARK: Body
	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		List {
			if ZagSigningMethodAvailability.freeAccountEnabled {
				Section {
					Toggle(ZagAppLanguage.localized("Delete Imported App After Signing"), isOn: $_optionsManager.appleIDOptions.deleteImportAfterSigning)
					Toggle(ZagAppLanguage.localized("Automatic Refresh"), isOn: $automaticRefresh)
						.onChange(of: automaticRefresh) { _ in ZagBackgroundUpdateRefresh.shared.applySchedulingPreference() }
					Toggle(ZagAppLanguage.localized("Expiration Notifications"), isOn: $expirationNotifications)
						.onChange(of: expirationNotifications) { enabled in
							Task {
								if enabled {
									let allowed = await ZagAppleIDExpirationNotifications.shared.enable()
									guard expirationNotifications else { return }
									notificationPermissionDenied = !allowed
									if !allowed { expirationNotifications = false }
								}
								ZagAppleIDExpirationNotifications.shared.reconcile()
							}
						}
				} header: {
					ZagSigningMethodLabel(title: ZagSigningMethod.freeAppleAccount.title, appleID: true)
				} footer: {
					Text(verbatim: ZagAppLanguage.localized("Automatic Refresh starts when 48 hours or less remain. iOS decides when background work can run."))
					if lastAutomaticRefresh > 0 {
						Text(verbatim: ZagAppLanguage.template("Last automatic refresh: {0}", arguments: [ZagAppLanguage.argument(Date(timeIntervalSince1970: lastAutomaticRefresh).formatted())]))
					}
					if notificationPermissionDenied {
						Text(verbatim: ZagAppLanguage.localized("Allow notifications for Zag Store in iOS Settings to receive expiration reminders."))
					}
				}
			}
			Section {
				ZagDeferredNavigationLink(scope: Self.self, destination: ConfigurationDictView(
					title: ZagAppLanguage.localized("Display Names"),
					dataDict: $_optionsManager.options.displayNames
				)
				) {
					Label(ZagAppLanguage.localized("Display Names"), systemImage: "character.cursor.ibeam")
				}
				ZagDeferredNavigationLink(scope: Self.self, destination: ConfigurationDictView(
					title: ZagAppLanguage.localized("Identifiers"),
					dataDict: $_optionsManager.options.identifiers
				)
				) {
					Label(ZagAppLanguage.localized("Identifiers"), systemImage: "person.text.rectangle")
				}
				Menu {
					_randomMenuItem()
				} label: {
					Label(ZagAppLanguage.localized("PPQ String"), systemImage: "character.textbox")
						.foregroundStyle(.primary)
				}
			} header: {
				Text(verbatim: ZagAppLanguage.localized("Certificate"))
			} footer: {
				Text(verbatim: ZagAppLanguage.localized("This allows you to set rules for automatically replacing the Bundle ID/Display Name when signing an app."))
			}
			#if os(iOS) && !targetEnvironment(macCatalyst)
			Section {
				Toggle(ZagAppLanguage.localized("Enable TrollStore"), isOn: $trollStoreEnabled)
					.onChange(of: trollStoreEnabled) { enabled in
						if !enabled && signingPreference == .trollStore { signingPreference = .askEveryTime }
					}
				NavigationLink {
					ZagTrollStoreLocalInstallView()
				} label: {
					Label(ZagAppLanguage.localized("Install App Archive"), systemImage: "arrow.down.app")
				}
			} header: {
				Text(verbatim: ZagAppLanguage.localized("TrollStore"))
			} footer: {
				Text(verbatim: ZagAppLanguage.localized("For TrollStore and TrollStore Lite. Complete installation in TrollStore; Zag Store can’t confirm whether it finished."))
			}
			#endif
			SigningOptionsView(options: $_optionsManager.options)
		}
		.tint(Color(hex: themeColorHex))
		.zagDeferredDestinations(for: Self.self)
		.navigationTitle(ZagAppLanguage.localized("Signing Options"))
		.alert(_optionsManager.options.ppqString, isPresented: $isRandomAlertPresenting) {
			_randomMenuAlert()
		}
		.onChange(of: _optionsManager.options) { _ in
			_optionsManager.saveOptions()
		}
	}
}

// MARK: - Extension: View
extension ConfigurationView {
	@ViewBuilder
	private func _randomMenuItem() -> some View {
		Section(_optionsManager.options.ppqString) {
			Button(ZagAppLanguage.localized("Change")) {
				isRandomAlertPresenting = true
			}
			Button(ZagAppLanguage.localized("Copy")) {
				UIPasteboard.general.string = _optionsManager.options.ppqString
			}
		}
	}
	
	@ViewBuilder
	private func _randomMenuAlert() -> some View {
		TextField(ZagAppLanguage.localized("String"), text: $randomString)
		Button(ZagAppLanguage.localized("Save")) {
			if !randomString.isEmpty {
				_optionsManager.options.ppqString = randomString
			}
		}
		
		Button(ZagAppLanguage.localized("Cancel"), role: .cancel) {}
	}
}
