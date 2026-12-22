// SPDX-License-Identifier: AGPL-3.0-or-later
//
//  ZagContainersView.swift — Zag Containers host
//
//  The host's own management screen: installed apps, their data profiles,
//  backup and restore, removal, and cleanup. It also receives guests from
//  Zag Store (direct handoff or a shared .zagguest file).
//

import SwiftUI
import UniformTypeIdentifiers

struct ZagContainersView: View {
	@EnvironmentObject var sharedModel: SharedModel
	@State private var busy: String?
	@State private var message: (title: String, text: String)?
	@State private var resultURL: URL?
	@State private var pending: Pending?
	@State private var orphans: [ZagHostLibrary.Orphan] = []
	@State private var sizes: [String: Int64] = [:]
	@State private var recovered = false
	@State private var showGuide = false
	@State private var showAbout = false
	@State private var focusedGuest: String?

	var body: some View {
		NavigationView {
			List {
				Section {
					if ZagHostLibrary.guests.isEmpty {
						VStack(spacing: 12) {
							Image(systemName: "square.stack.3d.up.fill").font(.largeTitle)
								.foregroundStyle(LinearGradient.zagManage)
							Text("Add your first app").font(.title3.bold())
							Text("Prepare an app in Zag Store, then choose a profile when you open it here.")
								.foregroundStyle(.secondary).multilineTextAlignment(.center)
							ZagPrimaryAction(title: "Get Started", symbol: "plus") { showGuide = true }
						}
						.padding(.vertical)
					}
					ForEach(ZagHostLibrary.guests, id: \.self) { model in
						NavigationLink(tag: model.appInfo.relativeBundlePath ?? "", selection: $focusedGuest) {
							ZagGuestDetailView(model: model)
						} label: {
							ZagGuestRow(model: model, size: sizes[model.appInfo.relativeBundlePath ?? ""])
						}
					}
				} header: {
					Text("Apps").font(.headline).textCase(nil).foregroundStyle(.primary)
				} footer: {
					Text("Profiles keep files separate. All apps share one iOS sandbox and can access each other’s data.")
				}
				orphanSection
				if !ZagHostLibrary.guests.isEmpty {
					Section {
						Button { showGuide = true } label: {
							Label("Add or Update Apps", systemImage: "plus.circle.fill").font(.headline)
						}
					}
				}
			}
			.listStyle(.insetGrouped)
			.navigationTitle("Zag Containers")
			.toolbar {
				ToolbarItem(placement: .navigationBarLeading) {
					Button { showAbout = true } label: { Label("About Zag Containers", systemImage: "info.circle") }
				}
				ToolbarItem(placement: .navigationBarTrailing) {
					Button { showGuide = true } label: { Label("Add or Update Apps", systemImage: "plus") }
				}
			}
			.refreshable { await refresh() }
		}
		.navigationViewStyle(.stack)
		.tint(.blue)
		.sheet(isPresented: $showGuide) { ZagStoreGuide() }
		.sheet(isPresented: $showAbout) { ZagHostAbout { recoverNow(report: true) } }
		.overlay {
			if let busy {
				ProgressView(busy).padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
			}
		}
		.alert(message?.title ?? "", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil; resultURL = nil } })) {
			if let target = resultURL {
				Button("Return to Zag Store") { UIApplication.shared.open(target) }
			}
			Button("OK") { message = nil; resultURL = nil }
		} message: {
			Text(message?.text ?? "")
		}
		.alert(pending?.title ?? "", isPresented: Binding(get: { pending != nil }, set: { if !$0 { discardPending() } })) {
			Button(pending?.action ?? "Install", role: pending?.warn == true ? .destructive : nil) {
				if let p = pending {
					pending = nil
					Task { await install(p); try? FileManager.default.removeItem(at: p.file) }
				}
			}
			Button("Cancel", role: .cancel) { discardPending() }
		} message: {
			Text(pending?.detail ?? "")
		}
		.onAppear {
			if !recovered { recovered = true; recoverNow(report: false) }
			if sharedModel.selectedTab == .zag, let link = sharedModel.deepLink {
				sharedModel.deepLink = nil
				handle(link)
			}
			Task { await refresh() }
		}
		.onChange(of: sharedModel.deepLink) { link in
			guard sharedModel.selectedTab == .zag, let link else { return }
			sharedModel.deepLink = nil
			handle(link)
		}
	}

	@ViewBuilder
	private var orphanSection: some View {
				if !orphans.isEmpty {
				Section {
					ForEach(orphans) { orphan in
						HStack {
							Text(String(orphan.id.prefix(8)) + "…").font(.body.monospaced())
							Spacer()
							Text(ByteCountFormatter.string(fromByteCount: orphan.size, countStyle: .file)).foregroundStyle(.secondary)
						}
						.swipeActions {
							Button("Delete", role: .destructive) { deleteOrphan(orphan) }
						}
					}
				} header: {
					Text("Unused Data")
				} footer: {
					Text("Data folders that no installed app uses, for example after an app was removed outside Zag Containers. Swipe to delete.")
				}
			}

	}

	static func claims(_ url: URL) -> Bool {
		(url.scheme == UserDefaults.lcAppUrlScheme() && url.host == "livecontainer-launch") ||
			ZagHandoff.isHandoff(url) || (url.isFileURL && url.pathExtension.lowercased() == ZagGuestInstaller.fileExtension)
	}

	private func handle(_ url: URL) {
		guard busy == nil, pending == nil, message == nil else { return }
		showGuide = false
		showAbout = false
		focusedGuest = nil
		if url.host == "livecontainer-launch", !url.isFileURL {
			Task { await launchShortcut(url) }
			return
		}
		if url.isFileURL {
			Task { await installFile(url) }
		} else if url.host?.lowercased() == "hello" {
			ZagHandoff.answerHello(url)
		} else if let offer = ZagHandoff.offer(from: url) {
			Task { await receive(offer) }
		} else if ZagHandoff.isHandoff(url) {
			message = ("Couldn’t Install", "The request from Zag Store was not valid. Start the installation again from Zag Store.")
		}
	}

	/// Preserve upstream launch shortcuts for installed guests and their own profiles.
	private func launchShortcut(_ url: URL) async {
		let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
		func field(_ name: String) -> String? { items.first { $0.name == name }?.value }
		guard let name = field("bundle-name"),
			  let model = ZagHostLibrary.guests.first(where: { $0.appInfo.relativeBundlePath == name }) else { return }
		let profile = field("container-folder-name")
		if let profile, !model.uiContainers.contains(where: { $0.folderName == profile }) { return }
		do {
			if model.appInfo.isHidden && LCUtils.appGroupUserDefault.bool(forKey: "LCStrictHiding") { return }
			if (model.appInfo.isLocked || model.appInfo.isHidden) && !sharedModel.isHiddenAppUnlocked {
				guard try await LCUtils.authenticateUser() else { return }
			}
			let link = field("open-url").flatMap { Data(base64Encoded: $0) }.flatMap { String(data: $0, encoding: .utf8) }
			try await model.runApp(containerFolderName: profile, urlStr: link)
		} catch { message = ("Couldn’t Open", error.localizedDescription) }
	}

	/// A received package waiting for the user to confirm what it contains.
	struct Pending {
		let file: URL
		let review: ZagGuestInstaller.Review
		let reply: ZagReply?
		let title: String
		let detail: String
		let action: String
		var warn: Bool { review.change == .downgrade || review.change == .unknown }
	}

	private static var transferFolder: URL {
		FileManager.default.temporaryDirectory.appendingPathComponent("ZagTransfer", isDirectory: true)
	}

	private func installFile(_ url: URL) async {
		let scoped = url.startAccessingSecurityScopedResource()
		defer {
			if scoped { url.stopAccessingSecurityScopedResource() }
			ZagHostLibrary.recover()       // a package is single use, wherever iOS put it
		}
		let copy = Self.transferFolder.appendingPathComponent(UUID().uuidString + ".zagguest")
		do {
			try FileManager.default.createDirectory(at: Self.transferFolder, withIntermediateDirectories: true)
			try FileManager.default.copyItem(at: url, to: copy)
		} catch {
			message = ("Couldn’t Install", error.localizedDescription)
			return
		}
		confirm(copy)
	}

	private func receive(_ offer: ZagHandoff.Offer) async {
		let free = (try? Self.transferFolder.deletingLastPathComponent()
			.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage) ?? 0
		guard Int64(offer.size) * 2 < free else {
			resultURL = offer.reply.answer(["result": "failed"])
			message = ("Not Enough Space", "Installing needs about \(ByteCountFormatter.string(fromByteCount: Int64(offer.size) * 2, countStyle: .file)) of free space.")
			return
		}
		busy = "Receiving from Zag Store…"
		do {
			let file = try await ZagHandoff.fetch(offer, into: Self.transferFolder)
			busy = nil
			confirm(file, reply: offer.reply)
		} catch {
			resultURL = offer.reply.answer(["result": "failed"])
			busy = nil
			message = ("Couldn’t Install", error.localizedDescription)
		}
	}

	/// Shows what the package really contains (read from its manifest, not
	/// from the link that announced it) and installs only if confirmed.
	private func confirm(_ file: URL, reply: ZagReply? = nil) {
		do {
			let review = try ZagHostLibrary.installer.inspect(package: file)
			let manifest = review.manifest
			let name = (manifest.displayName?.isEmpty == false ? manifest.displayName! : manifest.bundleIdentifier)
				.filter { !$0.isNewline }.prefix(80)
			func label(_ version: String?, _ build: String?) -> String {
				"\(version ?? "?") (build \(build ?? "?"))".filter { !$0.isNewline }
			}
			let version = label(manifest.version, manifest.build)
			let previous = label(review.installedVersion, review.installedBuild)
			let action: String
			let detail: String
			switch review.change {
			case .downgrade, .unknown:
				action = review.change == .downgrade ? "Downgrade" : "Replace Anyway"
				let reason = review.change == .downgrade ? "This version is older." : "Version order is uncertain."
				detail = "\(reason) Older code may damage saved data. Back up each profile first.\n\(previous) → \(version)"
			case .replacement:
				action = "Install"
				detail = "Replaces \(previous) with \(version). Its data is kept."
			case .new:
				action = "Install"
				detail = "Version \(version), a new app with its own data."
			}
			pending = Pending(file: file, review: review, reply: reply, title: "\(action) \(name)?",
							  detail: "\(manifest.bundleIdentifier)\n\(detail)", action: action)
		} catch {
			try? FileManager.default.removeItem(at: file)
			resultURL = reply?.answer(["result": "failed"])
			message = ("Couldn’t Install", error.localizedDescription)
		}
	}

	private func discardPending() {
		guard let p = pending else { return }
		pending = nil
		try? FileManager.default.removeItem(at: p.file)
		if let target = p.reply?.answer(["result": "cancelled"]) { UIApplication.shared.open(target) }
	}

	private func install(_ p: Pending) async {
		busy = "Installing…"
		defer { busy = nil }
		do {
			let model = try await ZagHostLibrary.install(package: p.file, approved: p.review)
			await refresh()
			resultURL = p.reply?.answer(["result": "installed"])
			message = ("Installed", "\(model.appInfo.displayName() ?? "The app") \(model.appInfo.version() ?? "") is ready.")
		} catch {
			resultURL = p.reply?.answer(["result": "failed"])
			message = ("Couldn’t Install", error.localizedDescription)
		}
	}

	private func recoverNow(report: Bool) {
		ZagHostLibrary.recover()
		orphans = ZagHostLibrary.orphans()
		if report { message = ("Cleaned Up", "Temporary and interrupted transfers were removed. Installed apps and their data were not changed.") }
	}

	private func deleteOrphan(_ orphan: ZagHostLibrary.Orphan) {
		do { try ZagHostLibrary.deleteOrphan(orphan) } catch { message = ("Couldn’t Delete", error.localizedDescription) }
		orphans = ZagHostLibrary.orphans()
	}

	private func refresh() async {
		orphans = ZagHostLibrary.orphans()
		let targets = ZagHostLibrary.guests.map { model in
			(model.appInfo.relativeBundlePath ?? "", [LCPath.bundlePath.appendingPathComponent(model.appInfo.relativeBundlePath ?? "-")]
				+ model.uiContainers.map { LCPath.dataPath.appendingPathComponent($0.folderName) })
		}
		let computed = await Task.detached {
			Dictionary(targets.map { ($0.0, $0.1.reduce(Int64(0)) { $0 + ZagHostLibrary.size(of: $1) }) }, uniquingKeysWith: { a, _ in a })
		}.value
		sizes = computed
	}
}

