//
//  LibraryAppIconView.swift
//  Zag Store
//
//  Created by samara on 11.04.2025.
//

import SwiftUI
import CoreData
import NimbleExtensions
import NimbleViews
import NukeUI
import AltSourceKit

// MARK: - View

struct LibraryCellView: View {
    @AppStorage("ZagStore.containersEnabled") private var containersEnabled = true

    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	@Environment(\.editMode) private var editMode
	// Repository state is observed only by the badge and menu label below,
	// so a refreshed repository no longer re-renders every Apps row.

	var app: AppInfoPresentable
	var isManagedInstalled: Bool = false
	var availableUpdate: UpdateManager.AvailableUpdate? = nil
	var isRemoving: Bool = false
	var showsSeparator: Bool = true
	var onDeleteApp: ((AppInfoPresentable) -> Void)? = nil
	var onRemoveManagedApp: ((AppInfoPresentable) -> Void)? = nil
	var onRepositoryBadgeTap: ((AltSource) -> Void)? = nil
	var onSignedForInstall: ((String) -> Void)? = nil
	var onInstallCompleted: ((AppInfoPresentable) async -> Bool)? = nil
	var onInstallFailedAfterSigning: ((String) -> Void)? = nil
	var runningInstallation: ZagRunningInstallation? = nil
	var runningHasUpdate = false
	var onRunningUpdate: (() -> Void)? = nil

	@State private var showingRunningDetails = false
	@State private var isDeleteConfirmationPresented = false
	@State private var confirmSeparateSigning = false
	@State private var choosingSigningMethod = false
	#if canImport(ZagAppleAuth) && ZAG_ZSIGN_STRICT
	/// Display only, from the background snapshot (it reloads on every
	/// inventory change); actions read the inventory file when tapped.
	private var _nativeEntry: ZagNativeAppInventory.Entry? {
		_presentation.row(for: app)?.native
	}
	#endif
	/// Row files read in the background (see ZagLibraryPresentation).
	@ObservedObject private var _presentation = ZagLibraryPresentation.shared

	private var _receiptExpiry: Date? {
		_presentation.row(for: app)?.receiptExpiry
	}

	/// A stored signed app's action and expiry depend on the snapshot; until
	/// the first one is ready its control is a placeholder.
	private var _awaitingPresentation: Bool {
		app is Signed && !_presentation.isLoaded
	}
	/// The authoritative per-job state; survives scrolling and app switches.
	@ObservedObject private var jobs = ZagInstallJobs.shared
	@ObservedObject private var updateTransaction = ZagUpdateTransactionManager.shared

	@Binding var selectedInfoAppPresenting: AnyApp?
	@Binding var selectedSigningAppPresenting: AnyApp?
	@Binding var selectedInstallAppPresenting: AnyApp?
	@Binding var selectedAppUUIDs: Set<String>

	private var _isNativeAccountApp: Bool {
		#if canImport(ZagAppleAuth) && ZAG_ZSIGN_STRICT
		return _nativeEntry != nil
		#else
		return false
		#endif
	}

	// MARK: - Install job

	private var _jobKey: String { "library:\(app.uuid ?? "")" }

	private var isSigningImmediately: Bool {
		get { jobs.job(_jobKey)?.stage == .signing }
		nonmutating set {
			if newValue {
				// Sign-only jobs end without installing, so they offer no cancel.
				let installs = OptionsManager.shared.options.post_installAppAfterSigned
				if !jobs.begin(_jobKey, stage: .signing, offersCancel: installs) { jobs.advance(_jobKey, to: .signing) }
			} else if jobs.job(_jobKey)?.stage == .signing {
				jobs.finish(_jobKey)
			}
		}
	}

	private var isInstallingImmediately: Bool {
		get {
			guard let stage = jobs.job(_jobKey)?.stage else { return false }
			return stage != .signing
		}
		nonmutating set {
			if newValue {
				if !jobs.begin(_jobKey, stage: .packaging) { jobs.advance(_jobKey, to: .packaging) }
			} else if let stage = jobs.job(_jobKey)?.stage, stage != .signing {
				jobs.finish(_jobKey)
			}
		}
	}

	private static func _isCancellation(_ error: Error) -> Bool {
		error is ZagInstallCancelled || (error as? ZagDeviceOperationError) == .cancelled
	}

	private var _jobCaption: String? {
		guard let job = jobs.job(_jobKey) else { return nil }
		if let caption = job.nativeCaption { return ZagAppLanguage.localized(caption) }
		switch job.stage {
		case .signing: return ZagAppLanguage.localized("Signing")
		case .installing: return ZagAppLanguage.localized("Installing")
		case .packaging: return ZagAppLanguage.localized("Preparing")
		case .connectingDevice: return ZagAppLanguage.localized("Connecting")
		default: return nil
		}
	}

	// MARK: - Selections

	private var _isSelected: Bool {
		guard let uuid = app.uuid else {
			return false
		}
		return selectedAppUUIDs.contains(uuid)
	}

	private func _toggleSelection() {
		guard let uuid = app.uuid else {
			return
		}

		if selectedAppUUIDs.contains(uuid) {
			selectedAppUUIDs.remove(uuid)
		} else {
			selectedAppUUIDs.insert(uuid)
		}
	}

	// MARK: - Body

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		let isEditing = editMode?.wrappedValue == .active

