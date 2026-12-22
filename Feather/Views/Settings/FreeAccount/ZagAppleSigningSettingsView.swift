#if canImport(SwiftUI)
import SwiftUI
import UIKit
import Contacts
import ContactsUI
import PhotosUI
import ImageIO

struct ZagAppleSigningSettingsView: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	@AppStorage("Feather.userTintColor") private var themeColorHex = "#0090FF"
	@Environment(\.dynamicTypeSize) private var dynamicTypeSize
	@ObservedObject private var pairing = ZagRPPairingCore.shared
	@State private var catalog = ZagNativeAppleIDCatalog()
	@State private var failure: String?
	#if canImport(ZagAppleAuth) && ZAG_ZSIGN_STRICT
	@State private var confirmingRunningEnrollment = false
	#endif
	#if canImport(ZagAppleAuth) && ZAG_ZSIGN_STRICT
	@State private var deviceCount: Int?
	@State private var checkingDevice = false
	@State private var deviceCheckedAt: Date?
	@State private var deviceCheckFailed = false
	@ObservedObject private var runningInstallation = ZagRunningInstallation.shared
	#endif

	private var tint: Color { Color(hex: themeColorHex) }
	private var activeAccount: ZagNativeAppleID? { catalog.accounts.first { $0.id == catalog.activeID } }

	// Shows only what is held on this device: the Apple ID catalog, each
	// session's local validity, the pairing record and the cached capacity.
	// Opening the page makes no Apple request.
	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		ScrollView {
			VStack(alignment: .leading, spacing: ZagListLayout.sectionSpacing) {
				if ZagAppleAuthMachine.isLinked {
					activeHero
					accountsSection
					#if canImport(ZagAppleAuth) && ZAG_ZSIGN_STRICT
					capacitySection
					installationSection
					#endif
					deviceSection
				} else {
					ZagActivityGroup {
						Label(ZagAppLanguage.localized("Apple ID signing requires an iPhone build with the native engine."), systemImage: "info.circle")
							.padding(16)
					}
				}
			}
			.padding(.horizontal, ZagListLayout.horizontalInset)
			.padding(.top, 10)
			.frame(maxWidth: .infinity)
		}
		.zagDockClearance()
		.zagWallpaperSurface()
		.zagDeferredDestinations(for: Self.self)
		.navigationTitle(ZagAppLanguage.localized("Apple IDs"))
		.navigationBarTitleDisplayMode(.inline)
		.tint(tint)
		.onAppear { reload() }
		.modifier(ZagContactPhotoMatching(accounts: catalog.accounts))
		#if canImport(ZagAppleAuth) && ZAG_ZSIGN_STRICT
		.task {
			if let cached = ZagAppleIDCapacity.cachedDevice {
				deviceCount = cached.count
				deviceCheckedAt = cached.checkedAt == .distantPast ? nil : cached.checkedAt
			}
			await refreshDevice(force: false)
		}
		.task { await runningInstallation.inspect(verifyPersonal: true) }
		.onReceive(ZagNativeAppInventory.changes) { _ in
			ZagAppleIDCapacity.invalidateDevice()
			deviceCheckFailed = true
			Task { await refreshDevice(force: false) }
		}
		#endif
		.onReceive(NotificationCenter.default.publisher(for: .zagSigningStateDidChange)) { _ in reload() }
		.alert(ZagAppLanguage.localized("Apple ID"), isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
			Button(ZagAppLanguage.localized("OK"), role: .cancel) {}
		} message: { Text(failure ?? "") }
		#if canImport(ZagAppleAuth) && ZAG_ZSIGN_STRICT
		.confirmationDialog("Set Up This Install for Apple ID Signing?", isPresented: $confirmingRunningEnrollment,
			titleVisibility: .visible) {
			if let accountID = catalog.activeID {
				Button("Re-sign and Update Zag Runtime Lab") { enrollRunningInstallation(accountID: accountID) }
			}
			Button(ZagAppLanguage.localized("Cancel"), role: .cancel) {}
		} message: {
			Text(ZagRunningIdentityEnrollment.explanation)
		}
		#endif
	}

	// MARK: Active Apple ID

	private var activeHero: some View {
		let active = activeAccount
		let connected = active.map { ZagNativeAppleIDs.shared.connectedToken($0.id) != nil } ?? false
		return VStack(spacing: 8) {
			ZagAppleIDAvatar(account: active, connected: connected, active: true, hero: true)
			Text(verbatim: active?.label ?? ZagAppLanguage.localized("No active account"))
				.font(.title2.weight(.semibold))
				.multilineTextAlignment(.center)
			if let active {
				ZagAppleIDStatus(account: active, connected: connected, active: true)
					.font(.subheadline)
			} else if !catalog.accounts.isEmpty {
				Text(verbatim: ZagAppLanguage.localized("Choose which Apple ID signs new apps.")).font(.subheadline).foregroundStyle(.secondary)
			}
			let layout = dynamicTypeSize >= .xxLarge
				? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
			layout {
				stat(catalog.accounts.count, "Apple IDs", "person.2.fill", .blue)
				stat(catalog.accounts.filter { ZagNativeAppleIDs.shared.connectedToken($0.id) != nil }.count,
					 "Signed In", "checkmark.seal.fill", .green)
				stat(Set(catalog.accounts.flatMap { $0.teams.map(\.identifier) }).count, "Teams", "building.2.fill", .purple)
			}
			.padding(.top, 6)
		}
		.frame(maxWidth: .infinity)
	}

	private func stat(_ value: Int, _ title: String, _ symbol: String, _ color: Color) -> some View {
		// Match ZagActivityStatTile's glyph and count, on the same line.
		let layout = dynamicTypeSize >= .xxLarge
			? AnyLayout(HStackLayout(spacing: 12)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
		return layout {
			HStack(alignment: .center, spacing: 8) {
				Image(systemName: symbol)
					.font(.system(size: 12, weight: .bold))
					.foregroundStyle(.white)
					.frame(width: 26, height: 26)
					.background(color.gradient, in: Circle())
					.overlay { Circle().strokeBorder(.white.opacity(0.35), lineWidth: 0.75) }
					.shadow(color: color.opacity(0.35), radius: 4, y: 2)
					.accessibilityHidden(true)
				Text(value.formatted())
					.font(.system(size: 30, weight: .bold, design: .rounded))
					.monospacedDigit()
					.foregroundStyle(value == 0 ? Color.secondary : Color.primary)
					.lineLimit(1)
					.minimumScaleFactor(0.6)
					.modifier(ZagNumericTextTransition(value: value))
			}
			Text(verbatim: ZagAppLanguage.localized(title)).font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
				.lineLimit(1).minimumScaleFactor(0.75)
		}
		.padding(.horizontal, 12)
		.padding(.vertical, 11)
		.frame(maxWidth: .infinity, alignment: .leading)
		.background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))
		.background(color.opacity(0.09), in: RoundedRectangle(cornerRadius: 16))
		.accessibilityElement(children: .ignore)
		.accessibilityLabel(ZagAppLanguage.localized(title))
		.accessibilityValue(String(value))
	}

	// MARK: Accounts

	private var accountsSection: some View {
		VStack(alignment: .leading, spacing: 8) {
			ZagSectionHeading(title: ZagAppLanguage.localized("Remembered IDs"))
			ZagActivityGroup {
				ForEach(Array(catalog.accounts.enumerated()), id: \.element.id) { index, account in
					if index > 0 { ZagActivityDivider(leading: 66) }
					ZagDeferredNavigationLink(scope: Self.self) {
						ZagAppleIDAccountDetail(account: account)
							.onDisappear { reload() }
					} label: {
						ZagAppleIDAccountLabel(account: account, isActive: account.id == catalog.activeID)
							.foregroundStyle(.primary)
							.padding(.horizontal, 16)
							.padding(.vertical, 10)
							.frame(maxWidth: .infinity, alignment: .leading)
							.contentShape(Rectangle())
					}
					.buttonStyle(ZagActivityRowButtonStyle())
				}
			}
			ZagDeferredNavigationLink(scope: Self.self) {
				ZagAppleIDAuthenticationView(account: nil).onDisappear { reload() }
			} label: {
				Label(ZagAppLanguage.localized("Add Apple ID"), systemImage: "plus")
					.font(.headline)
					.frame(maxWidth: .infinity, minHeight: 44)
			}
			.buttonStyle(.borderedProminent)
			.buttonBorderShape(.capsule)
			.padding(.top, 6)
		}
	}

	// MARK: Device

	private var deviceSection: some View {
		VStack(alignment: .leading, spacing: 8) {
			ZagSectionHeading(title: ZagAppLanguage.localized("Device"))
			ZagActivityGroup {
				HStack(spacing: 12) {
					Image(systemName: pairing.hasSavedPairing ? "checkmark.circle.fill" : "iphone")
						.foregroundStyle(pairing.hasSavedPairing ? .green : .secondary)
					Text(verbatim: pairing.hasSavedPairing ? ZagAppLanguage.localized("Installation pairing saved") : ZagAppLanguage.localized("Set up installation pairing"))
					Spacer()
				}
				.padding(16)
			}
		}
	}

	#if canImport(ZagAppleAuth) && ZAG_ZSIGN_STRICT
	private var capacitySection: some View {
		VStack(alignment: .leading, spacing: 8) {
			ZagSectionHeading(title: ZagAppLanguage.localized("Device Capacity"))
			ZagActivityGroup {
				VStack(alignment: .leading, spacing: 12) {
					HStack(alignment: .firstTextBaseline) {
						Text(verbatim: deviceCount.map { ZagAppLanguage.template("At least {0}", arguments: [String(describing: $0)]) } ?? ZagAppLanguage.localized("Unknown"))
							.font(.system(.title2, design: .rounded).weight(.semibold))
						Text(verbatim: ZagAppLanguage.localized("of 3 free-signed apps")).foregroundStyle(.secondary)
						Spacer()
						if checkingDevice { ProgressView().controlSize(.small) }
					}
					HStack(spacing: 5) {
						ForEach(0..<3, id: \.self) { index in
							Capsule().fill(index < (deviceCount ?? 0) ? tint : Color.secondary.opacity(0.2)).frame(height: 8)
						}
					}
					.accessibilityLabel(deviceCount.map { ZagAppLanguage.template("At least {0} verified free-signed apps", arguments: [String(describing: $0)]) } ?? ZagAppLanguage.localized("Unknown"))
					if let count = deviceCount {
						Text(verbatim: ZagAppLanguage.template("Possible available slots: up to {0}", arguments: [String(describing: max(0, 3 - count))])).font(.subheadline)
					}
					HStack {
						if let deviceCheckedAt {
							(Text(verbatim: ZagAppLanguage.localized("Checked ")) + Text(deviceCheckedAt, style: .relative) + Text(verbatim: ZagAppLanguage.localized(" ago")))
								.font(.footnote).foregroundStyle(.secondary)
						}
						Spacer()
						Button(checkingDevice ? ZagAppLanguage.localized("Checking") : ZagAppLanguage.localized("Refresh")) { Task { await refreshDevice(force: true) } }
							.buttonStyle(.bordered)
							.buttonBorderShape(.capsule)
							.disabled(checkingDevice || runningInstallation.inspecting || !pairing.hasSavedPairing)
					}
					if deviceCheckFailed {
						Text(verbatim: ZagAppLanguage.localized("Could not refresh device capacity. Previous results may be stale."))
							.font(.footnote).foregroundStyle(.secondary)
					}
				}
				.padding(16)
			}
			Text(verbatim: ZagAppLanguage.localized("The count is a verified minimum, not a complete device inventory. The standard limit is three; iOS determines actual installation eligibility."))
				.font(.footnote)
				.foregroundStyle(.secondary)
				.padding(.horizontal, 4)
		}
	}

	private var installationSection: some View {
		VStack(alignment: .leading, spacing: 8) {
			ZagSectionHeading(title: ZagAppLanguage.localized("Zag Store Installation"))
			ZagActivityGroup {
				if Bundle.main.bundleIdentifier?.hasPrefix("app.zagstore.ios.") == true {
					ZagDeferredNavigationLink(scope: Self.self) { ZagIdentityHandoffView() } label: {
						row("Receive Desktop Signing Identity", value: nil, chevron: true)
					}
					.buttonStyle(ZagActivityRowButtonStyle())
					ZagActivityDivider(leading: 16)
				}
				row("Signing Method", value: runningInstallation.method.rawValue)
				ZagActivityDivider(leading: 16)
				HStack(spacing: 12) {
					if let expiry = runningInstallation.expiry {
						ZagCalendarTile(date: expiry, now: Date(), width: 40)
					}
					VStack(alignment: .leading, spacing: 2) {
						Text(verbatim: ZagAppLanguage.localized("Expiration"))
						if let expiry = runningInstallation.expiry {
							let info = expiry.zagExpirationInfo(from: Date())
							Text(expiry.formatted(date: .long, time: .omitted)).font(.subheadline)
							Text(info.formatted).font(.footnote).foregroundStyle(info.color)
						} else {
							Text(verbatim: ZagAppLanguage.localized("Unknown")).font(.footnote).foregroundStyle(.secondary)
						}
					}
					Spacer()
				}
				.padding(.horizontal, 16)
				.padding(.vertical, 12)
				if let pair = runningInstallation.importedCertificate,
				   let name = pair.nickname ?? Storage.shared.getProvisionFileDecoded(for: pair)?.Name {
					ZagActivityDivider(leading: 16)
					row("Certificate", value: name)
				}
				if ZagBatchCoordinator.shared.canRefreshRunning() {
					ZagActivityDivider(leading: 16)
					row("Profile renewal", value: "Available")
				}
				if let recovery = runningInstallation.recovery {
					ZagActivityDivider(leading: 16)
					VStack(alignment: .leading, spacing: 8) {
						Text(recovery).font(.footnote).foregroundStyle(.secondary)
						Button(ZagAppLanguage.localized("Retry Verification")) {
							Task { await runningInstallation.inspect(verifyPersonal: true, retry: true) }
						}
						.buttonStyle(.bordered)
						.buttonBorderShape(.capsule)
						.disabled(runningInstallation.inspecting)
					}
					.padding(16)
				}
				// Always visible on an integrated install without a verified
				// receipt: an unmet prerequisite is stated, never hidden.
				if runningInstallation.offersNativeIdentityEnrollment {
					let blocker = runningInstallation.enrollmentBlocker(accountID: catalog.activeID)
					ZagActivityDivider(leading: 16)
					VStack(alignment: .leading, spacing: 8) {
						Text("Containers Signing").font(.subheadline.weight(.semibold))
						Text(blocker ?? "Ready. This install needs its own signing identity before Install in Container can sign guests.")
							.font(.footnote).foregroundStyle(.secondary)
						Button("Set Up Apple ID Signing for This Install") {
							confirmingRunningEnrollment = true
						}
						.buttonStyle(.borderedProminent)
						.buttonBorderShape(.capsule)
						.disabled(blocker != nil || runningInstallation.inspecting)
					}
					.padding(16)
				}
			}
		}
	}

	private func row(_ title: String, value: String?, chevron: Bool = false) -> some View {
		HStack {
			Text(title).foregroundStyle(.primary)
			Spacer(minLength: 8)
			if let value { Text(value).foregroundStyle(.secondary).multilineTextAlignment(.trailing) }
			if chevron { Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary) }
		}
		.padding(.horizontal, 16)
		.padding(.vertical, 12)
		.contentShape(Rectangle())
	}
	#endif

	#if canImport(ZagAppleAuth) && ZAG_ZSIGN_STRICT
	private func refreshDevice(force: Bool) async {
		guard !checkingDevice, pairing.hasSavedPairing else { return }
		checkingDevice = true
		defer { checkingDevice = false }
		do {
			deviceCount = try await ZagAppleIDCapacity.synchronizeDevice(force: force)
			deviceCheckedAt = ZagAppleIDCapacity.cachedDevice?.checkedAt
			deviceCheckFailed = false
		} catch { deviceCheckFailed = true }
	}

	private func enrollRunningInstallation(accountID: UUID) {
		ZagRunningIdentityEnrollment.run(accountID: accountID)
	}
	#endif

	private func reload() {
		do {
			let next = try ZagNativeAppleIDs.shared.catalog()
			if catalog != next { catalog = next }
		} catch {
			failure = error.localizedDescription
		}
	}
}