struct ZagGuestRow: View {
	@ObservedObject var model: LCAppModel
	let size: Int64?

	var body: some View {
		HStack(spacing: 12) {
			ZagGuestIcon(model: model, side: 52)
			VStack(alignment: .leading, spacing: 2) {
				Text(model.appInfo.displayName() ?? "App").font(.headline)
				Text([model.appInfo.version(), size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) },
					  model.uiContainers.count > 1 ? "\(model.uiContainers.count) profiles" : nil]
					.compactMap { $0 }.joined(separator: ", "))
					.font(.subheadline).foregroundStyle(.secondary)
			}
		}
	}
}

struct ZagGuestIcon: View {
	let model: LCAppModel
	let side: CGFloat
	@Environment(\.colorScheme) private var appearance
	var body: some View {
		Image(uiImage: model.appInfo.iconIsDarkIcon(appearance == .dark) ?? model.appInfo.iconIsDarkIcon(false) ?? UIImage())
			.resizable().frame(width: side, height: side)
			.clipShape(RoundedRectangle(cornerRadius: side * 0.225, style: .continuous))
	}
}

struct ZagGuestDetailView: View {
	@ObservedObject var model: LCAppModel
	@Environment(\.dismiss) private var dismiss
	@State private var message: (title: String, text: String)?
	@State private var renaming: LCContainer?
	@State private var newName = ""
	@State private var confirmErase: LCContainer?
	@State private var confirmDelete: LCContainer?
	@State private var confirmRemove = false
	@State private var importing = false
	@State private var busy: String?
	@State private var profileSizes: [String: Int64] = [:]