		HStack(spacing: 18) {
			if isEditing, runningInstallation == nil {
				Button {
					_toggleSelection()
				} label: {
					Image(
						systemName:
							_isSelected
							? "checkmark.circle.fill"
							: "circle"
					)
					.foregroundColor(
						_isSelected
							? .accentColor
							: .secondary
					)
					.font(.title2)
				}
				.buttonStyle(.borderless)
			}

			HStack(spacing: 10) {
				ZStack(alignment: .bottomLeading) {
					FRAppIconView(
						app: runningInstallation == nil ? app : nil,
						size: 62
					)

                    if runningInstallation != nil {
                        ZagRunningStoreSpectrumBorder()
                            .frame(width: 62, height: 62)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
					if runningInstallation == nil {
						ZagLibraryRepositoryBadge(bundleID: app.identifier, onTap: onRepositoryBadgeTap)
					}
				}

				NBTitleWithSubtitleView(
					title:
						app.name ??
						ZagAppLanguage.localized("Unknown"),
					subtitle: _desc,
					linelimit: 0
				)
			}

			Spacer(minLength: 6)

			if !isEditing {
				if isRemoving {
					ProgressView()
						.controlSize(.small)
						.accessibilityLabel(Text(verbatim: ZagAppLanguage.localized("Removing App")))
				} else if _awaitingPresentation {
					ProgressView()
						.controlSize(.small)
						.frame(width: ZagListLayout.actionWidth, height: ZagListLayout.actionHeight)
						.accessibilityLabel(ZagAppLanguage.localized("Loading"))
				} else {
					_buttonActions(for: app)
				}
			}
		}
		.frame(maxWidth: .infinity, minHeight: ZagListLayout.compactRowHeight, alignment: .leading)
		.overlay(alignment: .bottom) {
			if showsSeparator {
				Rectangle()
					.fill(Color(uiColor: .separator))
					.frame(height: ZagListLayout.separatorHeight)
			}
		}
		.listRowInsets(EdgeInsets(top: 0, leading: ZagListLayout.horizontalInset, bottom: 0, trailing: ZagListLayout.horizontalInset))
		.contentShape(Rectangle())
		.onTapGesture {
			if isEditing {
				if runningInstallation == nil { _toggleSelection() }
			} else {
				if runningInstallation != nil { showingRunningDetails = true }
				else { selectedInfoAppPresenting = AnyApp(base: app) }
			}
		}
		.sheet(isPresented: $showingRunningDetails) {
			if let runningInstallation { ZagRunningDetailsSheet(installation: runningInstallation) }
		}
		.swipeActions {
			if !isEditing, runningInstallation == nil {
				_swipeActions(for: app)
			}
		}
		.contextMenu {
			if !isEditing {
				_contextActions(for: app)

				if runningInstallation != nil {
					if ZagBatchCoordinator.shared.canRefreshRunning() {
						Button(ZagAppLanguage.localized("Refresh"), systemImage: "arrow.clockwise") {
							Task { await ZagBatchCoordinator.shared.refreshRunning() }
						}
					}
					if runningHasUpdate { Button(ZagAppLanguage.localized("Update"), systemImage: "arrow.down.circle") { onRunningUpdate?() } }
				} else {
					ZagLibraryRepositorySourceLabel(bundleID: app.identifier)
					Divider()
					_contextActionsExtra(for: app)
					Divider()
					_actions(for: app)
				}
			}
		}
		.alert(ZagAppLanguage.localized("Sign With a Different Apple ID?"), isPresented: $confirmSeparateSigning) {
			Button(ZagAppLanguage.localized("Choose Apple ID")) { _signSeparateCopy() }
			Button(ZagAppLanguage.localized("Cancel"), role: .cancel) {}
		} message: {
			Text(verbatim: ZagAppLanguage.localized("The new Apple ID signs a separate copy with different identifiers. The original stays installed. App data, App Groups and Keychain access may not carry over. iOS may require a free installation slot."))
		}
		.alert(ZagAppLanguage.localized("Delete Stored Copy?"), isPresented: $isDeleteConfirmationPresented) {
			Button(ZagAppLanguage.localized("Delete"), role: .destructive) {
				onDeleteApp?(app)
			}
			Button(ZagAppLanguage.localized("Cancel"), role: .cancel) {}
		} message: {
			Text(verbatim: ZagAppLanguage.template("Delete {0} from Zag Store? This removes Zag Store's stored copy, but does not uninstall the app from your {1}.", arguments: [app.name ?? ZagAppLanguage.localized("this app"), ZagDeviceWording.noun]))
		}

	}

	// MARK: - Description

	private var _desc: String {
		let version = app.version
		if let running = app as? ZagRunningApp, let version, let build = running.build {
			return "\(version) (\(build))"
		}

		let storedDate: Date?
		if let signed = app as? Signed {
			storedDate = signed.date
		} else if let imported = app as? Imported {
			storedDate = imported.date
		} else {
			storedDate = nil
		}

		guard let storedDate else {
			return version ?? ZagAppLanguage.localized("Unknown")
		}

		let dateText = ZagAppLanguage.rowDate(storedDate)

		if let version, !version.isEmpty {
			return "\(dateText) • \(version)"
		}
		return dateText
	}
}

// MARK: - Actions

extension LibraryCellView {
	@ViewBuilder
	private func _swipeActions(
		for app: AppInfoPresentable
	) -> some View {
		Button {
			isDeleteConfirmationPresented = true
		} label: {
			Label(ZagAppLanguage.localized("Delete"), systemImage: "trash")
		}
		.tint(.red)

		if isManagedInstalled {
			Button {
				onRemoveManagedApp?(app)
			} label: {
				Label(
					isRemoving ? ZagAppLanguage.localized("Removing…") : ZagAppLanguage.localized("Remove App"),
					systemImage: isRemoving ? "hourglass" : "minus.circle"
				)
			}
			.tint(.red)
			.disabled(isRemoving)
		}
	}

	@ViewBuilder
	private func _actions(
		for app: AppInfoPresentable
	) -> some View {
		Button(ZagAppLanguage.localized("Delete"),
			systemImage: "trash",
			role: .destructive
		) {
			isDeleteConfirmationPresented = true
		}

		if isManagedInstalled {
			Button(
				isRemoving ? ZagAppLanguage.localized("Removing…") : ZagAppLanguage.localized("Remove App"),
				systemImage: isRemoving ? "hourglass" : "minus.circle",
				role: .destructive
			) {
				onRemoveManagedApp?(app)
			}
			.disabled(isRemoving)
		}
	}