/// Shared across the Apple IDs list, detail page and signing-account chooser.
private enum ZagAutomaticContactPhoto {
	static let preference = "ZagStore.automaticContactPhotos"
	@MainActor private static var accessRequest: Task<Bool, Never>?
	@MainActor static func ensureAccess() async -> Bool {
		if canRead() { return true }
		guard CNContactStore.authorizationStatus(for: .contacts) == .notDetermined else { return false }
		if let accessRequest { return await accessRequest.value }
		let request = Task {
			_ = try? await CNContactStore().requestAccess(for: .contacts)
			return canRead()
		}
		accessRequest = request
		let granted = await request.value
		accessRequest = nil
		return granted
	}
	static func canRead() -> Bool {
		let status = CNContactStore.authorizationStatus(for: .contacts)
		if status == .authorized { return true }
		if #available(iOS 18.0, *), status == .limited { return true }
		return false
	}
	static func lookup(_ email: String) async -> Data? {
		guard !email.isEmpty, email.contains("@"), email.utf8.count <= 320, canRead() else { return nil }
		return await Task.detached(priority: .utility) { () -> Data? in
			guard canRead() else { return nil }
			let keys = [CNContactEmailAddressesKey, CNContactThumbnailImageDataKey] as [CNKeyDescriptor]
			let predicate = CNContact.predicateForContacts(matchingEmailAddress: email)
			guard let contacts = try? CNContactStore().unifiedContacts(matching: predicate, keysToFetch: keys) else { return nil }
			let match = ZagNativeAppleID.uniqueContact(for: email, among: contacts) {
				$0.emailAddresses.map { $0.value as String }
			}
			guard let bytes = match?.thumbnailImageData,
				  !bytes.isEmpty, bytes.count <= 2 * 1024 * 1024 else { return nil }
			return bytes
		}.value
	}
}

