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
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	@Environment(\.dismiss) private var dismiss
	@AppStorage("Feather.userTintColor") private var userTintColor: String = "#3F8EF7"
	@StateObject private var featured = ZagFeaturedSourcesStore.shared
	@StateObject private var recognizer = ZagSourceRecognizer()
	@FocusState private var fieldFocused: Bool
	@Environment(\.accessibilityReduceMotion) private var reduceMotion

	@State private var sourceURL = ""
	@State private var adding = false
	@State private var addError: String?
	/// The repository last added from its preview, shown as Added.
	@State private var addedPreview: ZagSourceRecognizer.Preview?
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

	// MARK: Recognition

	/// Inline status under the address; the preview card is shown separately.
	private var statusMessage: (text: String, symbol: String, isError: Bool)? {
		if let addError { return (addError, "exclamationmark.circle.fill", true) }
		switch recognizer.phase {
		case .invalid:
			return ("Enter a web address, such as https://example.com/apps.json.", "exclamationmark.circle.fill", true)
		case .unreachable(_, let reason):
			return (reason, "wifi.exclamationmark", true)
		case .alreadyAdded(let url, let name) where addedPreview?.url != url:
			return (name.map { "\u{201C}\($0)\u{201D} is already in Sources." } ?? "This repository is already in Sources.",
					"checkmark.circle.fill", false)
		default:
			return nil
		}
	}

	private var cardTransition: AnyTransition {
		reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)).combined(with: .scale(scale: 0.97, anchor: .top))
	}

	private func recognize() {
		addError = nil
		recognizer.update(sourceURL, addedURLs: addedURLs, addedIdentifiers: addedIdentifiers)
	}

	/// Every featured repository in the curated order (the store keeps it);
	/// added ones stay listed and show Added.
	private var featuredItems: [ZagFeaturedSourcesStore.Item] {
		featured.items
	}

	private func isAdded(_ item: ZagFeaturedSourcesStore.Item) -> Bool {
		addedIdentifiers.contains(item.id) || addedURLs.contains(ZagSourceRecognizer.normalized(item.url))
	}

	// MARK: Body

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		NavigationStack {
			Form {
				Section {
					urlField
					recognitionContent
				} header: {
					Text(verbatim: ZagAppLanguage.localized("Source URL"))
				} footer: {
					VStack(alignment: .leading, spacing: 8) {
						Text(verbatim: ZagAppLanguage.localized("AltStore compatible repositories are supported."))
						Link(destination: Self.repositoryGuide) {
							// Glyph and title close together, as one native link.
							HStack(spacing: 4) {
								Image(systemName: "arrow.up.right.square")
								Text(verbatim: ZagAppLanguage.localized("Creating a Repository"))
							}
							.font(.footnote.weight(.semibold))
						}
						.tint(tint)
					}
				}

				Section {
					featuredContent
				} header: {
					Text(verbatim: ZagAppLanguage.localized("Featured"))
				} footer: {
					if featured.phase == .offline || featured.phase == .failed, featured.items.contains(where: { $0.name != nil }) {
						Text(verbatim: featured.phase == .offline
							 ? ZagAppLanguage.localized("You're offline. Showing saved repository details.")
							 : ZagAppLanguage.localized("Showing saved repository details."))
					}
				}
			}
			.animation(reduceMotion ? .easeOut(duration: 0.2) : .spring(response: 0.38, dampingFraction: 0.86), value: recognizer.phase.key)
			.animation(.easeOut(duration: 0.2), value: statusMessage?.text)
			.animation(.easeOut(duration: 0.25), value: addedURLs)
			.navigationTitle(ZagAppLanguage.localized("Add Source"))
			.navigationBarTitleDisplayMode(.inline)
			.toolbar {
				ToolbarItem(placement: .topBarTrailing) {
					Button { dismiss() } label: {
						Image(systemName: "xmark")
					}
					.accessibilityLabel(ZagAppLanguage.localized("Close"))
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
			.onChange(of: sourceURL) { _ in recognize() }
			.onDisappear { recognizer.cancel() }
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
				.onSubmit {
					if case .recognized(let preview) = recognizer.phase { addRecognized(preview) }
				}
				.accessibilityLabel(ZagAppLanguage.localized("Source URL"))
			if !sourceURL.isEmpty {
				Button {
					sourceURL = ""
				} label: {
					Image(systemName: "xmark.circle.fill")
						.foregroundStyle(.tertiary)
				}
				.buttonStyle(.plain)
				.accessibilityLabel(ZagAppLanguage.localized("Clear"))
			}
		}
		.frame(minHeight: 30)
	}

	// MARK: Preview

	@ViewBuilder
	private var recognitionContent: some View {
		switch recognizer.phase {
		case .checking:
			featuredSkeleton
				.accessibilityLabel(ZagAppLanguage.localized("Checking repository"))
				.transition(cardTransition)
		case .recognized(let preview):
			previewCard(preview, added: false)
				.transition(cardTransition)
		case .alreadyAdded(let url, _) where addedPreview?.url == url:
			if let addedPreview { previewCard(addedPreview, added: true) }
		default:
			EmptyView()
		}
		if let message = statusMessage {
			HStack(alignment: .firstTextBaseline, spacing: 8) {
				Label(message.text, systemImage: message.symbol)
					.font(.footnote)
					.foregroundStyle(message.isError ? Color.red : Color.secondary)
					.frame(maxWidth: .infinity, alignment: .leading)
				if case .unreachable = recognizer.phase {
					Button(ZagAppLanguage.localized("Try Again")) {
						recognizer.retry(addedURLs: addedURLs, addedIdentifiers: addedIdentifiers)
					}
					.font(.footnote.weight(.semibold))
					.tint(tint)
					.buttonStyle(.borderless)
				}
			}
			.transition(.opacity)
		}
	}

	/// The recognised repository, laid out as a featured row so both read as
	/// one list; its own tint washes the row and colours Add when legible.
	private func previewCard(_ preview: ZagSourceRecognizer.Preview, added: Bool) -> some View {
		let repositoryTint = preview.repository.tintColor
		let pillTint = ZagSourceTint.accessible(repositoryTint)
		return HStack(spacing: 12) {
			LazyImage(url: preview.repository.currentIconURL) { state in
				if let image = state.image {
					image.appIconStyle(size: 62)
				} else {
					Image("App_Unknown").appIconStyle(size: 62)
				}
			}
			.frame(width: 62, height: 62)
			.accessibilityHidden(true)
			VStack(alignment: .leading, spacing: 2) {
				Text(preview.name)
					.zagContentTitleStyle()
					.lineLimit(1)
				Text(preview.detail ?? preview.url.host ?? preview.url.absoluteString)
					.font(.system(size: 15, weight: .regular))
					.foregroundStyle(Color(uiColor: .secondaryLabel))
					.lineLimit(2)
				Label(preview.appCount == 1 ? ZagAppLanguage.localized("1 App") : ZagAppLanguage.counted("{0} Apps", count: preview.appCount, fallback: ZagAppLanguage.formatted("\(preview.appCount) Apps")), systemImage: "square.stack.3d.up.fill")
					.font(.footnote)
					.foregroundStyle(Color(uiColor: .secondaryLabel))
					.padding(.top, 2)
				if preview.isUnencrypted {
					Label(ZagAppLanguage.localized("Not encrypted. Add only if you trust this source."), systemImage: "exclamationmark.shield.fill")
						.font(.footnote.weight(.medium))
						.foregroundStyle(.orange)
						.fixedSize(horizontal: false, vertical: true)
						.padding(.top, 2)
				}
			}
			.frame(maxWidth: .infinity, alignment: .leading)
			Group {
				if added {
					ZagActionPill(title: ZagAppLanguage.localized("Added")) {}
						.disabled(true)
						.accessibilityLabel(ZagAppLanguage.template("{0}, added", arguments: [String(describing: preview.name)]))
				} else {
					ZagActionPill(title: ZagAppLanguage.localized("Add"), showsProgress: adding,
								  backgroundColor: pillTint, foregroundColor: pillTint == nil ? nil : .white) {
						addRecognized(preview)
					}
					.disabled(adding)
					.accessibilityLabel(ZagAppLanguage.template("Add {0}", arguments: [String(describing: preview.name)]))
				}
			}
			.fixedSize()
			.layoutPriority(1)
			.transition(.opacity)
		}
		.padding(.vertical, 2)
		.accessibilityElement(children: .contain)
		.listRowBackground(
			ZStack {
				Color(uiColor: .secondarySystemGroupedBackground)
				(repositoryTint ?? tint).opacity(0.12)
			}
		)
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
					Text(verbatim: featured.phase == .offline ? ZagAppLanguage.localized("You're offline") : ZagAppLanguage.localized("Featured repositories are unavailable"))
						.font(.headline)
					Button(ZagAppLanguage.localized("Try Again")) { featured.refreshIfStale(force: true) }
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
					ZagActionPill(title: ZagAppLanguage.localized("Added")) {}
						.disabled(true)
						.accessibilityLabel(ZagAppLanguage.template("{0}, added", arguments: [String(describing: item.title)]))
				} else {
					ZagActionPill(title: ZagAppLanguage.localized("Add"), showsProgress: addingFeatured.contains(item.url)) {
						addFeatured(item)
					}
					.disabled(addingFeatured.contains(item.url))
					.accessibilityLabel(ZagAppLanguage.template("Add {0}", arguments: [String(describing: item.title)]))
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
		.accessibilityLabel(ZagAppLanguage.localized("Loading"))
	}

	// MARK: Adding

	private func reloadAdded() {
		let sources = Storage.shared.getSources()
		addedIdentifiers = Set(sources.compactMap(\.identifier))
		addedURLs = Set(sources.compactMap { $0.sourceURL.map(ZagSourceRecognizer.normalized) })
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

	/// Saves the previewed repository from the details already fetched, and
	/// hands them to Sources so it isn't downloaded a second time.
	private func addRecognized(_ preview: ZagSourceRecognizer.Preview) {
		guard !adding else { return }
		guard !Storage.shared.sourceExists(preview.identifier),
			  !addedURLs.contains(ZagSourceRecognizer.normalized(preview.url)) else {
			reloadAdded()
			recognizer.markAdded(preview)
			return
		}
		adding = true
		Storage.shared.addSource(preview.url, repository: preview.repository, id: preview.identifier) { error in
			adding = false
			if let error {
				addError = error.localizedDescription
				UINotificationFeedbackGenerator().notificationOccurred(.error)
				return
			}
			if let source = Storage.shared.getSources().first(where: { $0.identifier == preview.identifier }) {
				SourcesViewModel.shared.adoptFetchedRepository(preview.repository, metadata: preview.metadata, for: source)
			}
			UINotificationFeedbackGenerator().notificationOccurred(.success)
			addedPreview = preview
			recognizer.markAdded(preview)
			reloadAdded()
			Self.loadCatalogues()
		}
	}
}