	@ViewBuilder
	private func _contextActions(
		for app: AppInfoPresentable
	) -> some View {
		Button(ZagAppLanguage.localized("Get Info"),
			systemImage: "info.circle"
		) {
			if runningInstallation != nil { showingRunningDetails = true }
			else { selectedInfoAppPresenting = AnyApp(base: app) }
		}
	}

	@ViewBuilder
	private func _contextActionsExtra(
		for app: AppInfoPresentable
	) -> some View {
		if _isNativeAccountApp {
			if isManagedInstalled, let id = app.identifier, _signedAction(update: nil) == .open {
				Button(ZagAppLanguage.localized("Open"), systemImage: "app.badge.checkmark") { UIApplication.openApp(with: id) }
			}
			if isManagedInstalled {
				Button(ZagAppLanguage.localized("Refresh"), systemImage: "arrow.clockwise") { _startNative() }
			} else if _hasPendingNativeInstall, _signedAction(update: nil) == .install {
				Button(ZagAppLanguage.localized("Install"), systemImage: "square.and.arrow.down") { _startNative(installSaved: true) }
			}
			if _hasPendingNativeInstall {
				Button(ZagAppLanguage.localized("Export IPA"), systemImage: "square.and.arrow.up") { _exportNativeIPA() }
			}
			Button(ZagAppLanguage.localized("Sign Separate Copy"), systemImage: "person.crop.circle.badge.plus") { confirmSeparateSigning = true }
		} else if app.isSigned {
			if isManagedInstalled, let id = app.identifier, _signedAction(update: nil) == .open {
				Button(ZagAppLanguage.localized("Open"),
					systemImage: "app.badge.checkmark"
				) {
					UIApplication.openApp(with: id)
				}
			} else if _signedAction(update: nil) == .install {
				Button(ZagAppLanguage.localized("Install"),
					systemImage: "square.and.arrow.down"
				) {
					_installImmediately(app)
				}
			}

			if isManagedInstalled, _signedAction(update: nil) == .open {
				Button(
					ZagAppLanguage.localized("Re-install"),
					systemImage: "square.and.arrow.down"
				) {
					_installImmediately(app)
				}
			}

			Button(ZagAppLanguage.localized("Re-sign"),
				systemImage: "signature"
			) {
				_signImmediately(app)
			}

			Button(ZagAppLanguage.localized("Export"),
				systemImage: "square.and.arrow.up"
			) {
				selectedInstallAppPresenting = AnyApp(
					base: app,
					archive: true
				)
			}
		} else {
			// Build 87: one native Install submenu. Each option keeps its own
			// path: Standard opens the existing install sheet (signing method
			// and consent there); the Container options keep their eligibility
			// gate and the Apple ID flow's own checks.
			Menu {
				Button(ZagAppLanguage.localized("Standard"), systemImage: "square.and.arrow.down") {
					selectedInstallAppPresenting = AnyApp(base: app)
				}
				Button { ZagContainerInstallAction.start(app) } label: {
					Label(ZagAppLanguage.localized("Container"), image: "zag.containers")
				}
				.disabled(!ZagContainerHandoff.containerActionsEnabled(preference: containersEnabled))
				#if canImport(ZagAppleAuth) && ZAG_ZSIGN_STRICT
				if ZagContainerHandoff.hasEmbeddedRuntime || Bundle.main.bundleIdentifier == ZagContainerDevelopment.store {
					if !ZagContainerHandoff.hasEmbeddedRuntime && app.identifier == ZagContainerDevelopment.host {
						Button { _setUpContainers() } label: {
							Label(ZagAppLanguage.localized("Set Up Containers with Apple ID"), image: "zag.containers")
						}
					} else {
						Button { ZagContainerInstallAction.start(app, appleID: true) } label: {
							Label(ZagAppLanguage.localized("Container with Apple ID"), image: "zag.containers")
						}
						.disabled(!ZagContainerHandoff.containerActionsEnabled(preference: containersEnabled))
					}
				}
				#endif
			} label: {
				Label(ZagAppLanguage.localized("Install"), systemImage: "square.and.arrow.down")
			}
		}
		Button(ZagAppLanguage.localized("Customise"), systemImage: "slider.horizontal.3") { selectedSigningAppPresenting = AnyApp(base: app) }
	}

	// MARK: - App Store Style Action