private struct ZagContactPhotoMatching: ViewModifier {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	let accounts: [ZagNativeAppleID]
	@Environment(\.scenePhase) private var scenePhase
	@AppStorage(ZagAutomaticContactPhoto.preference) private var automatic = true

	// A thumbnail write publishes a catalog change. Restart only for changes
	// to identity, authentication, foreground access or the matching preference.
	// Reauthentication of an existing account must also restart the lookup.
	@MainActor private var lookupID: [String] {
		[automatic.description, (scenePhase == .active).description] +
			accounts.map { account in
				let connected = ZagNativeAppleIDs.shared.connectedToken(account.id) != nil
				return account.id.uuidString + ":" + (account.contactEmail ?? "") + ":" + connected.description
			}
	}

	func body(content: Content) -> some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		content.task(id: lookupID) {
			guard automatic, scenePhase == .active,
				  ZagAppleAuthMachine.isLinked else { return }

			let eligible = accounts.filter {
				$0.avatarJPEG == nil &&
				$0.suppressAutomaticAvatar != true &&
				$0.contactEmail != nil &&
				ZagNativeAppleIDs.shared.connectedToken($0.id) != nil
			}

			guard !eligible.isEmpty,
				  await ZagAutomaticContactPhoto.ensureAccess(),
				  !Task.isCancelled,
				  automatic else { return }

			for account in eligible {
				guard !Task.isCancelled else { return }
				guard let email = account.contactEmail, ZagNativeAppleIDs.shared.connectedToken(account.id) != nil,
					  let bytes = await ZagAutomaticContactPhoto.lookup(email),
					  !Task.isCancelled, automatic, ZagAutomaticContactPhoto.canRead(),
					  let jpeg = ZagAppleIDAvatarEncoding.jpeg(bytes) else { continue }
				_ = try? ZagNativeAppleIDs.shared.saveAutomaticAvatar(jpeg, for: account.id, email: email)
			}
		}
	}
}