	var body: some View {
		List {
			Section {
				HStack(spacing: 14) {
					ZagGuestIcon(model: model, side: 60)
					VStack(alignment: .leading, spacing: 3) {
						Text(model.appInfo.displayName() ?? "App").font(.title3.bold())
						Text("Version \(model.appInfo.version() ?? "?")").foregroundStyle(.secondary)
						Text(model.appInfo.bundleIdentifier() ?? "").font(.caption).foregroundStyle(.secondary)
					}
				}
				ZagPrimaryAction(title: "Open", symbol: "play.fill") {
					launch(model.uiDefaultDataFolder)
				}
				.listRowSeparator(.hidden)
			}

			Section {
				ForEach(model.uiContainers, id: \.folderName) { container in
					HStack {
						VStack(alignment: .leading) {
							Text(container.name)
							if let size = profileSizes[container.folderName] {
								Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file)).font(.caption).foregroundStyle(.secondary)
							}
						}
						Spacer()
						if container.folderName == model.uiDefaultDataFolder {
							Image(systemName: "checkmark").foregroundStyle(.tint).accessibilityLabel("Default profile")
						}
					}
					.contentShape(Rectangle())
					.contextMenu { profileActions(container) }
					.swipeActions { profileActions(container) }
				}
				ZagButton("New Profile", "plus") { addProfile() }
				ZagButton("Restore Backup…", "arrow.down.doc") { importing = true }
			} header: {
				Text("Data Profiles")
			} footer: {
				Text("The checked profile opens by default. Long-press a profile to open it, back it up, rename, erase or delete it. Profiles are separate folders inside Zag Containers, not separate iOS sandboxes.")
			}