	@ViewBuilder
	private func _buttonActions(
		for app: AppInfoPresentable
	) -> some View {
		if app.isSigned {
			let status = runningInstallation
			let certificate = status == nil && !_isNativeAccountApp ? Storage.shared.getCertificate(from: app) : nil
			let update = isManagedInstalled ? availableUpdate : nil
			let certRevoked = certificate?.revoked == true
			let expiry = status != nil ? status?.expiry :
				(_isNativeAccountApp ? _nativeProfileExpiry : (_receiptExpiry ?? certificate?.expiration))
			let managePill = status != nil && _runningMode == nil && _runningTitleKey == "Manage"
			ZStack {
				// One control: Install contracts into the progress circle and
				// expands back into Install, Update or Open.
				ZagInstallControl(
					mode: status == nil ? _signedControlMode(update: update) : _runningControlMode,
                    tint: managePill ? .white : nil,
                    fill: managePill ? .clear : nil,
					action: {
						if status == nil { _signedControlTap(update: update) }
						else if jobs.job(_jobKey) == nil {
							if runningHasUpdate { onRunningUpdate?() }
							else if ZagBatchCoordinator.shared.canRefreshRunning() {
								Task { await ZagBatchCoordinator.shared.refreshRunning() }
							} else { showingRunningDetails = true }
						}
					},
					cancelAction: _canCancelFromControl ? _requestCancel : nil
				)
                .background {
                    if managePill, let pill = _runningControlMode.pill {
                        Capsule()
                            .fill(LinearGradient.zagManage)
                            .frame(width: ZagInstallControlMeasure.pillWidth(pill), height: ZagInstallControlLayout.pillHeight)
                            .allowsHitTesting(false)
                    }
                }

				if let caption = status == nil ? _signedCaption(update: update) : _jobCaption {
					_progressCaption(caption)
				} else if certRevoked {
					Text(verbatim: ZagAppLanguage.localized("Revoked"))
						.font(
							.system(
								size: 10,
								weight: .regular
							)
						)
						.foregroundStyle(Color.red)
						.lineLimit(1)
						.offset(y: 24)
				} else if let expiry {
					_expiryCaption(expiry, appleID: status.map { $0.method == .personal } ?? _isNativeAccountApp,
						showIdentity: status?.method != .unknown)
				}
			}
			.frame(width: ZagListLayout.actionWidth, height: ZagListLayout.compactRowHeight, alignment: .center)
			} else {
				ZStack {
					// One control: Sign contracts into the circle while signing
					// and installing, and expands back.
					ZagInstallControl(
						mode: _runningMode ?? .pill(ZagInstallPill(title: ZagAppLanguage.localized("Sign"), accessibilityLabel: ZagAppLanguage.appAction("Sign", name: app.name ?? ZagAppLanguage.localized("app")))),
						action: { _signImmediately(app) },
						cancelAction: _canCancelFromControl ? _requestCancel : nil
					)

					if let caption = _jobCaption { _progressCaption(caption) }
				}
				.frame(width: ZagListLayout.actionWidth, height: ZagListLayout.actionHeight)
			}
	}

	private var _hasPendingNativeInstall: Bool {
		#if canImport(ZagAppleAuth) && ZAG_ZSIGN_STRICT
		return _nativeEntry?.pendingInstall != nil
		#else
		return false
		#endif
	}

	private var _nativeProfileExpiry: Date? {
		#if canImport(ZagAppleAuth) && ZAG_ZSIGN_STRICT
		return _nativeEntry?.installation.record.expiresAt
		#else
		return nil
		#endif
	}

	private var _runningTitleKey: String {
		runningHasUpdate ? "Update" : ZagBatchCoordinator.shared.canRefreshRunning() ? "Refresh" : "Manage"
	}
	private var _runningControlMode: ZagInstallControlMode {
		let key = _runningTitleKey
		return _runningMode ?? .pill(.init(title: ZagAppLanguage.localized(key), accessibilityLabel: ZagAppLanguage.appAction(key, name: "Zag Store")))
	}

	private var _runningMode: ZagInstallControlMode? {
		guard let job = jobs.job(_jobKey) else { return nil }
		return job.nativeCaption != nil && job.progress > 0 ? .progress(job.progress, .none) : .spinner(.none)
	}