private struct ZagAppleIDAvatar: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	let account: ZagNativeAppleID?
	let connected: Bool
	let active: Bool
	var hero = false
	@AppStorage("Feather.userTintColor") private var themeColorHex = "#0090FF"
	@Environment(\.accessibilityReduceMotion) private var reduceMotion

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		let size: CGFloat = hero ? 76 : 38
		ZStack {
			if let data = account?.avatarJPEG, let image = UIImage(data: data) {
				Image(uiImage: image).resizable().scaledToFill()
					.id(data).transition(.opacity)
			} else if hero {
				let tint = Color(hex: themeColorHex)
				Circle().fill(LinearGradient(colors: [tint.opacity(0.35), tint.opacity(0.08)],
											 startPoint: .topLeading, endPoint: .bottomTrailing))
				Text(account.map { String($0.label.prefix(1)).uppercased() } ?? "?")
					.font(.system(size: 32, weight: .bold, design: .rounded)).foregroundStyle(tint)
			} else {
				Image(systemName: "person.crop.circle.fill").resizable().scaledToFit()
					.foregroundStyle(connected ? Color.green : Color.secondary)
			}
		}
		.frame(width: size, height: size)
		.clipShape(Circle())
		.animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: account?.avatarJPEG)
		.overlay(alignment: .bottomTrailing) {
			if account != nil {
				Circle().fill(connected ? (active ? Color.green : Color(uiColor: .lightGray)) : Color.orange)
					.frame(width: hero ? 18 : 12, height: hero ? 18 : 12)
					.overlay { Circle().strokeBorder(Color(uiColor: .secondarySystemGroupedBackground), lineWidth: 2) }
			}
		}
		.accessibilityHidden(true)
	}
}

