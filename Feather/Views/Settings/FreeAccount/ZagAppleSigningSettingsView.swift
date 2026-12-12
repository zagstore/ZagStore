#if canImport(SwiftUI)
import SwiftUI
import UIKit
import Contacts
import ContactsUI
import PhotosUI
import ImageIO
import WebKit

struct ZagAppleSigningSettingsView: View {
	@AppStorage("Feather.userTintColor") private var themeColorHex = "#0090FF"
	@ObservedObject private var pairing = ZagRPPairingCore.shared
	@State private var catalog = ZagNativeAppleIDCatalog()
	@State private var failure: String?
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
		ScrollView {
			VStack(alignment: .leading, spacing: 26) {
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
						Label("Apple ID signing requires an iPhone build with the native engine.", systemImage: "info.circle")
							.padding(16)
					}
				}
			}
			.frame(maxWidth: 720)
			.padding(.horizontal, ZagListLayout.horizontalInset)
			.padding(.top, 10)
			.frame(maxWidth: .infinity)
		}
		.zagDockClearance()
		.zagWallpaperSurface()
		.zagDeferredDestinations(for: Self.self)
		.navigationTitle("Apple IDs")
		.navigationBarTitleDisplayMode(.inline)
		.tint(tint)
		.onAppear { reload() }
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
		.alert("Apple ID", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
			Button("OK", role: .cancel) {}
		} message: { Text(failure ?? "") }
	}

	// MARK: Active Apple ID

	private var activeHero: some View {
		let active = activeAccount
		let connected = active.map { ZagNativeAppleIDs.shared.connectedToken($0.id) != nil } ?? false
		return VStack(spacing: 12) {
			ZStack {
				Circle()
					.fill(LinearGradient(colors: [tint.opacity(0.35), tint.opacity(0.08)], startPoint: .topLeading, endPoint: .bottomTrailing))
					.frame(width: 84, height: 84)
				Text(active.map { String($0.label.prefix(1)).uppercased() } ?? "?")
					.font(.system(size: 36, weight: .bold, design: .rounded))
					.foregroundStyle(tint)
				Circle()
					.fill(connected ? Color.green : Color.orange)
					.frame(width: 18, height: 18)
					.overlay(Circle().strokeBorder(Color(uiColor: .systemBackground), lineWidth: 3))
					.offset(x: 30, y: 30)
					.opacity(active == nil ? 0 : 1)
			}
			.accessibilityHidden(true)
			VStack(spacing: 4) {
				Text("Active Apple ID")
					.font(.footnote.weight(.semibold))
					.foregroundStyle(.secondary)
					.textCase(.uppercase)
				Text(active?.label ?? "None")
					.font(.title2.weight(.bold))
					.lineLimit(1)
					.minimumScaleFactor(0.7)
				if let active {
					Text(connected ? "Signed in" + (active.teams.first.map { " · \($0.name)" } ?? "") : "Sign-in required")
						.font(.subheadline)
						.foregroundStyle(connected ? .secondary : Color.orange)
				} else {
					Text(catalog.accounts.isEmpty ? "Add an Apple ID to sign apps on this \(ZagDeviceWording.noun)." : "Choose which Apple ID signs new apps.")
						.font(.subheadline)
						.foregroundStyle(.secondary)
						.multilineTextAlignment(.center)
				}
			}
			HStack(spacing: 10) {
				stat("\(catalog.accounts.count)", "Apple IDs")
				stat("\(catalog.accounts.filter { ZagNativeAppleIDs.shared.connectedToken($0.id) != nil }.count)", "Signed in")
				stat("\(Set(catalog.accounts.flatMap { $0.teams.map(\.identifier) }).count)", "Teams")
			}
			.padding(.top, 4)
		}
		.frame(maxWidth: .infinity)
		.accessibilityElement(children: .combine)
	}

	private func stat(_ value: String, _ title: String) -> some View {
		VStack(spacing: 2) {
			Text(value)
				.font(.system(.title3, design: .rounded).weight(.semibold))
				.monospacedDigit()
			Text(title).font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
		}
		.frame(maxWidth: .infinity)
		.padding(.vertical, 10)
		.background(.thinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
	}

	// MARK: Accounts

	private var accountsSection: some View {
		VStack(alignment: .leading, spacing: 8) {
			ZagSectionHeading(title: "Apple IDs")
			ZagActivityGroup {
				ForEach(Array(catalog.accounts.enumerated()), id: \.element.id) { index, account in
					if index > 0 { ZagActivityDivider(leading: 64) }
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
				if !catalog.accounts.isEmpty { ZagActivityDivider(leading: 64) }
				ZagDeferredNavigationLink(scope: Self.self) {
					ZagAppleIDAuthenticationView(account: nil)
						.onDisappear { reload() }
				} label: {
					Label("Add Apple ID", systemImage: "plus.circle.fill")
						.font(.body.weight(.semibold))
						.foregroundStyle(tint)
						.padding(.horizontal, 16)
						.padding(.vertical, 14)
						.frame(maxWidth: .infinity, alignment: .leading)
						.contentShape(Rectangle())
				}
				.buttonStyle(ZagActivityRowButtonStyle())
			}
			Text("Each Apple ID keeps its own session and teams. The Active Apple ID signs new apps; apps keep renewing with the Apple ID that signed them.")
				.font(.footnote)
				.foregroundStyle(.secondary)
				.padding(.horizontal, 4)
		}
	}

	// MARK: Device

	private var deviceSection: some View {
		VStack(alignment: .leading, spacing: 8) {
			ZagSectionHeading(title: "Device")
			ZagActivityGroup {
				HStack(spacing: 12) {
					Image(systemName: pairing.hasSavedPairing ? "checkmark.circle.fill" : "iphone")
						.foregroundStyle(pairing.hasSavedPairing ? .green : .secondary)
					Text(pairing.hasSavedPairing ? "Installation pairing saved" : "Set up installation pairing")
					Spacer()
				}
				.padding(16)
			}
		}
	}

	#if canImport(ZagAppleAuth) && ZAG_ZSIGN_STRICT
	private var capacitySection: some View {
		VStack(alignment: .leading, spacing: 8) {
			ZagSectionHeading(title: "Device Capacity")
			ZagActivityGroup {
				VStack(alignment: .leading, spacing: 12) {
					HStack(alignment: .firstTextBaseline) {
						Text(deviceCount.map { "At least \($0)" } ?? "Unknown")
							.font(.system(.title2, design: .rounded).weight(.semibold))
						Text("of 3 free-signed apps").foregroundStyle(.secondary)
						Spacer()
						if checkingDevice { ProgressView().controlSize(.small) }
					}
					HStack(spacing: 5) {
						ForEach(0..<3, id: \.self) { index in
							Capsule().fill(index < (deviceCount ?? 0) ? tint : Color.secondary.opacity(0.2)).frame(height: 8)
						}
					}
					.accessibilityLabel(deviceCount.map { "At least \($0) verified free-signed apps" } ?? "Unknown")
					if let count = deviceCount {
						Text("Possible available slots: up to \(max(0, 3 - count))").font(.subheadline)
					}
					HStack {
						if let deviceCheckedAt {
							(Text("Checked ") + Text(deviceCheckedAt, style: .relative) + Text(" ago"))
								.font(.footnote).foregroundStyle(.secondary)
						}
						Spacer()
						Button(checkingDevice ? "Checking" : "Refresh") { Task { await refreshDevice(force: true) } }
							.buttonStyle(.bordered)
							.buttonBorderShape(.capsule)
							.disabled(checkingDevice || runningInstallation.inspecting || !pairing.hasSavedPairing)
					}
					if deviceCheckFailed {
						Text("Could not refresh device capacity. Previous results may be stale.")
							.font(.footnote).foregroundStyle(.secondary)
					}
				}
				.padding(16)
			}
			Text("The count is a verified minimum, not a complete device inventory. The standard limit is three; iOS determines actual installation eligibility.")
				.font(.footnote)
				.foregroundStyle(.secondary)
				.padding(.horizontal, 4)
		}
	}

	private var installationSection: some View {
		VStack(alignment: .leading, spacing: 8) {
			ZagSectionHeading(title: "Zag Store Installation")
			ZagActivityGroup {
				if Bundle.main.bundleIdentifier?.hasPrefix("app.zagstore.ios.") == true {
					ZagDeferredNavigationLink(scope: Self.self) { ZagIdentityHandoffView() } label: {
						row("Receive Desktop Signing Identity", value: nil, chevron: true)
					}
					.buttonStyle(ZagActivityRowButtonStyle())
					ZagActivityDivider(leading: 16)
				}
				row("Signing Method", value: runningInstallation.method == .imported ? "Certificate" : runningInstallation.method.rawValue)
				ZagActivityDivider(leading: 16)
				HStack(spacing: 12) {
					if let expiry = runningInstallation.expiry {
						ZagCalendarTile(date: expiry, now: Date(), width: 40)
					}
					VStack(alignment: .leading, spacing: 2) {
						Text("Expiration")
						if let expiry = runningInstallation.expiry {
							let info = expiry.expirationInfo(from: Date())
							Text(info.formatted).font(.footnote).foregroundStyle(info.color)
						} else {
							Text("Unknown").font(.footnote).foregroundStyle(.secondary)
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
						Button("Retry Verification") {
							Task { await runningInstallation.inspect(verifyPersonal: true, retry: true) }
						}
						.buttonStyle(.bordered)
						.buttonBorderShape(.capsule)
						.disabled(runningInstallation.inspecting)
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
	#endif

	private func reload() {
		do { catalog = try ZagNativeAppleIDs.shared.catalog() }
		catch { failure = error.localizedDescription }
	}
}


/// Shared across the Apple IDs list, detail page and signing-account chooser.
private enum ZagAutomaticContactPhoto {
	static let preference = "ZagStore.automaticContactPhotos"
	static let didSave = Notification.Name("ZagStore.automaticContactPhotoSaved")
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
			let matches = contacts.filter { contact in
				contact.emailAddresses.contains { ($0.value as String).trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == email }
			}
			guard matches.count == 1, let bytes = matches[0].thumbnailImageData,
				  !bytes.isEmpty, bytes.count <= 2 * 1024 * 1024 else { return nil }
			return bytes
		}.value
	}
}

private struct ZagAppleIDAvatar: View {
	let account: ZagNativeAppleID
	let connected: Bool
	let active: Bool
	@AppStorage("ZagStore.automaticContactPhotos") private var automatic = false
	@State private var resolved: Data?
	@State private var resolvedID: UUID?
	private var effectivePhoto: Data? {
		account.avatarJPEG ?? ((account.suppressAutomaticAvatar != true && resolvedID == account.id) ? resolved : nil)
	}
	var body: some View {
		Group {
			if let data = effectivePhoto, let image = UIImage(data: data) {
				Image(uiImage: image).resizable().scaledToFill()
			} else {
				Image(systemName: "person.crop.circle.fill")
					.resizable().scaledToFit()
					.foregroundStyle(connected ? Color.green : Color.secondary)
			}
		}
		.frame(width: 34, height: 34)
		.clipShape(Circle())
		.overlay(alignment: .bottomTrailing) {
			if connected {
				Circle().fill(active ? Color.green : Color.secondary)
					.frame(width: 10, height: 10)
					.overlay { Circle().strokeBorder(Color(uiColor: .secondarySystemGroupedBackground), lineWidth: 2) }
			}
		}
		.task(id: "\(account.id.uuidString):\(account.avatarJPEG == nil):\(account.suppressAutomaticAvatar == true):\(automatic):\(connected)") {
			resolved = nil
			resolvedID = nil
			guard automatic, connected, account.avatarJPEG == nil, account.suppressAutomaticAvatar != true else { return }
			let email = (account.email ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
			guard let bytes = await ZagAutomaticContactPhoto.lookup(email), !Task.isCancelled,
				  UserDefaults.standard.bool(forKey: ZagAutomaticContactPhoto.preference),
				  ZagAutomaticContactPhoto.canRead(), let jpeg = ZagAppleIDAvatarEncoding.jpeg(bytes) else { return }
			guard (try? ZagNativeAppleIDs.shared.saveAutomaticAvatar(jpeg, for: account.id, email: email)) == true else { return }
			resolvedID = account.id
			resolved = jpeg
			NotificationCenter.default.post(name: ZagAutomaticContactPhoto.didSave, object: account.id)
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
	let account: ZagNativeAppleID
	let changed: () -> Void
	@State private var contactPicker = false
	@State private var photo: PhotosPickerItem?
	@State private var loading = false
	@State private var error: String?
	@AppStorage("ZagStore.automaticContactPhotos") private var automatic = false
	@State private var requestingContactAccess = false
	let importApplePhoto: () -> Void
	var body: some View {
		Section {
			Button { importApplePhoto() } label: { Label("Import Apple Account Photo", systemImage: "icloud.and.arrow.down") }
			.disabled(loading || ZagNativeAppleIDs.shared.connectedToken(account.id) == nil)
			Button {
				contactPicker = true
			} label: { Label("Use Contact Photo", systemImage: "person.crop.circle") }
			.disabled(loading)
			PhotosPicker(selection: $photo, matching: .images) {
				Label("Choose Photo", systemImage: "photo")
			}
			.disabled(loading)
			if account.avatarJPEG != nil {
				Button("Remove Photo", role: .destructive) { save(nil) }
					.disabled(loading)
			}
			Button {
				if automatic { automatic = false; return }
				requestingContactAccess = true
				Task { @MainActor in
					defer { requestingContactAccess = false }
					if CNContactStore.authorizationStatus(for: .contacts) == .notDetermined {
						_ = try? await CNContactStore().requestAccess(for: .contacts)
					}
					guard ZagAutomaticContactPhoto.canRead() else {
						error = "Allow Contacts access in Settings, or use the contact picker to choose one photo."
						return
					}
					automatic = true
				}
			} label: {
				Label(automatic ? "Disable Automatic Contact Photos" : "Enable Automatic Contact Photos", systemImage: "person.crop.circle.badge.checkmark")
			}
			.disabled(loading || requestingContactAccess)
			if loading { ProgressView("Preparing photo…") }
		} header: {
			Text("Profile Photo")
		} footer: {
			Text("Import your iCloud contact picture or choose a local photo. Automatic contact photos match the Apple ID email using contacts you allow. Only the thumbnail is saved; removing it stops automatic replacement.")
		}
		.sheet(isPresented: $contactPicker) {
			ZagAppleIDContactPhotoPicker(selected: { data in
				contactPicker = false
				if let data { importPhoto(data) }
				else { error = "This contact has no accessible photo. Choose a photo instead." }
			}, cancelled: { contactPicker = false })
		}
		.task(id: "\(account.id.uuidString):\(automatic):\(account.avatarJPEG == nil):\(account.suppressAutomaticAvatar == true)") {
			guard automatic, account.avatarJPEG == nil, account.suppressAutomaticAvatar != true,
				  ZagNativeAppleIDs.shared.connectedToken(account.id) != nil else { return }
			let email = (account.email ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
			guard let bytes = await ZagAutomaticContactPhoto.lookup(email), !Task.isCancelled,
				  UserDefaults.standard.bool(forKey: ZagAutomaticContactPhoto.preference),
				  ZagAutomaticContactPhoto.canRead(), let jpeg = ZagAppleIDAvatarEncoding.jpeg(bytes) else { return }
			if (try? ZagNativeAppleIDs.shared.saveAutomaticAvatar(jpeg, for: account.id, email: email)) == true { changed() }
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
		.alert("Profile Photo", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
			Button("OK", role: .cancel) {}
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

/// An isolated, user-authorised iCloud session. No credential interception,
/// cookie export, signing-token reuse, background login or address-book fetch.
@MainActor
private final class ZagAppleCloudPhotoSession: NSObject, ObservableObject, WKNavigationDelegate {
	let web: WKWebView
	@Published private(set) var busy = false
	@Published private(set) var message = "Sign in on Apple's page, then tap Import Apple Photo."
	private var closed = false
	private var started = false
	@Published private(set) var pageLoading = true
	@Published private(set) var pageFailed = false
	@Published private(set) var completedSettingsNavigation = 0
	init(account: ZagNativeAppleID) {
		let configuration = WKWebViewConfiguration()
		configuration.websiteDataStore = .nonPersistent()
		configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
		web = WKWebView(frame: .zero, configuration: configuration)
		super.init()
		web.navigationDelegate = self
	}
	func start() {
		guard !started, !closed else { return }
		started = true
		retryPage()
	}
	func retryPage() {
		guard !closed, !busy else { return }
		pageFailed = false
		pageLoading = true
		web.load(URLRequest(url: URL(string: "https://www.icloud.com/settings/")!))
	}
	func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
		guard !closed else { return }
		pageFailed = false
		pageLoading = true
	}
	func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
		guard !closed else { return }
		pageLoading = false
		pageFailed = false
		if let url = webView.url, url.scheme == "https", url.host == "www.icloud.com",
		   url.path == "/settings" || url.path.hasPrefix("/settings/") {
			completedSettingsNavigation += 1
		}
	}
	private func pageDidFail(_ error: Error) {
		guard !closed else { return }
		let value = error as NSError
		if value.domain == NSURLErrorDomain && value.code == NSURLErrorCancelled { return }
		pageLoading = false
		pageFailed = true
	}
	func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
		pageDidFail(error)
	}
	func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
		pageDidFail(error)
	}
	func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
		guard !closed else { return }
		pageLoading = false
		pageFailed = true
	}
	func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
		decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
		guard let url = navigationAction.request.url else { decisionHandler(.cancel); return }
		if url.absoluteString == "about:blank" { decisionHandler(.allow); return }
		guard let host = url.host?.lowercased(), url.scheme == "https", url.user == nil, url.password == nil,
			  url.port == nil, navigationAction.targetFrame != nil,
			  host == "icloud.com" || host.hasSuffix(".icloud.com") || host == "apple.com" || host.hasSuffix(".apple.com") else {
			decisionHandler(.cancel); return
		}
		decisionHandler(.allow)
	}
	func close() { closed = true; web.stopLoading() }
	func importPhoto(for id: UUID) async -> Bool {
		guard !closed, !busy else { return false }
		guard let token = ZagNativeAppleIDs.shared.connectedToken(id), !token.accountID.isEmpty else {
			message = "Sign in to this Apple ID in Zag Store first."; return false
		}
		let expected = token.accountID
		guard web.url?.scheme == "https", web.url?.host == "www.icloud.com" else {
			message = "Finish signing in on Apple's iCloud page first."; return false
		}
		busy = true
		message = "Retrieving your Apple Account photo…"
		defer { busy = false }
		do {
			let result = try await web.callAsyncJavaScript(Self.request, arguments: ["expectedADSID": expected, "clientID": UUID().uuidString.lowercased()], in: nil, contentWorld: .defaultClient)
			guard !closed, !Task.isCancelled else { return false }
			guard let payload = result as? [String: Any], let status = payload["status"] as? String else {
				message = "iCloud did not return a usable photo response."; return false
			}
			guard status == "ok" else {
				switch status {
				case "signin": message = "Finish the Apple sign-in and any verification, then try again."
				case "wrongAccount", "identity": message = "The iCloud account could not be matched to this Apple ID. No photo was saved."
				case "contactsUnavailable": message = "Apple did not make the Contacts service available to this session."
				case "noPhoto": message = "Apple returned no usable picture for your own contact card."
				case "photoHost": message = "Apple returned an unsupported photo location."
				case "validateFailed": message = "The iCloud session could not be validated."
				case "mecardDenied", "mecardFailed": message = "Apple did not allow the MeCard request in this session."
				default: message = "Apple did not allow the photo download in this session."
				}
				return false
			}
			guard let base64 = payload["image"] as? String, base64.utf8.count <= 11_184_812,
				  let bytes = Data(base64Encoded: base64), bytes.count <= 8*1024*1024,
				  let jpeg = Self.prepare(bytes, crop: payload["crop"] as? [Double] ?? []) else {
				message = "Apple's image could not be prepared."; return false
			}
			guard !closed, !Task.isCancelled,
				  ZagNativeAppleIDs.shared.connectedToken(id)?.accountID == expected else {
				message = "The selected Apple ID changed. No photo was saved."; return false
			}
			try ZagNativeAppleIDs.shared.setAvatar(jpeg, for: id)
			UISelectionFeedbackGenerator().selectionChanged()
			return true
		} catch {
			if !closed { message = "The Apple photo request could not be completed. Your signing session is unchanged." }
			return false
		}
	}
	private static func prepare(_ bytes: Data, crop: [Double]) -> Data? {
		guard let source = CGImageSourceCreateWithData(bytes as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
			  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
			  let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
			  let height = properties[kCGImagePropertyPixelHeight] as? NSNumber,
			  width.intValue > 0, height.intValue > 0, width.intValue <= 4096, height.intValue <= 4096 else { return nil }
		if crop.count == 4, crop.allSatisfy({ $0.isFinite && $0 >= 0 && $0 <= 4096 }), crop[2] > 0, crop[3] > 0,
		   crop[0]+crop[2] <= width.doubleValue, crop[1]+crop[3] <= height.doubleValue,
		   let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
		   let cropped = image.cropping(to: CGRect(x: crop[0], y: crop[1], width: crop[2], height: crop[3]).integral),
		   let data = UIImage(cgImage: cropped).jpegData(compressionQuality: 0.9) {
			return ZagAppleIDAvatarEncoding.jpeg(data)
		}
		return ZagAppleIDAvatarEncoding.jpeg(bytes)
	}
	private static let request = #"""
const fail = code => ({status: code});
if (location.origin !== 'https://www.icloud.com') return fail('signin');
const controller = new AbortController();
const timer = setTimeout(() => controller.abort(), 25000);
const opts = {credentials:'include', redirect:'error', cache:'no-store', signal:controller.signal};
const allowed = (raw, suffixes) => {
  try { const u = new URL(raw); return u.protocol === 'https:' && !u.username && !u.password && !u.port && suffixes.some(s => u.hostname === s || u.hostname.endsWith('.'+s)) ? u : null; } catch (_) { return null; }
};
const params = new URLSearchParams({clientBuildNumber:'2642Build35',clientMasteringNumber:'2642Build35',clientId:clientID});
async function bounded(response, limit) {
  const size = Number(response.headers.get('content-length') || 0);
  if (size > limit || !response.body) throw new Error('size');
  const reader = response.body.getReader();
  let length = 0, parts = [];
  try { while (true) { const {done,value} = await reader.read(); if (done) break; length += value.length; if (length > limit) throw new Error('size'); parts.push(value); } }
  finally { await reader.cancel().catch(()=>{}); }
  const result = new Uint8Array(length); let pos=0; for (const part of parts) {result.set(part,pos);pos+=part.length;}
  return result;
}
let stage='validate';
try {
  const validation = await fetch('https://setup.icloud.com/setup/ws/1/validate?' + params, {...opts, method:'POST', body:'null'});
  if (!validation.ok) return fail('signin');
  const account = JSON.parse(new TextDecoder().decode(await bounded(validation, 2*1024*1024)));
  if (account.hsaChallengeRequired === true || !account.dsInfo) return fail('signin');
  // Native GrandSlam developer authentication retains adsid. Compare with
  // the authenticated web service's aDsID, not a user-supplied account name.
  if (String(account.dsInfo.aDsID ?? '') !== expectedADSID) return fail('wrongAccount');
  const dsid = String(account.dsInfo.dsid ?? '');
  if (!/^\d+$/.test(dsid)) return fail('identity');
  const service = allowed(account.webservices?.contacts?.url, ['icloud.com']);
  if (!service || !/^(?:p\d+-)?contactsws\.icloud\.com$/.test(service.hostname)) return fail('contactsUnavailable');
  params.set('dsid',dsid);
  stage='mecard';
  const endpoint = new URL('/co/mecard/',service); endpoint.search=params.toString();
  const cardResponse = await fetch(endpoint.href,opts);
  if (!cardResponse.ok) return fail('mecardDenied');
  const card = JSON.parse(new TextDecoder().decode(await bounded(cardResponse, 1024*1024)));
  if (!Array.isArray(card.contacts) || card.contacts.length !== 1) return fail('noPhoto');
  const photo = card.contacts[0]?.photo;
  const url = allowed(typeof photo === 'string' ? photo : photo?.url, ['icloud.com','icloud-content.com','apple.com','mzstatic.com']);
  if (!url) return fail(photo ? 'photoHost' : 'noPhoto');
  stage='photo';
  // Never forward signing credentials or read browser cookies. WebKit applies
  // its own origin/cookie rules to the explicitly authorised iCloud session.
  const image = await fetch(url.href,opts);
  if (!image.ok || !/^image\/(jpeg|png|heic|heif|webp|gif)(?:;|$)/i.test(image.headers.get('content-type') || '')) return fail('photoDenied');
  const bytes = await bounded(image,8*1024*1024);
  if (!bytes.length) return fail('noPhoto');
  let binary=''; for (let i=0;i<bytes.length;i+=8192) binary += String.fromCharCode(...bytes.subarray(i,i+8192));
  const crop = photo?.crop;
  const rect = crop && ['x','y','width','height'].every(k=>Number.isFinite(crop[k])) ? [crop.x,crop.y,crop.width,crop.height] : [];
  return {status:'ok',image:btoa(binary),crop:rect};
} catch (_) { return fail(stage+'Failed'); } finally { clearTimeout(timer); }
"""#
}

private struct ZagAppleCloudPhotoWebView: UIViewRepresentable {
	let web: WKWebView
	func makeUIView(context: Context) -> WKWebView { web }
	func updateUIView(_ uiView: WKWebView, context: Context) {}
}

private struct ZagAppleCloudPhotoPresentation: Identifiable {
	let id = UUID()
	let account: ZagNativeAppleID
}

@MainActor
private struct ZagAppleCloudPhotoSheet: View {
	let account: ZagNativeAppleID
	let changed: () -> Void
	@Environment(\.dismiss) private var dismiss
	@StateObject private var session: ZagAppleCloudPhotoSession
	@State private var automaticAttempts = 0
	init(account: ZagNativeAppleID, changed: @escaping () -> Void) {
		self.account = account
		self.changed = changed
		_session = StateObject(wrappedValue: ZagAppleCloudPhotoSession(account: account))
	}
	var body: some View {
		NavigationStack {
			VStack(spacing: 0) {
				Text("Import the photo for \(account.label) from iCloud. Your signing session is not changed.")
					.font(.footnote).multilineTextAlignment(.center).padding(12)
				ZagAppleCloudPhotoWebView(web: session.web)
					.overlay(alignment: .top) {
						if session.pageLoading {
							ProgressView("Loading Apple…")
								.padding(12).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
								.padding(12).allowsHitTesting(false)
						} else if session.pageFailed {
							VStack(spacing: 12) {
								Text("Apple’s page couldn’t load.")
								Button("Retry") { session.retryPage() }.buttonStyle(.bordered)
							}.padding(16).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12)).padding(12)
						}
					}
				VStack(spacing: 8) {
					Text(session.message).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
					Button {
						Task { if await session.importPhoto(for: account.id) { changed(); dismiss() } }
					} label: {
						HStack { if session.busy { ProgressView() }; Text(session.busy ? "Importing…" : "Import Apple Photo") }
							.frame(maxWidth: .infinity)
					}
					.buttonStyle(.borderedProminent).tint(.blue).disabled(session.busy || session.pageLoading || session.pageFailed)
				}.padding(16)
			}
			.navigationTitle("Apple Account Photo").navigationBarTitleDisplayMode(.inline)
			.toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
		}
		.onAppear { session.start() }
		.task(id: session.completedSettingsNavigation) {
			guard session.completedSettingsNavigation > 0, automaticAttempts < 2 else { return }
			try? await Task.sleep(nanoseconds: 600_000_000)
			guard !Task.isCancelled, !session.busy, !session.pageLoading, !session.pageFailed,
				  let url = session.web.url, url.scheme == "https", url.host == "www.icloud.com",
				  url.path == "/settings" || url.path.hasPrefix("/settings/") else { return }
			automaticAttempts += 1
			if await session.importPhoto(for: account.id) { changed(); dismiss() }
		}
		.interactiveDismissDisabled(session.busy)
		.onDisappear { session.close() }
	}
}

private struct ZagAppleIDAccountLabel: View {
	let account: ZagNativeAppleID
	let isActive: Bool
	var body: some View {
		let connected = ZagNativeAppleIDs.shared.connectedToken(account.id) != nil
		Label {
			VStack(alignment: .leading, spacing: 3) {
				Text(account.label)
				HStack(spacing: 0) {
					Text(connected ? (isActive ? "Active Apple ID" : "Signed in") : "Sign-in required")
						.foregroundStyle(connected && isActive ? Color.green : Color.secondary)
					if let team = account.teams.first?.name {
						Text(" · " + team).foregroundStyle(.secondary)
					}
				}
				.font(.caption)
			}
		} icon: {
			ZagAppleIDAvatar(account: account, connected: connected, active: isActive)
		}
	}
}

private struct ZagAppleIDAccountDetail: View {
	@State private var applePhotoPresentation: ZagAppleCloudPhotoPresentation?
	@State private var applePhotoChanged = false
	let account: ZagNativeAppleID
	@Environment(\.dismiss) private var dismiss
	@State private var confirmingSignOut = false
	@State private var failure: String?
	@State private var catalog = ZagNativeAppleIDCatalog()

	var body: some View {
		List {
			Section {
				ZagAppleIDAccountLabel(account: catalog.accounts.first(where: { $0.id == account.id }) ?? account,
					isActive: catalog.activeID == account.id)
				if catalog.activeID != account.id, ZagNativeAppleIDs.shared.connectedToken(account.id) != nil {
					Button("Activate") {
						do { try ZagNativeAppleIDs.shared.activate(account.id); reload() }
						catch { failure = error.localizedDescription }
					}
				}
				ZagDeferredNavigationLink(ZagNativeAppleIDs.shared.connectedToken(account.id) == nil ? "Sign In Again" : "Authentication", scope: Self.self) {
					ZagAppleIDAuthenticationView(account: catalog.accounts.first(where: { $0.id == account.id }) ?? account)
						.onDisappear { reload() }
				}
			}
			#if canImport(ZagAppleAuth) && ZAG_ZSIGN_STRICT
			if let current = catalog.accounts.first(where: { $0.id == account.id }),
			   ZagNativeAppleIDs.shared.connectedToken(account.id) != nil {
				Section("Developer Teams") {
					ForEach(current.teams, id: \.identifier) { team in
						ZagDeferredNavigationLink(scope: Self.self) {
							ZagCertificateReplacementView(model: .inventory(team: team.identifier,
								expectedScope: .init(accountID: account.id, teamID: team.identifier)))
						} label: {
							LabeledContent(team.name, value: team.identifier)
						}
					}
				}
				ForEach(current.teams, id: \.identifier) { team in
					ZagAppleIDTeamCapacity(account: account.id, team: team)
				}
			}
			#endif
			if let current = catalog.accounts.first(where: { $0.id == account.id }) {
				ZagAppleIDAvatarEditor(account: current, changed: reload, importApplePhoto: {
					applePhotoPresentation = ZagAppleCloudPhotoPresentation(account: current)
				})
			}
			Section {
				Button("Sign Out", role: .destructive) { confirmingSignOut = true }
			}
			if let failure { Text(failure).font(.footnote).foregroundStyle(.secondary) }
		}
		.zagDeferredDestinations(for: Self.self)
		.navigationTitle("Apple ID")
		.onAppear { reload() }
		.alert("Sign Out?", isPresented: $confirmingSignOut) {
			Button("Sign Out", role: .destructive) {
				do {
					try ZagNativeAppleIDs.shared.signOut(account.id)
					ZagAppleIDExpirationNotifications.shared.reconcile()
					dismiss()
				}
				catch { failure = error.localizedDescription }
			}
			Button("Cancel", role: .cancel) {}
		} message: {
			Text("Apps signed by this Apple ID stay installed. To renew them, sign back in with the same Apple ID.")
		}
		.sheet(item: $applePhotoPresentation, onDismiss: {
			if applePhotoChanged {
				applePhotoChanged = false
				reload()
			}
		}) { request in
			ZagAppleCloudPhotoSheet(account: request.account, changed: { applePhotoChanged = true })
		}
		.onReceive(NotificationCenter.default.publisher(for: ZagAutomaticContactPhoto.didSave)) { notice in
			if notice.object as? UUID == account.id { reload() }
		}
	}
	private func reload() {
		do { catalog = try ZagNativeAppleIDs.shared.catalog() }
		catch { failure = error.localizedDescription }
	}
}

#if canImport(ZagAppleAuth) && ZAG_ZSIGN_STRICT
private struct ZagAppleIDTeamCapacity: View {
	let account: UUID
	let team: ZagDeveloperTeam
	@State private var snapshot: ZagAppleIDCapacity.TeamSnapshot?
	@State private var syncing = false
	@State private var failure: String?

	private var scope: ZagSigningScope { .init(accountID: account, teamID: team.identifier) }

	var body: some View {
		Section {
			if let snapshot {
				LabeledContent("Registered App IDs", value: String(snapshot.activeAppIDCount))
				if team.kind == .personalFree, let capacity = ZagTeamLimits.free.appIDs {
					LabeledContent("App ID capacity", value: String(capacity))
					ProgressView(value: Double(min(snapshot.activeAppIDCount, capacity)), total: Double(capacity))
						.accessibilityLabel("App ID capacity used")
				} else {
					LabeledContent("App ID capacity", value: "Unknown")
				}
				LabeledContent("Next App ID expiry", value: snapshot.nextAppIDExpiry?.formatted() ?? "Unknown")
				LabeledContent("Registered devices", value: String(snapshot.deviceCount))
				LabeledContent("Development certificates", value: String(snapshot.certificateExpirations.count))
				ForEach(Array(snapshot.certificateExpirations.enumerated()), id: \.offset) { _, expiry in
					LabeledContent("Certificate expiry", value: expiry.formatted())
				}
				LabeledContent("Last synchronized", value: snapshot.synchronizedAt.formatted())
			} else {
				LabeledContent("Developer inventory", value: "Unknown")
			}
			LabeledContent("Associated apps", value: String(
				ZagNativeAppInventory.verifiedInstalledEntries().filter { $0.installation.record.owner?.scope == scope }.count))
			Button(syncing ? "Synchronizing" : "Refresh Capacity") {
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
			Text("\(team.name) Capacity")
		}
		.onAppear { snapshot = ZagAppleIDCapacity.cached(scope) }
	}
}
#endif

struct ZagAppleIDAuthenticationView: View {
	@StateObject private var model: ZagNativeSignInModel
	var onAuthenticated: (@MainActor (UUID) -> Void)?
	private let requiresOriginalAccount: Bool
	init(account: ZagNativeAppleID?, requiresOriginalAccount: Bool = false, onAuthenticated: (@MainActor (UUID) -> Void)? = nil) {
		_model = StateObject(wrappedValue: ZagNativeSignInModel(account: account))
		self.onAuthenticated = onAuthenticated
		self.requiresOriginalAccount = requiresOriginalAccount
	}

	var body: some View {
		ZagNativeAccountSignInContent(model: model, showsSignOut: false, requiresOriginalAccount: requiresOriginalAccount)
			.navigationTitle("Apple ID")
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
			let alert = UIAlertController(title: "Personal Team", message: nil, preferredStyle: .actionSheet)
			var offered: Set<String> = []
			for team in eligible where offered.insert(team.teamID).inserted {
				alert.addAction(UIAlertAction(title: "\(team.name) (\(team.teamID))", style: .default) { _ in
					continuation.resume(returning: team)
				})
			}
			alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in continuation.resume(throwing: ZagInstallCancelled()) })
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
	let accounts: [ZagNativeAppleID]
	let activeID: UUID?
	let required: ZagNativeAppleID?
	let forceChoice: Bool
	let finish: @MainActor (UUID?) -> Void
	@State private var selected: UUID?
	@AppStorage("Feather.userTintColor") private var themeColorHex = "#0090FF"

	var body: some View {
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
								Button(activeID == nil && !forceChoice ? "Activate and Continue" : "Continue") { finish(account.id) }
							} else {
								ZagDeferredNavigationLink("Authenticate Selected Apple ID", scope: Self.self) {
									ZagAppleIDAuthenticationView(account: account, onAuthenticated: finish)
								}
							}
						}
						if !forceChoice {
							ZagDeferredNavigationLink("Add Apple ID", scope: Self.self) {
								ZagAppleIDAuthenticationView(account: nil, onAuthenticated: finish)
							}
						}
					}
					.zagDeferredDestinations(for: Self.self)
					.navigationTitle("Choose Apple ID")
				}
			}
			.toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { finish(nil) } } }
		}
		.tint(Color(hex: themeColorHex))
	}
}
#endif