	private func _progressCaption(_ caption: String) -> some View {
		Text(caption).font(.system(size: 9, weight: .medium))
			.foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.82).frame(width: ZagListLayout.actionWidth, height: 11).offset(y: 26)
	}

	private func _expiryCaption(_ expiry: Date, appleID: Bool, showIdentity: Bool = true) -> some View {
		let now = Date()
		let info = expiry.zagExpirationInfo(from: now)
		let color: Color
		if appleID {
			switch ZagAppleIDProfileValidity(expiresAt: expiry, now: now) {
			case .valid: color = .green
			case .soon: color = .orange
			case .urgent, .expired: color = .red
			}
		} else { color = info.color }
		return HStack(alignment: .firstTextBaseline, spacing: 2) {
			Group {
				if showIdentity {
					if appleID { ZagAppleIDMark() }
					else { Image(systemName: "shield").accessibilityHidden(true) }
				}
			}
			.alignmentGuide(.firstTextBaseline) { $0[.firstTextBaseline] + 0.75 }
			Text(info.formatted)
		}
		.font(.system(size: 8, weight: .regular))
		.foregroundStyle(color)
		.lineLimit(1)
		.offset(y: 26)
		.accessibilityElement(children: .ignore)
		.accessibilityLabel(Text(verbatim: showIdentity ? ZagAppLanguage.template("{0}, {1}", arguments: [String(describing: appleID ? ZagAppLanguage.localized("Apple ID") : ZagAppLanguage.localized("Certificate")), String(describing: info.formatted)]) : info.formatted))
	}

	private func _exportNativeIPA() {
		#if canImport(ZagAppleAuth) && ZAG_ZSIGN_STRICT
		Task { @MainActor in
			do {
				let url = try await ZagNativeAppInventory.prepareIPAExport(app)
				let directory = url.deletingLastPathComponent()
				guard let presenter = UIApplication.topViewController() else {
					try? FileManager.default.removeItem(at: directory)
					return
				}
				let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
				controller.completionWithItemsHandler = { _, _, _, _ in
					try? FileManager.default.removeItem(at: directory)
				}
				controller.popoverPresentationController?.sourceView = presenter.view
				controller.popoverPresentationController?.sourceRect = CGRect(
					x: presenter.view.bounds.midX, y: presenter.view.bounds.midY, width: 1, height: 1)
				presenter.present(controller, animated: true)
			} catch {
				UIAlertController.showAlertWithOk(title: ZagAppLanguage.localized("Export Failed"), message: error.localizedDescription)
			}
		}
		#endif
	}

	private func _signSeparateCopy() {
		#if canImport(ZagAppleAuth) && ZAG_ZSIGN_STRICT
		guard let entry = ZagNativeAppInventory.entry(app), let owner = entry.installation.record.owner,
			  jobs.begin(_jobKey, stage: .signing) else { return }
		Task { @MainActor in
			defer { jobs.finish(_jobKey) }
			do {
				let account = try await ZagAppleIDSigningSelection.resolve(exclude: owner.scope.accountID)
				_ = try await ZagNativeAccountInstall.signSeparateCopy(entry, using: account, job: _jobKey)
			} catch is ZagInstallCancelled {
			} catch { ZagNativeAccountInstall.showInlineFailure(error) }
		}
		#endif
	}

	#if canImport(ZagAppleAuth) && ZAG_ZSIGN_STRICT
	private func _setUpContainers() {
		guard jobs.begin(_jobKey, stage: .signing) else { return }
		Task { @MainActor in
			defer { jobs.finish(_jobKey) }
			do {
				let existing = ZagNativeAppInventory.entry(bundleIdentifier: ZagContainerDevelopment.host)
				let account = try await ZagAppleIDSigningSelection.resolve(required: existing?.installation.record.owner?.scope.accountID)
				let scope = ZagSigningScope(accountID: account, teamID: ZagContainerDevelopment.team)
				_ = try await ZagNativeAccountInstall.runInline(app, job: _jobKey,
					options: .init(installAfterSigning: true, deleteImportAfterSigning: false),
					requiredInstalledIdentifier: ZagContainerDevelopment.host, requiredScope: scope)
				ZagContainerHandoff.knownHost = nil
				try? ZagRPPairingCore.shared.refreshInstalledApps()
			} catch is ZagInstallCancelled {
			} catch { ZagNativeAccountInstall.showInlineFailure(error) }
		}
	}
	#endif

	private func _startNative(installSaved: Bool = false) {
		#if canImport(ZagAppleAuth) && ZAG_ZSIGN_STRICT
		guard jobs.begin(_jobKey, stage: installSaved ? .packaging : .signing) else { return }
		Task { @MainActor in
			defer { withAnimation(.easeInOut(duration: 0.25)) { jobs.finish(_jobKey) } }
			do {
				if installSaved, let entry = ZagNativeAppInventory.entry(app) {
					try await ZagNativeAccountInstall.installSaved(entry: entry, job: _jobKey)
				} else {
					let options = OptionsManager.shared.appleIDSigningDefaults
					let result = try await ZagNativeAccountInstall.runInline(app, job: _jobKey, options: options, renew: _isNativeAccountApp)
					if !app.isSigned, options.deleteImportAfterSigning, !jobs.isCancelRequested(_jobKey) {
						Storage.shared.deleteApp(for: app)
					}
					if case .verified = result { try? ZagRPPairingCore.shared.refreshInstalledApps() }
				}
			} catch is ZagInstallCancelled {
			} catch {
				ZagNativeAccountInstall.showInlineFailure(error, fallback: installSaved ? .installation : _isNativeAccountApp ? .refresh : .signing,
					retry: { _startNative(installSaved: installSaved) }) { selectedSigningAppPresenting = AnyApp(base: app) }
			}
		}
		#else
		UIAlertController.showAlertWithOk(title: "Apple Account", message: "Apple Account signing is unavailable in this build.")
		#endif
	}

	// MARK: - Install control

	private func _signedAction(update: UpdateManager.AvailableUpdate?) -> ZagAppRowAction {
		let certificate = Storage.shared.getCertificate(from: app)
		let expiry = _isNativeAccountApp ? _nativeProfileExpiry : (_receiptExpiry ?? certificate?.expiration)
		// An imported signed archive may predate certificate metadata; preserve
		// the existing explicit Install path when its validity is unknown.
		let launchable = certificate?.revoked != true && expiry.map { $0 > Date() } != false
		return ZagAppRowAction.resolve(installed: isManagedInstalled && app.identifier != nil,
			hasUpdate: update != nil, signed: app.isSigned, launchable: launchable, canRefresh: app.isSigned)
	}

	private func _signedControlMode(update: UpdateManager.AvailableUpdate?) -> ZagInstallControlMode {
		if let running = _runningMode { return running }
		if let update {
			let stage = updateTransaction.stage(for: update)
			if let job = jobs.job(ZagUpdateTransactionManager.jobID(update)), job.nativeCaption != nil, job.progress > 0 {
				return .progress(job.progress, .none)
			}
			if let stage, !isFailedUpdateStage(stage) { return .spinner(.none) }
		}
		let action = _signedAction(update: update)
		let title = action == .sign && ZagTrollStorePreference.enabled && ZagCertificateSelection.preference == .trollStore ? "Install" : action.rawValue
		return .pill(ZagInstallPill(title: ZagAppLanguage.localized(title), accessibilityLabel: ZagAppLanguage.appAction(title, name: app.name ?? ZagAppLanguage.localized("app"))))
	}

	private func _signedControlTap(update: UpdateManager.AvailableUpdate?) {
		switch _signedAction(update: update) {
		case .update: if let update { _startInstalledUpdate(update) }
		case .open: if let id = app.identifier { UIApplication.openApp(with: id) }
		case .install:
			if _isNativeAccountApp { _startNative(installSaved: _hasPendingNativeInstall) }
			else { _installImmediately(app) }
		case .refresh:
			if _isNativeAccountApp { _startNative() }
			else { selectedSigningAppPresenting = AnyApp(base: app) }
		case .sign: _signImmediately(app)
		}
	}

	private func _signedCaption(update: UpdateManager.AvailableUpdate?) -> String? {
		if let caption = _jobCaption { return caption }
		if let update {
			if let caption = jobs.job(ZagUpdateTransactionManager.jobID(update))?.nativeCaption { return ZagAppLanguage.localized(caption) }
			let caption = updateStageCaption(updateTransaction.stage(for: update))
			return caption.isEmpty ? nil : caption
		}
		return nil
	}
	private var _canCancelFromControl: Bool {
		guard let job = jobs.job(_jobKey) else { return false }
		return job.offersCancel && job.stage.allowsCancel && !job.cancelRequested
	}

	private func _requestCancel() {
		UIImpactFeedbackGenerator(style: .medium).impactOccurred()
		let response = jobs.requestCancel(_jobKey)
		ZagLogger.shared.info("Library Install", "Cancel requested: \(app.name ?? "app") | \(response)")
	}

	private func isFailedUpdateStage(_ stage: ZagUpdateTransactionManager.Stage) -> Bool {
		if case .failed = stage { return true }
		return false
	}

	private func updateStageCaption(_ stage: ZagUpdateTransactionManager.Stage?) -> String {
		switch stage {
		case .downloading: return ZagAppLanguage.localized("Downloading")
		case .importing, .signing, .readyToInstall: return ZagAppLanguage.localized("Preparing")
		case .installing: return ZagAppLanguage.localized("Installing")
		default: return ""
		}
	}

	private func _startInstalledUpdate(_ update: UpdateManager.AvailableUpdate) {
		UIImpactFeedbackGenerator(style: .light).impactOccurred()
		updateTransaction.prepare(update) { result in
			switch result {
			case .success(let signedUUID):
				Task { @MainActor in
					do {
						guard try await updateTransaction.installPreparedUpdate(signedUUID: signedUUID) else { return }
						try? ZagRPPairingCore.shared.refreshInstalledApps()
					} catch {
						updateTransaction.failInstallation(update: update, error: error)
						#if canImport(ZagAppleAuth) && ZAG_ZSIGN_STRICT
						ZagNativeAccountInstall.showInlineFailure(error, fallback: .installation)
						#else
						UIAlertController.showAlertWithOk(title: ZagAppLanguage.localized("Installation Failed"), message: error.localizedDescription)
						#endif
					}
				}
			case .failure(let error):
				#if canImport(ZagAppleAuth) && ZAG_ZSIGN_STRICT
				if !(error is ZagInstallCancelled) { ZagNativeAccountInstall.showInlineFailure(error) }
				#else
				UIAlertController.showAlertWithOk(title: ZagAppLanguage.localized("Update Failed"), message: error.localizedDescription)
				#endif
			}
		}
	}

	private func _installImmediately(
		_ app: AppInfoPresentable,
		importedAfterSigning: AppInfoPresentable? = nil
	) {
		// In a Sign -> Install transaction the signing stage has already
		// switched this row into its Installing... state.
		if importedAfterSigning == nil {
			guard !isInstallingImmediately else { return }

			withAnimation(.easeInOut(duration: 0.25)) {
				isInstallingImmediately = true
			}
		}

		UIImpactFeedbackGenerator(style: .light).impactOccurred()

		let key = _jobKey
		Task { @MainActor in
			do {
				let archiveHandler = ArchiveHandler(app: app)
				try await archiveHandler.move()
				let packageURL = try await archiveHandler.archive()

				defer {
					try? FileManager.default.removeItem(
						at: packageURL.deletingLastPathComponent()
					)
				}
				// Safe point: packaging finished.
				try jobs.checkpoint(key)
				jobs.advance(key, to: .connectingDevice)

				// Zag VPN connects for the installer and the device services are checked first.
				let coordinator = ZagDeviceOperationCoordinator.shared
				try await coordinator.install(jobID: app.uuid ?? UUID().uuidString, bundleID: app.identifier, cancelRequested: { jobs.isCancelRequested(key) }) {
					// Last safe point; after this the installer must finish.
					try jobs.beginInstalling(key)
					try await withCheckedThrowingContinuation {
						(continuation: CheckedContinuation<Void, Error>) in

						do {
							try ZagRPPairingCore.shared.installGate4IPA(
								at: packageURL,
								deviceIP: ZagDeviceLink.peerAddress,
								retryTransientFailures: true,
								completion: { result in
									continuation.resume(with: result)
								}
							)
						} catch {
							continuation.resume(throwing: error)
						}
					}
				}

				// iOS's installer reported the app installed: that is the
				// outcome, even if the device's app list can't be read after.
				ZagAppOperationRecorder.recordApp(.installed, app,
					method: (app as? Signed)?.certificate != nil ? .certificate : nil)

				let confirmed = await onInstallCompleted?(app) ?? false

				if confirmed {
					try? await Task.sleep(nanoseconds: 550_000_000)

					withAnimation(.easeInOut(duration: 0.35)) {
						isInstallingImmediately = false

						if let importedAfterSigning {
							Storage.shared.deleteApp(for: importedAfterSigning)
						}
					}
				} else {
					withAnimation(.easeInOut(duration: 0.25)) {
						isInstallingImmediately = false
					}

					if let importedAfterSigning {
						Storage.shared.deleteApp(for: importedAfterSigning)
					}
				}
			} catch where Self._isCancellation(error) {
				// Cancelled before installation: keep the Signed record and,
				// in a Sign -> Install transaction, the Imported record too.
				withAnimation(.easeInOut(duration: 0.25)) {
					isInstallingImmediately = false
				}
				if importedAfterSigning != nil, let signedUUID = app.uuid {
					onInstallFailedAfterSigning?(signedUUID)
				}
				ZagLogger.shared.info("Library Install", "Cancelled before installation: \(app.name ?? "app")")
			} catch {
				withAnimation(.easeInOut(duration: 0.25)) {
					isInstallingImmediately = false
				}

				ZagAppOperationRecorder.recordApp(.failed, app,
					method: (app as? Signed)?.certificate != nil ? .certificate : nil, failure: error,
					phase: String("Installation"))

				// Signing succeeded but installation did not. Remove the
				// Imported staging row and leave the Signed result available
				// so installation can be retried from Signed.
				if let importedAfterSigning {
					if let signedUUID = app.uuid {
						onInstallFailedAfterSigning?(signedUUID)
					}
					Storage.shared.deleteApp(for: importedAfterSigning)
				}

				#if canImport(ZagAppleAuth) && ZAG_ZSIGN_STRICT
				ZagNativeAccountInstall.showInlineFailure(error, fallback: .installation)
				#else
				UIAlertController.showAlertWithOk(
					title: ZagAppLanguage.localized("Installation Failed"),
					message: error.localizedDescription,
					isCancel: true
				)
				#endif
			}
		}
	}

	private func _signImmediately(_ app: AppInfoPresentable) {
		guard !jobs.isActive(_jobKey), !choosingSigningMethod else { return }
		choosingSigningMethod = true
		Task { @MainActor in
			defer { choosingSigningMethod = false }
			guard let method = await ZagCertificateSelection.chooseMethod() else { return }
			if method == .trollStore {
				guard jobs.begin(_jobKey, stage: .packaging) else { return }
				defer { jobs.finish(_jobKey) }
				do {
					let installed = isManagedInstalled || app.identifier.map { ZagRPPairingCore.shared.isInstalled(bundleID: $0) } == true
					try await ZagTrollStoreImportedInstall.present(app, knownInstalled: installed) { try jobs.checkpoint(_jobKey) }
				} catch is ZagInstallCancelled {
				} catch {
					UIAlertController.showAlertWithOk(title: "TrollStore", message: error.localizedDescription, isCancel: true)
				}
				return
			}
			if method == .freeAppleAccount { _startNative(); return }
			guard let certificate = ZagCertificateSelection.activeCertificate() else {
				UIAlertController.showAlertWithOk(title: ZagAppLanguage.localized("No Certificate"),
					message: "Select an imported certificate in Settings.", isCancel: true)
				return
			}
			withAnimation(.easeInOut(duration: 0.25)) { isSigningImmediately = true }

			var options = OptionsManager.shared.options

			if
				options.ppqProtection,
				let identifier = app.identifier,
				certificate.ppQCheck
			{
				options.appIdentifier = "\(identifier).\(options.ppqString)"
			}
			if
				let identifier = app.identifier,
				let mappedIdentifier = options.identifiers[identifier]
			{
				options.appIdentifier = mappedIdentifier
			}
			if
				let name = app.name,
				let mappedName = options.displayNames[name]
			{
				options.appName = mappedName
			}

			UIImpactFeedbackGenerator(style: .light).impactOccurred()

			var signedUUID: String?

			FR.signPackageFile(
				app,
				using: options,
				icon: nil,
				certificate: certificate,
				signedUUID: { signedUUID = $0 }
			) { error in
				if let error {
					withAnimation(.easeInOut(duration: 0.25)) {
						isSigningImmediately = false
					}

					UIAlertController.showAlertWithOk(
						title: ZagAppLanguage.localized("Error"),
						message: error.localizedDescription,
						isCancel: true
					)
					return
				}

				if options.post_installAppAfterSigned {
					guard
						let signedUUID,
						let signed = _signedApp(uuid: signedUUID)
					else {
						withAnimation(.easeInOut(duration: 0.25)) {
							isSigningImmediately = false
						}

						UIAlertController.showAlertWithOk(
							title: ZagAppLanguage.localized("Installation Failed"),
							message: ZagAppLanguage.localized("Signing completed, but Zag Store could not locate the signed app."),
							isCancel: true
						)
						return
					}

					// Safe point: signing committed the Signed record. A cancel
					// keeps it and the Imported record, and installs nothing.
					if jobs.isCancelRequested(_jobKey) {
						withAnimation(.easeInOut(duration: 0.25)) {
							isSigningImmediately = false
						}
						ZagLogger.shared.info("Library Install", "Cancelled after signing: \(app.name ?? "app")")
						return
					}

					onSignedForInstall?(signedUUID)

					// Keep the Imported row in place. Only its operational
					// state changes from Signing... to Installing...
					withAnimation(.easeInOut(duration: 0.25)) {
						isSigningImmediately = false
						isInstallingImmediately = true
					}

					_installImmediately(
						signed,
						importedAfterSigning: app.isSigned ? nil : app
					)
				} else {
					withAnimation(.easeInOut(duration: 0.25)) {
						isSigningImmediately = false
					}

					if options.post_deleteAppAfterSigned && !app.isSigned {
						Storage.shared.deleteApp(for: app)
					}
				}
			}
		}
	}

	private func _signedApp(uuid: String) -> Signed? {
		let request = NSFetchRequest<Signed>(entityName: "Signed")
		request.fetchLimit = 1
		request.predicate = NSPredicate(format: "uuid == %@", uuid)
		return try? Storage.shared.context.fetch(request).first
	}

}