private enum ZagAppleIDAvatarEncoding {
	static func jpeg(_ data: Data) -> Data? {
		guard !data.isEmpty, data.count <= 20 * 1024 * 1024,
			  let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
		for pixels in [144, 112, 80] {
			let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
				kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: pixels,
				kCGImageSourceShouldCacheImmediately: true]
			guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
			let image = UIImage(cgImage: cg)
			for quality: CGFloat in [0.82, 0.65, 0.45] {
				if let jpeg = image.jpegData(compressionQuality: quality), jpeg.count <= 12_288 { return jpeg }
			}
		}
		return nil
	}
}

/// The native picker grants access to one selected contact only. It does not
/// enumerate Contacts or silently associate the device's My Card with another ID.
private struct ZagAppleIDContactPhotoPicker: UIViewControllerRepresentable {
	let selected: (Data?) -> Void
	let cancelled: () -> Void
	func makeCoordinator() -> Coordinator { Coordinator(parent: self) }
	func makeUIViewController(context: Context) -> CNContactPickerViewController {
		let picker = CNContactPickerViewController()
		picker.delegate = context.coordinator
		return picker
	}
	func updateUIViewController(_ controller: CNContactPickerViewController, context: Context) {}
	final class Coordinator: NSObject, CNContactPickerDelegate {
		let parent: ZagAppleIDContactPhotoPicker
		init(parent: ZagAppleIDContactPhotoPicker) { self.parent = parent }
		func contactPicker(_ picker: CNContactPickerViewController, didSelect contact: CNContact) {
			let thumbnail = contact.isKeyAvailable(CNContactThumbnailImageDataKey) ? contact.thumbnailImageData : nil
			let full = contact.isKeyAvailable(CNContactImageDataKey) ? contact.imageData : nil
			parent.selected(thumbnail ?? full)
		}
		func contactPickerDidCancel(_ picker: CNContactPickerViewController) { parent.cancelled() }
	}
}

private struct ZagAppleIDAvatarEditor: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	let account: ZagNativeAppleID
	let changed: () -> Void
	@State private var contactPicker = false
	@State private var photo: PhotosPickerItem?
	@State private var loading = false
	@State private var error: String?
	@AppStorage(ZagAutomaticContactPhoto.preference) private var automatic = true
	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		Section {
			Button {
				contactPicker = true
			} label: { Label(ZagAppLanguage.localized("Use Contact Photo"), systemImage: "person.crop.circle") }
			.disabled(loading)
			PhotosPicker(selection: $photo, matching: .images) {
				Label(ZagAppLanguage.localized("Choose Photo"), systemImage: "photo")
			}
			.disabled(loading)
			if account.avatarJPEG != nil {
				Button(ZagAppLanguage.localized("Remove Photo"), role: .destructive) { save(nil) }
					.disabled(loading)
			}
			Toggle(ZagAppLanguage.localized("Automatic Contact Photos"), isOn: $automatic)
				.disabled(loading)
			if automatic && !ZagAutomaticContactPhoto.canRead() && CNContactStore.authorizationStatus(for: .contacts) != .notDetermined {
				Link(ZagAppLanguage.localized("Contacts Access in Settings"), destination: URL(string: UIApplication.openSettingsURLString)!)
			}
			if loading { ProgressView(ZagAppLanguage.localized("Preparing photo…")) }
		} header: {
			Text(verbatim: ZagAppLanguage.localized("Profile Photo"))
		} footer: {
			Text(verbatim: ZagAppLanguage.localized("Matches this Apple ID’s email in your allowed contacts. Removing a photo stops automatic replacement."))
		}
		.modifier(ZagContactPhotoMatching(accounts: [account]))
		.sheet(isPresented: $contactPicker) {
			ZagAppleIDContactPhotoPicker(selected: { data in
				contactPicker = false
				if let data { importPhoto(data) }
				else { error = "This contact has no accessible photo. Choose a photo instead." }
			}, cancelled: { contactPicker = false })
		}
		.task(id: photo) {
			guard let item = photo else { return }
			loading = true
			defer { loading = false; if photo == item { photo = nil } }
			do {
				guard let data = try await item.loadTransferable(type: Data.self) else {
					error = "The photo could not be loaded."; return
				}
				guard !Task.isCancelled, photo == item else { return }
				importPhoto(data)
			} catch is CancellationError {} catch { self.error = "The photo could not be loaded." }
		}
		.alert(ZagAppLanguage.localized("Profile Photo"), isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
			Button(ZagAppLanguage.localized("OK"), role: .cancel) {}
		} message: { Text(error ?? "") }
	}
	private func importPhoto(_ data: Data) {
		guard let jpeg = ZagAppleIDAvatarEncoding.jpeg(data) else { error = "This image could not be prepared. Try a smaller photo."; return }
		save(jpeg)
	}
	private func save(_ jpeg: Data?) {
		do {
			try ZagNativeAppleIDs.shared.setAvatar(jpeg, for: account.id)
			UISelectionFeedbackGenerator().selectionChanged()
			changed()
		} catch { self.error = "The profile photo could not be saved." }
	}
}

