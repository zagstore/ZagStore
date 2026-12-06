//
//  SourcesAddView.swift
//  Zag Store
//
//  Created by samara on 1.05.2025.
//

import SwiftUI
import NimbleJSON
import AltSourceKit
import NukeUI

// MARK: - View

struct SourcesAddView: View {
	@Environment(\.dismiss) private var dismiss
	@AppStorage("Feather.userTintColor") private var userTintColor: String = "#3F8EF7"
	@StateObject private var featured = ZagFeaturedSourcesStore.shared
	@FocusState private var fieldFocused: Bool

	@State private var sourceURL = ""
	@State private var adding = false
	@State private var addError: String?
	@State private var addingFeatured: Set<URL> = []
	/// Repositories already in Sources, read once per change rather than per row.
	@State private var addedIdentifiers: Set<String> = []
	@State private var addedURLs: Set<String> = []

	/// The curated featured repositories, in display order. Only this list;
	/// repositories users have added are never affected by it.
	static let zagFeaturedSourceURLs: [URL] = [
		"https://repository.apptesters.org",
		"https://fastsign.dev/repo.json",
		"https://raw.githubusercontent.com/VortXTV/VortX/main/altstore/source.json",
		"https://github.com/chachillie/Flycast-iOS/raw/main/flycast-ios.json",
		"https://altstore.oatmealdome.me/",
		"https://xitrix.github.io/iTorrent/AltStore.json",
		"https://alt.getutm.app"
	].compactMap { URL(string: $0) }

	private static let repositoryGuide = URL(string: "https://faq.altstore.io/developers/make-a-source")!

	private var tint: Color { ZagWideGamutTint.color(hex: userTintColor) }

	// MARK: Validation

	private enum Entry: Equatable {
		case empty, invalid, alreadyAdded, valid(URL)
	}

	private var entry: Entry {
		let text = sourceURL.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !text.isEmpty else { return .empty }
		// A bare host gets https://, as Safari does.
		let candidate = text.contains("://") ? text : "https://" + text
		guard let url = URL(string: candidate), let scheme = url.scheme?.lowercased(),
			  scheme == "https" || scheme == "http",
			  let host = url.host, host.contains("."), !host.hasPrefix("."), !host.hasSuffix(".") else { return .invalid }
		return addedURLs.contains(Self.normalized(url)) ? .alreadyAdded : .valid(url)
	}

	private var validationMessage: (text: String, isError: Bool)? {
		if let addError { return (addError, true) }
		switch entry {
		case .invalid where !fieldFocused:
			return ("Enter a web address, such as https://example.com/apps.json.", true)
		case .alreadyAdded:
			return ("This repository is already in Sources.", false)
		default:
			return nil
		}
	}

	/// Every featured repository in the curated order (the store keeps it);
	/// added ones stay listed and show Added.
	private var featuredItems: [ZagFeaturedSourcesStore.Item] {
		featured.items
	}

	private func isAdded(_ item: ZagFeaturedSourcesStore.Item) -> Bool {
		addedIdentifiers.contains(item.id) || addedURLs.contains(Self.normalized(item.url))
	}

	private var entryIsAddable: Bool {
		if case .valid = entry { return !adding }
		return false
	}

	// MARK: Body