// MARK: - Repository Origin

/// Resolves the repository an installed app came from, using provenance
/// recorded by repository reconciliation. It never rescans every app in every
/// repository, so its cost does not grow with the catalogue.
enum ZagLibraryRepositoryOrigin {
	static func resolve(
		bundleID: String?,
		in sources: [AltSource: ASRepository]
	) -> (AltSource, ASRepository)? {
		guard let bundleID, !bundleID.isEmpty else { return nil }
		let origins = UserDefaults.standard.dictionary(
			forKey: "zagStore.repositoryOrigins"
		) as? [String: String]
		guard let origin = origins?[bundleID] else { return nil }
		return sources.first(where: { storedSource, repository in
			storedSource.sourceURL?.absoluteString == origin ||
			repository.id == origin ||
			repository.website?.absoluteString == origin ||
			repository.name == origin
		})
	}

	static func iconURL(
		bundleID: String?,
		origin: (AltSource, ASRepository)?
	) -> URL? {
		if let iconURL = origin?.1.currentIconURL {
			return iconURL
		}
		guard let bundleID, !bundleID.isEmpty else { return nil }
		let icons = UserDefaults.standard.dictionary(
			forKey: "zagStore.repositoryOriginIcons"
		) as? [String: String]
		guard let value = icons?[bundleID] else { return nil }
		return URL(string: value)
	}
}