private struct ZagAppleIDAccountLabel: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	let account: ZagNativeAppleID
	let isActive: Bool
	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		let connected = ZagNativeAppleIDs.shared.connectedToken(account.id) != nil
		HStack(alignment: .center, spacing: 12) {
			ZagAppleIDAvatar(account: account, connected: connected, active: isActive)
			VStack(alignment: .leading, spacing: 3) {
				Text(account.label).font(.body.weight(.medium)).foregroundStyle(.primary)
				ZagAppleIDStatus(account: account, connected: connected, active: isActive)
					.font(.subheadline)
			}
		}
		.accessibilityElement(children: .combine)
	}
}

private struct ZagAppleIDStatus: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	let account: ZagNativeAppleID
	let connected: Bool
	let active: Bool
	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		let status = Text(verbatim: connected ? (active ? ZagAppLanguage.localized("Active") : ZagAppLanguage.localized("Signed in")) : ZagAppLanguage.localized("Sign-in required"))
			.foregroundColor(connected ? (active ? .green : .secondary) : .orange)
		status + Text(account.holderName.map { " · " + $0 } ?? "").foregroundColor(.secondary)
	}
}

private struct ZagAppleIDAccountDetail: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	let account: ZagNativeAppleID
	@Environment(\.dismiss) private var dismiss
	@State private var confirmingSignOut = false
	@State private var failure: String?
	@State private var catalog = ZagNativeAppleIDCatalog()

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		List {
			Section {
				ZagAppleIDAccountLabel(account: catalog.accounts.first(where: { $0.id == account.id }) ?? account,
					isActive: catalog.activeID == account.id)
				if catalog.activeID != account.id, ZagNativeAppleIDs.shared.connectedToken(account.id) != nil {
					Button(ZagAppLanguage.localized("Activate")) {
						do { try ZagNativeAppleIDs.shared.activate(account.id); reload() }
						catch { failure = error.localizedDescription }
					}
				}
				ZagDeferredNavigationLink(ZagNativeAppleIDs.shared.connectedToken(account.id) == nil ? "Sign In Again" : "Authentication", scope: Self.self) {
					ZagAppleIDAuthenticationView(account: catalog.accounts.first(where: { $0.id == account.id }) ?? account)
						.onDisappear { reload() }
				}
			}
			if let current = catalog.accounts.first(where: { $0.id == account.id }) {
				ZagAppleIDAvatarEditor(account: current, changed: reload)
			}
			#if canImport(ZagAppleAuth) && ZAG_ZSIGN_STRICT
			if let current = catalog.accounts.first(where: { $0.id == account.id }),
			   ZagNativeAppleIDs.shared.connectedToken(account.id) != nil {
				Section(ZagAppLanguage.localized("Developer Teams")) {
					ForEach(current.teams, id: \.identifier) { team in
						ZagDeferredNavigationLink(scope: Self.self) {
							ZagCertificateReplacementView(model: .inventory(team: team.identifier,
								expectedScope: .init(accountID: account.id, teamID: team.identifier)))
						} label: {
							VStack(alignment: .leading, spacing: 3) {
								Text(team.name).font(.body.weight(.medium))
								Text(team.identifier).font(.caption.monospaced()).foregroundStyle(.secondary)
							}
						}
					}
				}
				ForEach(current.teams, id: \.identifier) { team in
					ZagAppleIDTeamCapacity(account: account.id, team: team)
				}
			}
			#endif
			Section {
				Button(ZagAppLanguage.localized("Sign Out"), role: .destructive) { confirmingSignOut = true }
			}
			if let failure { Text(failure).font(.footnote).foregroundStyle(.secondary) }
		}
		.zagDeferredDestinations(for: Self.self)
		.navigationTitle(ZagAppLanguage.localized("Apple ID"))
		.navigationBarTitleDisplayMode(.inline)
		.onAppear { reload() }
		.alert(ZagAppLanguage.localized("Sign Out?"), isPresented: $confirmingSignOut) {
			Button(ZagAppLanguage.localized("Sign Out"), role: .destructive) {
				do {
					try ZagNativeAppleIDs.shared.signOut(account.id)
					ZagAppleIDExpirationNotifications.shared.reconcile()
					dismiss()
				}
				catch { failure = error.localizedDescription }
			}
			Button(ZagAppLanguage.localized("Cancel"), role: .cancel) {}
		} message: {
			Text(verbatim: ZagAppLanguage.localized("Apps signed by this Apple ID stay installed. To renew them, sign back in with the same Apple ID."))
		}
		.onReceive(NotificationCenter.default.publisher(for: .zagSigningStateDidChange)) { _ in reload() }
	}
	private func reload() {
		do {
			let next = try ZagNativeAppleIDs.shared.catalog()
			if catalog != next { catalog = next }
		} catch {
			failure = error.localizedDescription
		}
	}
}