			Section {
				Button("Remove App, Keep Data", role: .destructive) { remove(keepData: true) }
				Button("Remove App and All Data", role: .destructive) { confirmRemove = true }
			} footer: {
				Text("Kept data is attached again when you reinstall this app from Zag Store. To update the app, install the new version from Zag Store: its data is kept.")
			}
		}
		.navigationTitle(model.appInfo.displayName() ?? "App")
		.navigationBarTitleDisplayMode(.inline)
		.overlay {
			if let busy { ProgressView(busy).padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14)) }
		}
		.task { await loadSizes() }
		.fileImporter(isPresented: $importing, allowedContentTypes: [UTType(filenameExtension: ZagDataArchive.fileExtension) ?? .data, .data]) { result in
			if case .success(let url) = result { Task { await restore(url) } }
		}
		.alert("Rename Profile", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
			TextField("Name", text: $newName)
			Button("Rename") { if let c = renaming { ZagHostLibrary.rename(c, of: model, to: newName) }; renaming = nil }
			Button("Cancel", role: .cancel) { renaming = nil }
		}
		.alert("Erase this profile’s data?", isPresented: Binding(get: { confirmErase != nil }, set: { if !$0 { confirmErase = nil } })) {
			Button("Erase", role: .destructive) {
				if let c = confirmErase { run { try ZagHostLibrary.eraseProfile(c, of: model) } }
				confirmErase = nil
			}
			Button("Cancel", role: .cancel) { confirmErase = nil }
		} message: { Text("The app starts with empty data in this profile. This cannot be undone.") }
		.alert("Delete this profile?", isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } })) {
			Button("Delete", role: .destructive) {
				if let c = confirmDelete { run { try ZagHostLibrary.deleteProfile(c, of: model) } }
				confirmDelete = nil
			}
			Button("Cancel", role: .cancel) { confirmDelete = nil }
		} message: { Text("The profile and its data are deleted. This cannot be undone.") }
		.alert("Remove the app and all its data?", isPresented: $confirmRemove) {
			Button("Remove", role: .destructive) { remove(keepData: false) }
			Button("Cancel", role: .cancel) {}
		} message: { Text("Every profile of this app is deleted. Back up first if you want to keep anything.") }
		.alert(message?.title ?? "", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
			Button("OK") { message = nil }
		} message: { Text(message?.text ?? "") }
	}

	@ViewBuilder
	private func profileActions(_ container: LCContainer) -> some View {
		ZagButton("Open", "play") { launch(container.folderName) }
		if container.folderName != model.uiDefaultDataFolder {
			ZagButton("Make Default", "checkmark.circle") { ZagHostLibrary.makeDefault(container, of: model) }
		}
		ZagButton("Rename", "pencil") { newName = container.name; renaming = container }
		ZagButton("Back Up", "square.and.arrow.up") { Task { await backup(container) } }
		ZagButton("Erase Data", "eraser") { confirmErase = container }
		if model.uiContainers.count > 1 {
			ZagButton("Delete Profile", "trash", role: .destructive) { confirmDelete = container }
		}
	}

	private func run(_ body: () throws -> Void) {
		do { try body() } catch { message = ("Couldn’t Complete", error.localizedDescription) }
		Task { await loadSizes() }
	}

	private func launch(_ folder: String?) {
		Task {
			do { try await model.runApp(containerFolderName: folder) }
			catch { message = ("Couldn’t Open", error.localizedDescription) }
		}
	}

	private func addProfile() {
		run { _ = try ZagHostLibrary.addProfile(model, name: "Profile \(model.uiContainers.count + 1)") }
	}

	private func backup(_ container: LCContainer) async {
		busy = "Backing up…"
		do {
			let file = try await ZagHostLibrary.backup(container, of: model)
			busy = nil
			ZagShare.present(file)
		} catch {
			busy = nil
			message = ("Couldn’t Back Up", error.localizedDescription)
		}
	}

	private func restore(_ url: URL) async {
		busy = "Restoring…"
		do {
			let container = try await ZagHostLibrary.restore(url, to: model)
			busy = nil
			message = ("Restored", "The backup was added as the profile “\(container.name)”. Long-press it to make it the default.")
		} catch {
			busy = nil
			message = ("Couldn’t Restore", error.localizedDescription)
		}
		await loadSizes()
	}

	private func remove(keepData: Bool) {
		do {
			try ZagHostLibrary.remove(model, keepData: keepData)
			dismiss()
		} catch {
			message = ("Couldn’t Remove", error.localizedDescription)
		}
	}

	private func loadSizes() async {
		let folders = model.uiContainers.map(\.folderName)
		profileSizes = await Task.detached {
			Dictionary(folders.map { ($0, ZagHostLibrary.size(of: LCPath.dataPath.appendingPathComponent($0))) }, uniquingKeysWith: { a, _ in a })
		}.value
	}
}

@MainActor
enum ZagShare {
	static func present(_ file: URL) {
		guard let root = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first?.rootViewController else { return }
		var top = root
		while let next = top.presentedViewController { top = next }
		let controller = UIActivityViewController(activityItems: [file], applicationActivities: nil)
		controller.popoverPresentationController?.sourceView = top.view
		controller.popoverPresentationController?.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.midY, width: 1, height: 1)
		top.present(controller, animated: true)
	}
}

/// Button with a symbol, available on iOS 16.
struct ZagButton: View {
	let title: String
	let symbol: String
	var role: ButtonRole?
	let action: () -> Void
	init(_ title: String, _ symbol: String, role: ButtonRole? = nil, action: @escaping () -> Void) {
		self.title = title; self.symbol = symbol; self.role = role; self.action = action
	}
	var body: some View {
		Button(role: role, action: action) { Label(title, systemImage: symbol) }
	}
}

struct ZagValueRow: View {
	let title: String
	let value: String
	var body: some View {
		HStack { Text(title); Spacer(); Text(value).foregroundStyle(.secondary) }
	}
}