/// The circular repository logo on the bottom-right of a 62 pt app icon, in
/// a `ZStack(alignment: .bottomLeading)`. Shared by Apps and Activity.
struct ZagRepositoryIconBadge: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	let url: URL
	/// The icon the badge sits on. At the Apps page's 62 pt the badge is
	/// 20 pt at (46, 4); other sizes keep those proportions.
	var iconSize: CGFloat = 62

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		let scale = iconSize / 62
		LazyImage(url: url) { state in
			if let image = state.image {
				image
					.appIconStyle(
						size: 20 * scale,
						isCircle: true,
						background: Color(
							uiColor: .secondarySystemBackground
						)
					)
					.offset(x: 46 * scale, y: 4 * scale)
			}
		}
	}
}

/// The small repository badge on an Apps row. It observes repository state
/// itself, so a repository refresh re-renders only this badge.
private struct ZagLibraryRepositoryBadge: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	let bundleID: String?
	let onTap: ((AltSource) -> Void)?
	@ObservedObject private var sourcesViewModel = SourcesViewModel.shared

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		let origin = ZagLibraryRepositoryOrigin.resolve(
			bundleID: bundleID,
			in: sourcesViewModel.sources
		)
		if let repositoryIconURL = ZagLibraryRepositoryOrigin.iconURL(
			bundleID: bundleID,
			origin: origin
		) {
			Button {
				guard let source = origin?.0 else { return }
				UIImpactFeedbackGenerator(style: .light).impactOccurred()
				onTap?(source)
			} label: {
				ZagRepositoryIconBadge(url: repositoryIconURL)
			}
			.buttonStyle(.plain)
			.accessibilityLabel(
				Text(verbatim: ZagAppLanguage.template("{0} repository", arguments: [String(describing: origin?.1.name ?? ZagAppLanguage.localized("Repository"))]))
			)
			.accessibilityHint(
				Text(verbatim: ZagAppLanguage.localized("Opens this app's source repository"))
			)
			.accessibilityAddTraits(.isButton)
		}
	}
}