#if canImport(ZagAppleAuth) && ZAG_ZSIGN_STRICT
private struct ZagAppleIDTeamCapacity: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	let account: UUID
	let team: ZagDeveloperTeam
	@State private var snapshot: ZagAppleIDCapacity.TeamSnapshot?
	@State private var syncing = false
	@State private var failure: String?

	private var scope: ZagSigningScope { .init(accountID: account, teamID: team.identifier) }

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		Section {
			if let snapshot {
				LabeledContent(ZagAppLanguage.localized("Registered App IDs"), value: String(snapshot.activeAppIDCount))
				if team.kind == .personalFree, let capacity = ZagTeamLimits.free.appIDs {
					LabeledContent(ZagAppLanguage.localized("App IDs available"), value: String(max(0, capacity - snapshot.activeAppIDCount)))
					ProgressView(value: Double(min(snapshot.activeAppIDCount, capacity)), total: Double(capacity))
						.accessibilityLabel(ZagAppLanguage.localized("App ID capacity used"))
				} else {
					LabeledContent(ZagAppLanguage.localized("App ID capacity"), value: "Unknown")
				}
				LabeledContent(ZagAppLanguage.localized("Next App ID expiry"), value: snapshot.nextAppIDExpiry?.formatted() ?? "Unknown")
				LabeledContent(ZagAppLanguage.localized("Registered devices"), value: String(snapshot.deviceCount))
				LabeledContent(ZagAppLanguage.localized("Development certificates"), value: String(snapshot.certificateExpirations.count))
				ForEach(Array(snapshot.certificateExpirations.enumerated()), id: \.offset) { _, expiry in
					LabeledContent(ZagAppLanguage.localized("Certificate expiry"), value: expiry.formatted())
				}
				LabeledContent(ZagAppLanguage.localized("Last synchronized"), value: snapshot.synchronizedAt.formatted())
			} else {
				LabeledContent(ZagAppLanguage.localized("Developer inventory"), value: "Unknown")
			}
			LabeledContent(ZagAppLanguage.localized("Associated apps"), value: String(
				ZagNativeAppInventory.verifiedInstalledEntries().filter { $0.installation.record.owner?.scope == scope }.count))
			Button(syncing ? ZagAppLanguage.localized("Synchronizing") : ZagAppLanguage.localized("Refresh Capacity")) {
				syncing = true
				Task {
					defer { syncing = false }
					do { snapshot = try await ZagAppleIDCapacity.synchronize(scope); failure = nil }
					catch { failure = (error as? ZagPortalOperationFailure)?.underlying == .sessionRejected
						? "Sign in again to refresh this team." : "Couldn’t refresh this team. Try again later." }
				}
			}
			.disabled(syncing)
			if let failure { Text(failure).font(.footnote).foregroundStyle(.secondary) }
		} header: {
			Text(verbatim: ZagAppLanguage.template("{0} Capacity", arguments: [String(describing: team.name)]))
		}
		.onAppear { snapshot = ZagAppleIDCapacity.cached(scope) }
	}
}
#endif

struct ZagAppleIDAuthenticationView: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	@StateObject private var model: ZagNativeSignInModel
	var onAuthenticated: (@MainActor (UUID) -> Void)?
	private let account: ZagNativeAppleID?
	private let requiresOriginalAccount: Bool
	init(account: ZagNativeAppleID?, requiresOriginalAccount: Bool = false, onAuthenticated: (@MainActor (UUID) -> Void)? = nil) {
		_model = StateObject(wrappedValue: ZagNativeSignInModel(account: account))
		self.account = account
		self.onAuthenticated = onAuthenticated
		self.requiresOriginalAccount = requiresOriginalAccount
	}

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		ZagNativeAccountSignInContent(model: model, showsSignOut: false, requiresOriginalAccount: requiresOriginalAccount,
			identityPhoto: account?.id == model.accountID ? account?.avatarJPEG : nil)
			.navigationTitle(ZagAppLanguage.localized("Apple ID"))
			.task { await model.restore() }
			.onChange(of: model.phase) { phase in
				if phase == .signedIn, let id = model.accountID { onAuthenticated?(id) }
			}
			.onDisappear {
				if model.isBusy { model.cancel() }
			}
	}
}
#endif

#if canImport(ZagAppleAuth) && ZAG_ZSIGN_STRICT
/// Presents the same account labels and authentication form as Settings.
/// A choice is returned to this operation only.
@MainActor
enum ZagAppleIDSigningSelection {
	private static func availablePresenter() async -> UIViewController? {
		// Always Ask can still be dismissing when the account picker is requested.
		for _ in 0..<20 {
			guard let presenter = UIApplication.topViewController() else { return nil }
			if !(presenter is UIAlertController), !presenter.isBeingDismissed,
			   presenter.viewIfLoaded?.window != nil, presenter.presentedViewController == nil { return presenter }
			do { try await Task.sleep(nanoseconds: 50_000_000) }
			catch { return nil }
		}
		return nil
	}