	var body: some View {
		NavigationStack {
			Form {
				Section {
					urlField
					if let message = validationMessage {
						Label(message.text, systemImage: message.isError ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
							.font(.footnote)
							.foregroundStyle(message.isError ? Color.red : Color.secondary)
							.transition(.opacity)
					}
				} header: {
					Text("Source URL")
				} footer: {
					VStack(alignment: .leading, spacing: 8) {
						Text("AltStore compatible repositories are supported.")
						Link(destination: Self.repositoryGuide) {
							// Glyph and title close together, as one native link.
							HStack(spacing: 4) {
								Image(systemName: "arrow.up.right.square")
								Text("Creating a Repository")
							}
							.font(.footnote.weight(.semibold))
						}
						.tint(tint)
					}
				}

				Section {
					featuredContent
				} header: {
					Text("Featured")
				} footer: {
					if featured.phase == .offline || featured.phase == .failed, featured.items.contains(where: { $0.name != nil }) {
						Text(featured.phase == .offline
							 ? "You're offline. Showing saved repository details."
							 : "Showing saved repository details.")
					}
				}
			}
			.animation(.easeOut(duration: 0.2), value: validationMessage?.text)
			.animation(.easeOut(duration: 0.25), value: addedURLs)
			.navigationTitle("Add Source")
			.navigationBarTitleDisplayMode(.inline)
			.toolbar {
				ToolbarItem(placement: .topBarLeading) {
					if adding {
						ProgressView()
					} else {
						Button("Add") { Task { await addEntered() } }
							.fontWeight(.semibold)
							.foregroundStyle(entryIsAddable ? tint : Color.secondary)
							.disabled(!entryIsAddable)
					}
				}
				ToolbarItem(placement: .topBarTrailing) {
					Button { dismiss() } label: {
						Image(systemName: "xmark")
					}
					.accessibilityLabel("Close")
				}
			}
			// Floats above the keyboard, centred, with a small gap; the system
			// keyboard toolbar can be neither inset nor centred.
			.safeAreaInset(edge: .bottom, spacing: 0) {
				if fieldFocused {
					ZagRepositoryKeyboardAccessory(tint: tint) { fieldFocused = false }
						.padding(.bottom, 8)
						.transition(.opacity.combined(with: .move(edge: .bottom)))
				}
			}
			.animation(.easeOut(duration: 0.2), value: fieldFocused)
			.onAppear {
				reloadAdded()
				featured.refreshIfStale()
			}
			.onChange(of: sourceURL) { _ in addError = nil }
		}
	}

	private var urlField: some View {
		HStack(spacing: 10) {
			Image(systemName: "link")
				.font(.system(size: 15, weight: .semibold))
				.foregroundStyle(.secondary)
				.accessibilityHidden(true)
			TextField("https://example.com/apps.json", text: $sourceURL)
				.keyboardType(.URL)
				.textContentType(.URL)
				.textInputAutocapitalization(.never)
				.autocorrectionDisabled()
				.submitLabel(.done)
				.focused($fieldFocused)
				.onSubmit { Task { await addEntered() } }
				.accessibilityLabel("Source URL")
			if !sourceURL.isEmpty {
				Button {
					sourceURL = ""
				} label: {
					Image(systemName: "xmark.circle.fill")
						.foregroundStyle(.tertiary)
				}
				.buttonStyle(.plain)
				.accessibilityLabel("Clear")
			}
		}
		.frame(minHeight: 30)
	}

	// MARK: Featured

	@ViewBuilder
	private var featuredContent: some View {
		let items = featuredItems
		// Only when neither saved nor bundled details exist.
		if items.allSatisfy({ $0.name == nil }) {
			if featured.phase == .refreshing {
				ForEach(0..<3, id: \.self) { _ in featuredSkeleton }
			} else {
				VStack(spacing: 10) {
					Image(systemName: featured.phase == .offline ? "wifi.slash" : "exclamationmark.icloud")
						.font(.system(size: 28, weight: .light))
						.foregroundStyle(.secondary)
					Text(featured.phase == .offline ? "You're offline" : "Featured repositories are unavailable")
						.font(.headline)
					Button("Try Again") { featured.refreshIfStale(force: true) }
						.tint(tint)
				}
				.frame(maxWidth: .infinity)
				.padding(.vertical, 16)
			}
		} else {
			ForEach(items) { item in
				featuredRow(item)
			}
		}
	}

	private func featuredRow(_ item: ZagFeaturedSourcesStore.Item) -> some View {
		let added = isAdded(item)
		return HStack(spacing: 12) {
			LazyImage(url: item.iconURL) { state in
				if let image = state.image {
					image.appIconStyle(size: 62)
				} else {
					Image("App_Unknown").appIconStyle(size: 62)
				}
			}
			.frame(width: 62, height: 62)
			.accessibilityHidden(true)
			VStack(alignment: .leading, spacing: 2) {
				Text(item.title)
					.zagContentTitleStyle()
					.lineLimit(1)
				Text(item.subtitle ?? item.url.absoluteString)
					.font(.system(size: 15, weight: .regular))
					.foregroundStyle(Color(uiColor: .secondaryLabel))
					.lineLimit(2)
			}
			.frame(maxWidth: .infinity, alignment: .leading)
			// The App Updates pill, as there: a fixed 88 pt pill that never
			// compresses, dimmed (disabled) once the repository is added.
			Group {
				if added {
					ZagActionPill(title: "Added") {}
						.disabled(true)
						.accessibilityLabel("\(item.title), added")
				} else {
					ZagActionPill(title: "Add", showsProgress: addingFeatured.contains(item.url)) {
						addFeatured(item)
					}
					.disabled(addingFeatured.contains(item.url))
					.accessibilityLabel("Add \(item.title)")
				}
			}
			.fixedSize()
			.layoutPriority(1)
			.transition(.opacity)
		}
		.padding(.vertical, 2)
	}

	private var featuredSkeleton: some View {
		HStack(spacing: 12) {
			RoundedRectangle(cornerRadius: 52 * 0.2337, style: .continuous)
				.fill(ZagSkeletonFill.element)
				.frame(width: 52, height: 52)
			VStack(alignment: .leading, spacing: 8) {
				Capsule().fill(ZagSkeletonFill.element).frame(width: 130, height: 12)
				Capsule().fill(ZagSkeletonFill.element).frame(width: 90, height: 10)
			}
			.frame(maxWidth: .infinity, alignment: .leading)
			Capsule().fill(ZagSkeletonFill.element).frame(width: 72, height: 32)
		}
		.padding(.vertical, 2)
		.zagShimmer()
		.accessibilityLabel("Loading")
	}

	// MARK: Adding

	private static func normalized(_ url: URL) -> String {
		var text = url.absoluteString.lowercased()
		while text.hasSuffix("/") { text.removeLast() }
		return text
	}

	private func reloadAdded() {
		let sources = Storage.shared.getSources()
		addedIdentifiers = Set(sources.compactMap(\.identifier))
		addedURLs = Set(sources.compactMap { $0.sourceURL.map(Self.normalized) })
	}

	/// A featured repository is saved from its known details, then loads
	/// through the normal repository pipeline.
	private func addFeatured(_ item: ZagFeaturedSourcesStore.Item) {
		guard !isAdded(item), !Storage.shared.sourceExists(item.id) else { reloadAdded(); return }
		addingFeatured.insert(item.url)
		Storage.shared.addSource(item.url, name: item.title, identifier: item.id, iconURL: item.iconURL) { error in
			addingFeatured.remove(item.url)
			if let error {
				UIAlertController.showAlertWithOk(title: "Couldn't Add Repository", message: error.localizedDescription)
			} else {
				UINotificationFeedbackGenerator().notificationOccurred(.success)
				Self.loadCatalogues()
			}
			reloadAdded()
		}
	}

	/// The loading Sources runs when this sheet closes (it fetches the
	/// repositories not loaded yet), started at once so an added repository's
	/// apps begin loading while the sheet is still open.
	static func loadCatalogues() {
		Task { @MainActor in
			await SourcesViewModel.shared.fetchSources(Storage.shared.getSources(), refresh: false)
		}
	}

	private func addEntered() async {
		guard case .valid(let url) = entry, !adding else { return }
		adding = true
		defer { adding = false }
		let result: Result<ASRepository, Error> = await withCheckedContinuation { continuation in
			NBFetchService().fetch(from: url) { (result: Result<ASRepository, Error>) in
				continuation.resume(returning: result)
			}
		}
		switch result {
		case .success(let repository):
			let id = repository.id ?? url.absoluteString
			guard !Storage.shared.sourceExists(id) else {
				addError = "This repository is already in Sources."
				return
			}
			let saved: Error? = await withCheckedContinuation { continuation in
				Storage.shared.addSource(url, repository: repository, id: id) { continuation.resume(returning: $0) }
			}
			if let saved {
				addError = saved.localizedDescription
			} else {
				UINotificationFeedbackGenerator().notificationOccurred(.success)
				dismiss()
			}
		case .failure:
			addError = "Zag Store couldn't read an AltStore-compatible repository at this address."
			UINotificationFeedbackGenerator().notificationOccurred(.error)
		}
	}
}