/// The "Source:" item in an Apps row's context menu.
private struct ZagLibraryRepositorySourceLabel: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	let bundleID: String?
	@ObservedObject private var sourcesViewModel = SourcesViewModel.shared

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		if let repositoryName = ZagLibraryRepositoryOrigin.resolve(
			bundleID: bundleID,
			in: sourcesViewModel.sources
		)?.1.name {
			Label(
				ZagAppLanguage.template("Source: {0}", arguments: [String(describing: repositoryName)]),
				systemImage: "shippingbox"
			)
			.disabled(true)

			Divider()
		}
	}
}


private struct ZagRunningDetailsSheet: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	@ObservedObject var installation: ZagRunningInstallation
	@Environment(\.dismiss) private var dismiss
	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		NavigationStack {
			List {
				Section {
					HStack(spacing: 12) {
						FRAppIconView(app: nil, size: 62)
						VStack(alignment: .leading) {
							Text(verbatim: ZagAppLanguage.localized("Zag Store")).font(.headline)
							Text("\(installation.runningApp.version ?? ZagAppLanguage.localized("Unknown")) (\(installation.runningApp.build ?? ZagAppLanguage.localized("Unknown")))").foregroundStyle(.secondary)
						}
					}
					LabeledContent(ZagAppLanguage.localized("Signing Method"), value: ZagAppLanguage.localized(installation.method == .imported ? "Certificate" : installation.method.rawValue))
					if let pair = installation.importedCertificate,
					   let name = pair.nickname ?? Storage.shared.getProvisionFileDecoded(for: pair)?.Name {
						LabeledContent(ZagAppLanguage.localized("Certificate"), value: name)
					}
					if let expiry = installation.expiry {
						LabeledContent(ZagAppLanguage.localized("Expiration"), value: expiry.formatted(date: .abbreviated, time: .omitted))
						LabeledContent(ZagAppLanguage.localized("Validity")) { Text(expiry.zagExpirationInfo(from: Date()).formatted).foregroundStyle(expiry.zagExpirationInfo(from: Date()).color) }
					}
				}
				if let recovery = installation.recovery {
					Section { Text(recovery).foregroundStyle(.secondary)
						Button(ZagAppLanguage.localized("Verify Installation")) { Task { await installation.inspect(verifyPersonal: true, retry: true) } }.disabled(installation.inspecting)
					}
				}
				if ZagBatchCoordinator.shared.canRefreshRunning() {
					Section { Button(ZagAppLanguage.localized("Refresh")) { Task { await ZagBatchCoordinator.shared.refreshRunning() } } }
				}
			}
			.navigationTitle(ZagAppLanguage.localized("Zag Store"))
			.navigationBarTitleDisplayMode(.inline)
			.toolbar { ToolbarItem(placement: .confirmationAction) { Button { dismiss() } label: { Image(systemName: "xmark") }.accessibilityLabel(ZagAppLanguage.localized("Close")) } }
		}
	}
}


private struct ZagRunningStoreSpectrumBorder: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

    @Environment(\.zagTranslationRevision)
    private var zagRuntimeTranslationRevision
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var rotating = false
    private let spectrum: [Color] = [
        Color(red: 0.00, green: 0.86, blue: 1.00),
        Color(red: 0.05, green: 0.37, blue: 1.00),
        Color(red: 0.42, green: 0.18, blue: 1.00),
        Color(red: 0.95, green: 0.16, blue: 0.89),
        Color(red: 0.00, green: 0.86, blue: 1.00)
    ]
    var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

        let _ = zagRuntimeTranslationRevision
        RoundedRectangle(cornerRadius: 62 * 0.2677, style: .continuous)
            .strokeBorder(AngularGradient(colors: spectrum, center: .center,
                                           angle: .degrees(rotating ? 360 : 0)), lineWidth: 0.75)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.linear(duration: 5).repeatForever(autoreverses: false)) { rotating = true }
            }
    }
}