	static func team(from teams: [ZagNativeDeveloperTeam], required: String?) async throws -> ZagNativeDeveloperTeam {
		if let team = ZagNativeDeveloperTeam.personalTeam(in: teams, expectedID: required) { return team }
		let eligible = teams.filter(\.isPersonalTeam)
		guard required == nil, !eligible.isEmpty,
			  let presenter = await availablePresenter() else {
			throw ZagNativeAccountInstall.Failure.personalTeam
		}
		return try await withCheckedThrowingContinuation { continuation in
			let alert = UIAlertController(title: ZagAppLanguage.localized("Personal Team"), message: nil, preferredStyle: .actionSheet)
			var offered: Set<String> = []
			for team in eligible where offered.insert(team.teamID).inserted {
				alert.addAction(UIAlertAction(title: "\(team.name) (\(team.teamID))", style: .default) { _ in
					continuation.resume(returning: team)
				})
			}
			alert.addAction(UIAlertAction(title: ZagAppLanguage.localized("Cancel"), style: .cancel) { _ in continuation.resume(throwing: ZagInstallCancelled()) })
			alert.popoverPresentationController?.sourceView = presenter.view
			alert.popoverPresentationController?.sourceRect = CGRect(x: presenter.view.bounds.midX, y: presenter.view.bounds.midY, width: 1, height: 1)
			presenter.present(alert, animated: true)
		}
	}

	static func resolve(required: UUID? = nil, interactive: Bool = true, exclude: UUID? = nil) async throws -> UUID {
		let directory = ZagNativeAppleIDs.shared
		let catalog = try directory.catalog()
		if let required, directory.connectedToken(required) != nil { return required }
		if required == nil, exclude == nil, let active = catalog.activeID,
		   directory.connectedToken(active) != nil { return active }
		guard interactive, let presenter = await availablePresenter() else {
			throw ZagNativeAppleIDs.Failure.unavailable
		}
		let available = catalog.accounts.filter {
			$0.id != exclude && (exclude == nil || directory.connectedToken($0.id) != nil)
		}
		guard exclude == nil || !available.isEmpty else { throw ZagNativeAppleIDs.Failure.unavailable }
		let account = try required.map { try directory.accountForAuthentication($0) }
		return try await withCheckedThrowingContinuation { continuation in
			var finished = false
			@MainActor func finish(_ id: UUID?) {
				guard !finished else { return }
				finished = true
				let result = Result<UUID, Error> {
					guard let id else { throw ZagInstallCancelled() }
					guard id != exclude, required == nil || required == id,
						  directory.connectedToken(id) != nil else { throw ZagNativeAppleIDs.Failure.wrongAccount }
					if required == nil, exclude == nil, try directory.catalog().activeID == nil {
						try directory.activate(id)
					}
					return id
				}
				presenter.dismiss(animated: true) { continuation.resume(with: result) }
			}
			let host = UIHostingController(rootView: ZagAppleIDSelectionView(accounts: available,
				activeID: catalog.activeID, required: account, forceChoice: exclude != nil, finish: finish))
			host.isModalInPresentation = true
			presenter.present(host, animated: true)
		}
	}
}

private struct ZagAppleIDSelectionView: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	let accounts: [ZagNativeAppleID]
	let activeID: UUID?
	let required: ZagNativeAppleID?
	let forceChoice: Bool
	let finish: @MainActor (UUID?) -> Void
	@State private var selected: UUID?
	@AppStorage("Feather.userTintColor") private var themeColorHex = "#0090FF"

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		NavigationStack {
			Group {
				if let required {
					ZagAppleIDAuthenticationView(account: required, requiresOriginalAccount: true, onAuthenticated: finish)
				} else if accounts.isEmpty {
					ZagAppleIDAuthenticationView(account: nil, onAuthenticated: finish)
				} else if accounts.count == 1 && !forceChoice, let account = accounts.first {
					ZagAppleIDAuthenticationView(account: account, onAuthenticated: finish)
				} else {
					List {
						ForEach(accounts) { account in
							Button {
								selected = account.id
							} label: {
								HStack {
									ZagAppleIDAccountLabel(account: account, isActive: account.id == activeID)
									Spacer()
									if (selected ?? activeID) == account.id { Image(systemName: "checkmark") }
								}
							}
							.buttonStyle(.plain)
						}
						if let account = accounts.first(where: { $0.id == (selected ?? activeID) }) {
							if ZagNativeAppleIDs.shared.connectedToken(account.id) != nil {
								Button(activeID == nil && !forceChoice ? ZagAppLanguage.localized("Activate and Continue") : ZagAppLanguage.localized("Continue")) { finish(account.id) }
							} else {
								ZagDeferredNavigationLink(ZagAppLanguage.localized("Authenticate Selected Apple ID"), scope: Self.self) {
									ZagAppleIDAuthenticationView(account: account, onAuthenticated: finish)
								}
							}
						}
						if !forceChoice {
							ZagDeferredNavigationLink(ZagAppLanguage.localized("Add Apple ID"), scope: Self.self) {
								ZagAppleIDAuthenticationView(account: nil, onAuthenticated: finish)
							}
						}
					}
					.zagDeferredDestinations(for: Self.self)
					.navigationTitle(ZagAppLanguage.localized("Choose Apple ID"))
				}
			}
			.toolbar { ToolbarItem(placement: .cancellationAction) { Button(ZagAppLanguage.localized("Cancel")) { finish(nil) } } }
		}
		.tint(Color(hex: themeColorHex))
	}
}
#endif
