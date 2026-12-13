//
//  SourcesView.swift
//  Zag Store
//
//  Created by samara on 10.04.2025.
//
import CoreData
import AltSourceKit
import SwiftUI
import NimbleViews
import UIKit
import UniformTypeIdentifiers
import Speech
import AVFoundation
// MARK: - Animated Zag Store Z (same geometry as the dock icon)
struct ZagSourcesAtomIcon: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

    @Environment(\.zagTranslationRevision)
    private var zagRuntimeTranslationRevision
    @AppStorage("Feather.userTintColor")
    private var themeColorHex: String = "#3F8EF7"

    var animated: Bool = false
    @State private var strokeProgress: CGFloat = 1

    var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

        let _ = zagRuntimeTranslationRevision
        ZStack {
            RoundedRectangle(cornerRadius: 62 * 0.2677, style: .continuous)
                .fill(ZagWideGamutTint.color(hex: themeColorHex))
                .overlay {
                    RoundedRectangle(cornerRadius: 62 * 0.2677, style: .continuous)
                        .stroke(Color.primary.opacity(0.16), lineWidth: 1)
                }

            // Identical coordinates and proportions to ZagSourcesTabIcon.image.
            Path { path in
                path.move(to: CGPoint(x: 5.1, y: 6.6))
                path.addLine(to: CGPoint(x: 24.7, y: 6.6))
                path.addLine(to: CGPoint(x: 5.1, y: 23.4))
                path.addLine(to: CGPoint(x: 24.7, y: 23.4))
            }
            .trim(from: 0, to: strokeProgress)
            .stroke(.white, style: StrokeStyle(lineWidth: 5.8, lineCap: .round, lineJoin: .round))
            // The path uses fixed 30-point coordinates. A larger frame alone
            // does not scale those coordinates and offsets the artwork.
            .frame(width: 30, height: 30)
            .scaleEffect(1.5, anchor: .center)
        }
        .frame(width: 62, height: 62)
        .task(id: animated) {
            guard animated else {
                withAnimation(.easeInOut(duration: 0.35)) { strokeProgress = 1 }
                return
            }
            strokeProgress = 1
            while !Task.isCancelled {
                withAnimation(.easeInOut(duration: 0.75)) { strokeProgress = 0 }
                try? await Task.sleep(for: .seconds(0.85))
                guard !Task.isCancelled else { break }
                withAnimation(.easeInOut(duration: 0.75)) { strokeProgress = 1 }
                try? await Task.sleep(for: .seconds(0.85))
            }
        }
    }
}

// MARK: - View
struct SourcesView: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	@Environment(\.horizontalSizeClass)
	private var horizontalSizeClass
	#if !NIGHTLY && !DEBUG
	@AppStorage("Feather.shouldStar")
	private var _shouldStar: Int = 0
	#endif
	@StateObject var viewModel =
		SourcesViewModel.shared
	@State private var _isAddingPresenting = false
	@State private var _showRepositoryHealth = false
	@State private var _addingSourceLoading = false
	@State private var _searchText = ""
	@State private var _dictationAvailable = false
	@FocusState private var _searchFieldFocused: Bool
	@State private var _isImportingRepositories = false
	@State private var _isImportingRepositoryFile = false
	@AppStorage("zagStore.sources.sortMode") private var _sortModeRaw = "default"
	@AppStorage("zagStore.sources.customOrder") private var _customOrderData = ""
	@State private var _isRearrangingRepositories = false
	@State private var _showAllRepositories = false
	@State private var _persistedSourcesRoute = ""
	@State private var _loadingAppsDotCount = 0
	@State private var _selectedSearchRoute:
		SourceAppsView.SourceAppRoute?
	@FetchRequest(
		entity: AltSource.entity(),
		sortDescriptors: [
			NSSortDescriptor(
				keyPath: \AltSource.name,
				ascending: true
			)
		],
		animation: .snappy
	)
	private var _sources:
		FetchedResults<AltSource>
	// MARK: - Search
	private var _trimmedSearchText: String {
		_searchText.trimmingCharacters(
			in: .whitespacesAndNewlines
		)
	}
	private var _isSearchingApps: Bool {
		_trimmedSearchText.count >= 2
	}
	private var _filteredSources: [AltSource] {
		guard !_trimmedSearchText.isEmpty else {
			return Array(_sources)
		}
		return _sources.filter {
			$0.name?.localizedCaseInsensitiveContains(
				_trimmedSearchText
			) ?? false
		}
	}
	private enum RepositorySortMode: String {
		case defaultOrder = "default"
		case nameAscending
		case nameDescending
		case lastUpdated
		case dateAdded
		case custom
	}
	private var _sortMode: RepositorySortMode {
		RepositorySortMode(rawValue: _sortModeRaw) ?? .defaultOrder
	}
	private var _customOrder: [String] {
		_customOrderData.split(separator: "\n").map(String.init)
	}
	private func _sourceKey(_ source: AltSource) -> String {
		source.identifier ?? source.sourceURL?.absoluteString ?? source.objectID.uriRepresentation().absoluteString
	}
	private func _lastUpdated(_ source: AltSource) -> Date {
		// Constant-time lookup; sorting must not rescan giant app arrays
		// during refresh-dot updates or the live numeric count animation.
		viewModel.rowMetadata(for: source)?.lastUpdated ?? .distantPast
	}
	private func _sorted(_ sources: [AltSource]) -> [AltSource] {
		switch _sortMode {
		case .defaultOrder:
			return sources
		case .nameAscending:
			return sources.sorted { ($0.name ?? "").localizedCaseInsensitiveCompare($1.name ?? "") == .orderedAscending }
		case .nameDescending:
			return sources.sorted { ($0.name ?? "").localizedCaseInsensitiveCompare($1.name ?? "") == .orderedDescending }
		case .lastUpdated:
			return sources.sorted { _lastUpdated($0) > _lastUpdated($1) }
		case .dateAdded:
			return sources.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
		case .custom:
			let order = Dictionary(uniqueKeysWithValues: _customOrder.enumerated().map { ($1, $0) })
			return sources.enumerated().sorted {
				let li = order[_sourceKey($0.element)] ?? (_customOrder.count + $0.offset)
				let ri = order[_sourceKey($1.element)] ?? (_customOrder.count + $1.offset)
				return li < ri
			}.map(\.element)
		}
	}
	private var _displayedSources: [AltSource] {
		_sorted(_filteredSources)
	}
	private func _selectSort(_ mode: RepositorySortMode) {
		_sortModeRaw = mode.rawValue
	}
	private func _beginRearranging() {
		var order = _customOrder
		for source in _sorted(Array(_sources)) {
			let key = _sourceKey(source)
			if !order.contains(key) { order.append(key) }
		}
		_customOrderData = order.joined(separator: "\n")
		_sortModeRaw = RepositorySortMode.custom.rawValue
		_isRearrangingRepositories = true
	}
	private func _moveRepositories(from offsets: IndexSet, to destination: Int) {
		var items = _displayedSources
		items.move(fromOffsets: offsets, toOffset: destination)
		_customOrderData = items.map(_sourceKey).joined(separator: "\n")
	}
	private func _finishReordering() {
		_isRearrangingRepositories = false
	}

	private var _matchingApps:
		[SourceAppsView.SourceAppRoute] {
		guard _isSearchingApps else {
			return []
		}
		var results:
			[SourceAppsView.SourceAppRoute] = []
		for source in _sources {
			guard
				let repository =
					viewModel.sources[source]
			else {
				continue
			}
			for app in repository.apps {
				guard
					app.currentName
						.localizedCaseInsensitiveContains(
							_trimmedSearchText
						)
				else {
					continue
				}
				results.append(
					SourceAppsView.SourceAppRoute(
						source: repository,
						app: app
					)
				)
			}
		}
		return results.sorted {
			$0.app.currentName
				.localizedCaseInsensitiveCompare(
					$1.app.currentName
				) == .orderedAscending
		}
	}
	private func _persistRepositoryRoute(_ source: AltSource) {
		_persistedSourcesRoute = "repository|" + _sourceKey(source)
	}

	private func _clearAllRepositoriesRouteIfNeeded() {
		guard !_showAllRepositories else { return }
		if _persistedSourcesRoute == "allRepositories" {
			_persistedSourcesRoute = ""
		}
	}

	// MARK: - Body
	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		NBNavigationView(ZagAppLanguage.localized("Sources")) {
			NBListAdaptable(transparentBackground: true) {
				Group {
				if _isSearchingApps {
					searchResultsContent
				} else {
					normalSourcesContent
				}
				}
				.listRowBackground(Color.clear)
			}
			.zagDockClearance()
			.zagWallpaperSurface()
			.toolbarBackground(.hidden, for: .navigationBar)
			.searchable(
				text: $_searchText,
				placement: .platform(),
				prompt: Text(verbatim: ZagAppLanguage.localized("Repos, Apps, Games and More"))
			)
			.modifier(
				ZagRepositorySearchFocusModifier(
					isFocused: $_searchFieldFocused
				)
			)
			.background {
				ZagNativeSearchMicInstaller(
					isAvailable: _dictationAvailable,
					action: _startDictationFromSearchMic,
					prompt: "Repos, Apps, Games and More",
					activePrompt: "Repos, Apps and More"
				)
				.frame(width: 0, height: 0)
			}
			.overlay {
				emptyState
			}
			.environment(\.editMode, .constant(_isRearrangingRepositories ? .active : .inactive))
			.toolbar {
				ToolbarItem(placement: .principal) {
					ZagLocalVPNToolbarStatus()
				}
				ToolbarItemGroup(
					placement: .topBarLeading
				) {
					repositoryMenu
						.foregroundStyle(.primary)
					Button {
						_showRepositoryHealth = true
					} label: {
						Image(systemName: "checkmark.shield")
								.font(.system(size: 19, weight: .regular))
						}
						.accessibilityLabel(ZagAppLanguage.localized("Repository Health"))
						.foregroundStyle(.primary)
				}
				ToolbarItemGroup(
					placement: .topBarTrailing
				) {
					addRepositoryButton
						.foregroundStyle(.primary)
					ZagProfileToolbarButton()
						.tint(.primary)
						// Fine-tune the trailing inset inside the shared toolbar capsule.
						.padding(.trailing, -2)
				}
			}

            .navigationDestinationIfAvailable(
                item: $_selectedSearchRoute
            ) { route in
                SourceAppsDetailView(
                    source: route.source,
                    app: route.app
                )
            }
			.refreshable {
				await viewModel.fetchSources(
					_sources,
					refresh: true
				)
			}
			.sheet(isPresented: $_showRepositoryHealth) {
				ZagRepositoryHealthView(
					sources: Array(_sources),
					loadedIDs: Set(_sources.filter { viewModel.sources[$0] != nil }.map(\.objectID)),
					isRefreshing: viewModel.isRefreshing
				)
			}
			.zagHidesProfileBadge(while: _isAddingPresenting)
			.sheet(
				isPresented: $_isAddingPresenting,
				onDismiss: {
					Task {
						await viewModel.fetchSources(
							_sources,
							refresh: false
						)
					}
				}
			) {
				SourcesAddView()
			}
			.sheet(
				isPresented:
					$_isImportingRepositoryFile
			) {
				FileImporterRepresentableView(
					allowedContentTypes: [
						UTType(
							filenameExtension: "zagrepos"
						) ?? .data,
						.json,
						.plainText
					],
					allowsMultipleSelection: false,
					onDocumentsPicked: { urls in
						handleRepositoryFileImport(
							.success(urls)
						)
					}
				)
				.ignoresSafeArea()
			}
		}
		.onAppear {
			_probeSystemDictation()
			if ZagStoreRouter.pendingRoute == .yourSources {
				_persistedSourcesRoute = "allRepositories"
				_showAllRepositories = true
				ZagStoreRouter.consume(.yourSources)
			}
		}
		.onReceive(NotificationCenter.default.publisher(for: .zagStoreRouteRequested)) { note in
			guard let route = note.object as? ZagStoreRoute, route == .yourSources else {
				return
			}
			_persistedSourcesRoute = "allRepositories"
			_showAllRepositories = true
			ZagStoreRouter.consume(.yourSources)
		}
		.onChange(of: _showAllRepositories) { isPresented in
			if !isPresented {
				_clearAllRepositoriesRouteIfNeeded()
			}
		}
		#if !NIGHTLY && !DEBUG
		.onAppear {
			guard _shouldStar < 6 else {
				return
			}
			_shouldStar += 1
			guard _shouldStar == 6 else {
				return
			}
			let github = UIAlertAction(
				title: ZagAppLanguage.localized("GitHub"),
				style: .default
			) { _ in
				UIApplication.open(
					"https://github.com/zagstore/ZagStore"
				)
			}
			let cancel = UIAlertAction(
				title: ZagAppLanguage.localized("Dismiss"),
				style: .cancel
			)
			UIAlertController.showAlert(
				title: ZagAppLanguage.template("Enjoying {0}?", arguments: [Bundle.main.name]),
				message: ZagAppLanguage.localized("Go to our GitHub and give us a star!"),
				actions: [
					github,
					cancel
				]
			)
		}
		#endif
	}
	private func _probeSystemDictation() {
        guard #available(iOS 17.0, *) else { return }
		guard let cls = NSClassFromString("UIDictationController") as? NSObject.Type,
			  cls.responds(to: NSSelectorFromString("sharedInstance")),
			  let controller = cls.perform(NSSelectorFromString("sharedInstance"))?.takeUnretainedValue() as? NSObject
		else {
			_dictationAvailable = false
			return
		}
		_dictationAvailable = controller.responds(to: NSSelectorFromString("startDictation"))
	}

	private func _startDictationFromSearchMic() {
        guard #available(iOS 17.0, *) else { return }
		_searchFieldFocused = true
		DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
			_startSystemDictation()
		}
	}

	private func _startSystemDictation() {
        guard #available(iOS 17.0, *) else { return }
		guard let cls = NSClassFromString("UIDictationController") as? NSObject.Type,
			  cls.responds(to: NSSelectorFromString("sharedInstance")),
			  let controller = cls.perform(NSSelectorFromString("sharedInstance"))?.takeUnretainedValue() as? NSObject
		else { return }

		let preheat = NSSelectorFromString("preheatIfNecessary")
		if controller.responds(to: preheat) { _ = controller.perform(preheat) }
		let start = NSSelectorFromString("startDictation")
		if controller.responds(to: start) { _ = controller.perform(start) }
	}

	// MARK: - Toolbar
	// MARK: Add Repository
	private var addRepositoryButton:
		some View {
		Button {
			_isAddingPresenting = true
		} label: {
			Image(systemName: "plus")
				.font(
					.system(
						size: 17,
						weight: .semibold
					)
				)
				.frame(
					width: 26,
					height: 22
				)
		}
		.disabled(_addingSourceLoading)
		.accessibilityLabel(
			ZagAppLanguage.localized("Add Repository")
		)
	}
	// MARK: Repository Menu
	/// Sort By, Import and Export, each a native submenu (as Apple Music
	/// arranges its library menu).
	@ViewBuilder
	private var repositoryMenu: some View {
		if _isRearrangingRepositories {
			Button {
				_finishReordering()
			} label: {
				Image(systemName: "checkmark")
					.font(.system(size: 19, weight: .semibold))
					.frame(width: 26, height: 22)
			}
			.accessibilityLabel(ZagAppLanguage.localized("Done Reordering"))
		} else {
			Menu {
				Menu {
					repositorySortOptions
				} label: {
					Label(ZagAppLanguage.localized("Sort By"), systemImage: "arrow.up.arrow.down")
				}
				Menu {
					Button {
						_isImportingRepositoryFile = true
					} label: {
						Label(ZagAppLanguage.localized("Import File"), systemImage: "doc.badge.plus")
					}
					Button {
						importRepositoriesFromClipboard()
					} label: {
						Label(ZagAppLanguage.localized("From Clipboard"), systemImage: "doc.on.clipboard")
					}
				} label: {
					Label(ZagAppLanguage.localized("Import"), systemImage: "square.and.arrow.down")
				}
				.disabled(_isImportingRepositories)
				Menu {
					Button {
						exportRepositoriesToFile()
					} label: {
						Label(ZagAppLanguage.localized("Export File"), systemImage: "doc.badge.arrow.up")
					}
					Button {
						RepositoryTransferManager.shared.copyRepositoriesToClipboard()
					} label: {
						Label(ZagAppLanguage.localized("To Clipboard"), systemImage: "doc.on.doc")
					}
				} label: {
					Label(ZagAppLanguage.localized("Export"), systemImage: "square.and.arrow.up")
				}
			} label: {
				ZStack {
					// An import in progress shows here, where it was started.
					if _isImportingRepositories {
						ProgressView()
							.controlSize(.regular)
					} else {
						ZagNavigationZSlidersGlyph()
					}
				}
				.frame(width: 26, height: 26)
			}
			.accessibilityLabel(ZagAppLanguage.localized("Repository Options"))
		}
	}

	@ViewBuilder
	private var repositorySortOptions: some View {
		Button { _selectSort(.defaultOrder) } label: {
			Label {
				Text(verbatim: ZagAppLanguage.localized("Default"))
			} icon: {
				Image(systemName: _sortMode == .defaultOrder ? "checkmark" : "ellipsis")
			}
		}
		Button { _selectSort(.nameAscending) } label: {
			Label {
				Text(verbatim: ZagAppLanguage.localized("Name (A–Z)"))
			} icon: {
				Image(systemName: _sortMode == .nameAscending ? "checkmark" : "chevron.down")
			}
		}
		Button { _selectSort(.nameDescending) } label: {
			Label {
				Text(verbatim: ZagAppLanguage.localized("Name (Z–A)"))
			} icon: {
				Image(systemName: _sortMode == .nameDescending ? "checkmark" : "chevron.up")
			}
		}
		Button { _selectSort(.lastUpdated) } label: {
			Label {
				Text(verbatim: ZagAppLanguage.localized("Last Updated"))
			} icon: {
				Image(systemName: _sortMode == .lastUpdated ? "checkmark" : "clock")
			}
		}
		Button { _selectSort(.dateAdded) } label: {
			Label {
				Text(verbatim: ZagAppLanguage.localized("Date Added"))
			} icon: {
				Image(systemName: _sortMode == .dateAdded ? "checkmark" : "calendar.badge.plus")
			}
		}
		Button { _selectSort(.custom) } label: {
			Label {
				Text(verbatim: ZagAppLanguage.localized("Custom"))
			} icon: {
				Image(systemName: _sortMode == .custom ? "checkmark" : "list.bullet")
			}
		}
		Divider()
		Button { _beginRearranging() } label: {
			Label(ZagAppLanguage.localized("Reorder"), systemImage: "arrow.up.arrow.down")
		}
	}

	// MARK: - Repository Transfer Actions
	private func importRepositoriesFromClipboard() {
		_isImportingRepositories = true
		RepositoryTransferManager.shared
			.importRepositories(
				from:
					UIPasteboard.general.string
			) { _ in
				_isImportingRepositories =
					false
				Task {
					await viewModel.fetchSources(
						_sources,
						refresh: true
					)
				}
			}
	}
	private func exportRepositoriesToFile() {
		guard
			let url =
				RepositoryTransferManager
					.shared
					.makeExportFile()
		else {
			return
		}
		presentRepositoryShareSheet(
			for: url
		)
	}
	@MainActor
	private func presentRepositoryShareSheet(
		for url: URL
	) {
		guard
			let scene = UIApplication.shared.connectedScenes
				.compactMap({ $0 as? UIWindowScene })
				.first(where: { $0.activationState == .foregroundActive }),
			let root = scene.windows.first(where: { $0.isKeyWindow })?.rootViewController
		else {
			return
		}

		var presenter = root
		while let presented = presenter.presentedViewController {
			presenter = presented
		}

		let controller = UIActivityViewController(
			activityItems: [url],
			applicationActivities: nil
		)

		if let popover = controller.popoverPresentationController {
			popover.sourceView = presenter.view
			popover.sourceRect = CGRect(
				x: presenter.view.bounds.midX,
				y: presenter.view.bounds.midY,
				width: 1,
				height: 1
			)
			popover.permittedArrowDirections = []
		}

		presenter.present(controller, animated: true)
	}

	private func handleRepositoryFileImport(
		_ result:
			Result<[URL], Error>
	) {
		switch result {
		case .success(let urls):
			guard let url = urls.first else {
				return
			}
			_isImportingRepositories = true
			RepositoryTransferManager.shared
				.importRepositories(
					fromFile: url
				) { _ in
					_isImportingRepositories =
						false
					Task {
						await viewModel
							.fetchSources(
								_sources,
								refresh: true
							)
					}
				}
		case .failure(let error):
			UIAlertController.showAlertWithOk(
				title: ZagAppLanguage.localized("Error"),
				message:
					error.localizedDescription
			)
		}
	}
	/// Your Sources: every repository in the list's order, with what the
	/// page has loaded for it. Constant time per repository (row metadata).
	private var _sourcesOverview: (overview: ZagSourcesOverview, tints: [String: Color]) {
		var tints: [String: Color] = [:]
		let entries = _sorted(Array(_sources)).map { source -> ZagSourcesOverview.Entry in
			let key = _sourceKey(source)
			let repository = viewModel.sources[source]
			let metadata = viewModel.rowMetadata(for: source)
			if let tint = repository?.tintColor { tints[key] = tint }
			return ZagSourcesOverview.Entry(
				id: key,
				name: source.name ?? ZagAppLanguage.localized("Unknown"),
				iconURL: source.iconURL,
				// The same figure as before: the loaded repository's apps.
				appCount: repository?.apps.count,
				lastUpdated: metadata?.lastUpdated,
				isRefreshing: source.sourceURL.map { viewModel.refreshingSourceURLs.contains($0.absoluteString) } ?? false)
		}
		let refresh = viewModel.lastRefreshSummary.map {
			ZagSourcesOverview.RefreshOutcome(missing: $0.missingCount, retained: $0.retainedCount)
		}
		return (ZagSourcesOverview.make(entries, refresh: refresh), tints)
	}

	// MARK: - Normal Sources
	@ViewBuilder
	private var normalSourcesContent:
		some View {
		if !_filteredSources.isEmpty {
			Section {
				Button {
					_persistedSourcesRoute = "allRepositories"
					_showAllRepositories = true
				} label: {
					let overview = _sourcesOverview
					ZagSourcesOverviewCard(overview: overview.overview, tints: overview.tints,
										   isRefreshing: viewModel.isRefreshing,
                                           catalogueAdditions: viewModel.catalogueAdditions)
				}
				.buttonStyle(ZagSourcesCardButtonStyle())
				.listRowSeparator(.hidden)
				.listRowBackground(Color.clear)
			}
			.navigationDestination(
				isPresented: $_showAllRepositories
			) {
				SourceAppsView(
					object: Array(_sources),
					viewModel: viewModel
				)
			}
			.listSectionSeparator(.hidden, edges: .all)
			Section {
				ZagRepositoriesHeader(
					count: _displayedSources.count
				)
				.listRowSeparator(.hidden)
					.listRowBackground(Color.clear)

				ForEach(
					Array(_displayedSources.enumerated()),
					id: \.element.id
				) { index, source in
					SourcesCellView(
						source: source,
						showsSeparator: index < _displayedSources.count - 1,
						repository:
							viewModel.sources[
								source
							],
						isRefreshing: source.sourceURL.map {
							viewModel.refreshingSourceURLs.contains($0.absoluteString)
						} ?? false,
						rowMetadata: viewModel.rowMetadata(for: source)
					)
					.listRowSeparator(.hidden)
					.moveDisabled(!_isRearrangingRepositories)
					.background {
						NavigationLink(
							isActive: Binding(
								get: {
									_persistedSourcesRoute ==
										"repository|" + _sourceKey(source)
								},
								set: { isActive in
									if isActive {
										_persistRepositoryRoute(source)
									} else if
										_persistedSourcesRoute ==
											"repository|" + _sourceKey(source)
									{
										_persistedSourcesRoute = ""
									}
								}
							)
						) {
							SourceAppsView(
								object: [
									source
								],
								viewModel:
									viewModel
							)
						} label: {
							EmptyView()
						}
						.opacity(0)
					}
				}
				.onMove(perform: _isRearrangingRepositories ? _moveRepositories : nil)
			}
		}
	}
	// MARK: - Global Search Results
	@ViewBuilder
	private var searchResultsContent:
		some View {
		if !_matchingApps.isEmpty {
			Section {
				HStack {
					Text(verbatim: ZagAppLanguage.localized("Apps"))
					Spacer()
					ZagCountBadge(count: _matchingApps.count)
				}
				.listRowSeparator(.hidden)
					.listRowBackground(Color.clear)

				ForEach(
					_matchingApps
				) { route in
					Button {
						_selectedSearchRoute =
							route
					} label: {
						SourceAppsCellView(
							source:
								route.source,
							app:
								route.app
						)
					}
					.buttonStyle(.plain)
				}
			}
		}
		if !_filteredSources.isEmpty {
			Section {
				ZagRepositoriesHeader(
					count: _displayedSources.count
				)
				.listRowSeparator(.hidden)
					.listRowBackground(Color.clear)

				ForEach(
					Array(_displayedSources.enumerated()),
					id: \.element.id
				) { index, source in
					SourcesCellView(
						source: source,
						showsSeparator: index < _displayedSources.count - 1,
						repository:
							viewModel.sources[
								source
							],
						isRefreshing: viewModel.isRefreshing
					)
					.listRowSeparator(.hidden)
					.background {
						NavigationLink(
							isActive: Binding(
								get: {
									_persistedSourcesRoute ==
										"repository|" + _sourceKey(source)
								},
								set: { isActive in
									if isActive {
										_persistRepositoryRoute(source)
									} else if
										_persistedSourcesRoute ==
											"repository|" + _sourceKey(source)
									{
										_persistedSourcesRoute = ""
									}
								}
							)
						) {
							SourceAppsView(
								object: [
									source
								],
								viewModel:
									viewModel
							)
						} label: {
							EmptyView()
						}
						.opacity(0)
					}
				}
			}
		}
	}
	// MARK: - Empty State
	@ViewBuilder
	private var emptyState: some View {
		if _sources.isEmpty {
			if #available(iOS 17, *) {
				ContentUnavailableView {
					VStack(spacing: 8) {
						Image(systemName: "atom")
							.font(.system(size: 40, weight: .regular))
						Text(verbatim: ZagAppLanguage.localized("No Repositories"))
							.font(.title3.weight(.semibold))
					}
				} description: {
					Text(ZagAppLanguage.localized("Get started by adding your first repository.")
					)
				} actions: {
					Button {
						_isAddingPresenting =
							true
					} label: {
						ZagActionPill(title: ZagAppLanguage.localized("Add Source"), width: nil) {
							_isAddingPresenting = true
						}
					}
				}
			}
		} else if
			_isSearchingApps &&
			_matchingApps.isEmpty &&
			_filteredSources.isEmpty
		{
			if #available(iOS 17, *) {
				ContentUnavailableView.search(
					text:
						_trimmedSearchText
				)
			}
		}
	}
}
// MARK: - Zag Store Liquid Glass Search

struct ZagLiquidGlassSearchBar: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	@Binding var text: String
	@Binding var isActive: Bool
	var isPinned: Bool = false
	var prompt: String = "Repos, Apps, Games and More"
	var activePrompt: String? = "Repos, Apps and More"
    // Optional native dictation hook for pinned search bars in internal pages.
    // Existing Apps/Sources usages retain the speech-recogniser fallback.
    var onMicTap: (() -> Void)? = nil

	@Environment(\.scenePhase)
	private var scenePhase

	@FocusState
	private var isFocused: Bool

	@StateObject
	private var speech = ZagSpeechRecognizer()

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		// Avoid reserving the close-button gap while search is inactive.
		HStack(spacing: isActive ? 10 : 0) {
			HStack(spacing: 10) {
				Image(systemName: "magnifyingglass")
					.font(.system(size: 16, weight: .regular))
					.foregroundStyle(.primary)

				ZStack(alignment: .leading) {
					if text.isEmpty {
						Text(isActive ? (activePrompt ?? prompt) : prompt)
							.font(.system(size: 19, weight: .semibold))
							.foregroundStyle(Color(uiColor: .placeholderText))
							.lineLimit(1)
							.allowsHitTesting(false)
					}

					TextField("", text: $text)
						.focused($isFocused)
						.textInputAutocapitalization(.never)
						.autocorrectionDisabled()
						.submitLabel(.search)
				}

				Button {
					if let onMicTap {
                        isActive = true
                        isFocused = true
                        onMicTap()
                    } else if speech.isListening {
						speech.stop()
					} else {
						isActive = true
						isFocused = true
						speech.start { transcript in
							text = transcript
						}
					}
				} label: {
					Image(
						systemName:
							speech.isListening
								? "waveform"
								: "mic.fill"
					)
					.font(.system(size: 21, weight: .regular))
					.foregroundStyle(.primary)
					.frame(width: 28, height: 28)
				}
				.buttonStyle(.plain)
				.accessibilityLabel(
					speech.isListening
						? ZagAppLanguage.localized("Stop Dictation")
						: ZagAppLanguage.localized("Start Dictation")
				)

				if isActive && !text.isEmpty {
					Button {
						text = ""
					} label: {
						Image(systemName: "xmark.circle.fill")
							.font(.system(size: 17))
							.foregroundStyle(.secondary)
					}
					.buttonStyle(.plain)
					.accessibilityLabel(ZagAppLanguage.localized("Clear Search"))
				}
			}
			.padding(.horizontal, 16)
			.frame(height: 50)
			.zagSearchBackground(isGlass: isActive || isPinned)

			Button {
				closeSearch()
			} label: {
				Image(systemName: "xmark")
					.font(.system(size: 22, weight: .semibold))
					.foregroundStyle(Color.white)
					.frame(width: 50, height: 50)
					.zagSearchGlass()
			}
			.buttonStyle(.plain)
			.accessibilityLabel(ZagAppLanguage.localized("Close Search"))
			.frame(width: isActive ? 50 : 0, alignment: .trailing)
			.opacity(isActive ? 1 : 0)
			.scaleEffect(isActive ? 1 : 0.86, anchor: .trailing)
			.clipped()
			.allowsHitTesting(isActive)
		}
		.animation(
			.interpolatingSpring(stiffness: 300, damping: 30),
			value: isActive
		)
		.onChange(of: isFocused) { focused in
			if focused {
				isActive = true
			}
		}
		.onChange(of: isActive) { active in
			if !active {
				isFocused = false
				speech.stop()
			}
		}
		.onChange(of: scenePhase) { phase in
			if phase != .active {
				speech.stop()
				isFocused = false
				isActive = false
			}
		}
		.onDisappear {
			speech.stop()
			isFocused = false
			isActive = false
		}
	}

	private func closeSearch() {
		speech.stop()
		isFocused = false
		isActive = false
	}
}

private struct ZagSearchPinTrackingModifier: ViewModifier {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Binding var isPinned: Bool

	@ViewBuilder
	func body(content: Content) -> some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		if #available(iOS 18.0, *) {
			content.onScrollGeometryChange(
				for: Bool.self,
				of: { geometry in
					geometry.contentOffset.y + geometry.contentInsets.top >= 48
				},
				action: { _, pinned in
					if isPinned != pinned {
						withAnimation(.snappy(duration: 0.25)) {
							isPinned = pinned
						}
					}
				}
			)
		} else {
			content
		}
	}
}

extension View {
	func zagTrackSearchPin(_ isPinned: Binding<Bool>) -> some View {
		modifier(ZagSearchPinTrackingModifier(isPinned: isPinned))
	}

	@ViewBuilder
	func zagSearchBackground(isGlass: Bool) -> some View {
		if isGlass {
			self.zagSearchGlass()
		} else {
			self
				.background(
					Color(
						uiColor: UITraitCollection.current.userInterfaceStyle == .dark
							? UIColor.systemGray6
							: UIColor.systemGray6
					),
					in: Capsule()
				)
		}
	}

	@ViewBuilder
	func zagSearchGlass() -> some View {
		if #available(iOS 26.0, *) {
			self.glassEffect(
				.regular.interactive(),
				in: Capsule()
			)
		} else {
			self
				.background(
					.ultraThinMaterial,
					in: Capsule()
				)
				.overlay {
					Capsule()
						.strokeBorder(
							Color.primary.opacity(0.08),
							lineWidth: 0.5
						)
				}
		}
	}
}

@MainActor
final class ZagSpeechRecognizer: ObservableObject {
	@Published private(set)
	var isListening = false

	private let recognizer = SFSpeechRecognizer()
	private var request:
		SFSpeechAudioBufferRecognitionRequest?
	private var recognitionTask:
		SFSpeechRecognitionTask?
	private let audioEngine = AVAudioEngine()
	private var transcriptHandler: ((String) -> Void)?
	private var silenceTask: Task<Void, Never>?

	func start(
		onTranscript: @escaping (String) -> Void
	) {
		if isListening {
			stop()
			return
		}

		transcriptHandler = onTranscript

		SFSpeechRecognizer.requestAuthorization { status in
			Task { @MainActor in
				guard status == .authorized else {
					self.stop()
					return
				}

				AVAudioSession.sharedInstance()
					.requestRecordPermission { granted in
						Task { @MainActor in
							guard granted else {
								self.stop()
								return
							}

							self.beginRecognition()
						}
					}
			}
		}
	}

	private func beginRecognition() {
		stopAudioOnly()

		guard
			let recognizer,
			recognizer.isAvailable
		else {
			return
		}

		let session = AVAudioSession.sharedInstance()

		do {
			try session.setCategory(
				.record,
				mode: .measurement,
				options: .duckOthers
			)
			try session.setActive(
				true,
				options: .notifyOthersOnDeactivation
			)

			let request =
				SFSpeechAudioBufferRecognitionRequest()

			request.shouldReportPartialResults = true
			self.request = request

			let input = audioEngine.inputNode
			let format = input.outputFormat(forBus: 0)

			input.removeTap(onBus: 0)
			input.installTap(
				onBus: 0,
				bufferSize: 1024,
				format: format
			) { buffer, _ in
				request.append(buffer)
			}

			recognitionTask = recognizer
				.recognitionTask(with: request) {
					[weak self] result, error in

					guard let self else {
						return
					}

					Task { @MainActor in
						if let result {
							self.transcriptHandler?(
								result.bestTranscription
									.formattedString
							)

							self.scheduleSilenceStop()
						}

						if error != nil ||
							result?.isFinal == true {
							self.stop()
						}
					}
				}

			audioEngine.prepare()
			try audioEngine.start()
			isListening = true

			scheduleInitialTimeout()
		} catch {
			stop()
		}
	}

	private func scheduleInitialTimeout() {
		silenceTask?.cancel()
		silenceTask = Task { [weak self] in
			try? await Task.sleep(
				for: .seconds(8)
			)

			guard !Task.isCancelled else {
				return
			}

			await MainActor.run {
				self?.stop()
			}
		}
	}

	private func scheduleSilenceStop() {
		silenceTask?.cancel()
		silenceTask = Task { [weak self] in
			try? await Task.sleep(
				for: .seconds(1.8)
			)

			guard !Task.isCancelled else {
				return
			}

			await MainActor.run {
				self?.stop()
			}
		}
	}

	private func stopAudioOnly() {
		silenceTask?.cancel()
		silenceTask = nil

		if audioEngine.isRunning {
			audioEngine.stop()
		}

		audioEngine.inputNode.removeTap(
			onBus: 0
		)

		request?.endAudio()
		recognitionTask?.cancel()
		recognitionTask = nil
		request = nil
		isListening = false

		try? AVAudioSession.sharedInstance()
			.setActive(
				false,
				options: .notifyOthersOnDeactivation
			)
	}

	func stop() {
		stopAudioOnly()
	}
}

// MARK: - Repository Count Header
private struct ZagRepositoriesHeader:
	View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	let count: Int
	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		ZagSectionHeader(
			title: ZagAppLanguage.localized("Repositories"),
			count: count
		)
	}
}


// MARK: - Repository Health
private struct ZagRepositoryHealthView: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

    @Environment(\.zagTranslationRevision)
    private var zagRuntimeTranslationRevision
    @AppStorage("Feather.userTintColor") private var themeColorHex = "#3F8EF7"
    @Environment(\.dismiss) private var dismiss
    let sources: [AltSource]
    let loadedIDs: Set<NSManagedObjectID>
    let isRefreshing: Bool

    var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

        let _ = zagRuntimeTranslationRevision
        NavigationStack {
            List {
                Section(ZagAppLanguage.localized("Overview")) {
                    LabeledContent {
                        countBadge(sources.count)
                    } label: {
                        Label(ZagAppLanguage.localized("Configured repositories"), systemImage: "square.stack.3d.up")
                    }
                    LabeledContent {
                        countBadge(loadedIDs.count)
                    } label: {
                        Label(ZagAppLanguage.localized("Loaded repositories"), systemImage: "checkmark.circle")
                    }
                    LabeledContent {
                        countBadge(sources.count - loadedIDs.count)
                    } label: {
                        Label(ZagAppLanguage.localized("Not loaded"), systemImage: "questionmark.circle")
                    }
                    if isRefreshing {
                        Label(ZagAppLanguage.localized("Refreshing repositories…"), systemImage: "arrow.clockwise")
                    }
                }
                Section(ZagAppLanguage.localized("Repositories")) {
                    ForEach(sources, id: \.objectID) { source in
                        repositoryRow(source)
                    }
                }
                Section(ZagAppLanguage.localized("Performance")) {
                    NavigationLink {
                        ZagRepositoryPerformanceView(showsLargeTitle: false)
                    } label: {
                        Label(ZagAppLanguage.localized("Repository Performance"), systemImage: "speedometer")
                    }
                }
            }
            .navigationTitle(ZagAppLanguage.localized("Repository Health"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel(ZagAppLanguage.localized("Close"))
                }
            }
        }
    }

    private func countBadge(_ count: Int) -> some View {
        Text(count.formatted())
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(ZagWideGamutTint.color(hex: themeColorHex))
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(ZagWideGamutTint.color(hex: themeColorHex).opacity(0.14), in: Capsule())
            .overlay {
                Capsule()
                    .strokeBorder(ZagWideGamutTint.color(hex: themeColorHex).opacity(0.5), lineWidth: 1)
            }
            .accessibilityLabel(ZagAppLanguage.counted("{0} repositories", count: count, fallback: ZagAppLanguage.formatted("\(count) repositories")))
    }

    private func repositoryRow(_ source: AltSource) -> some View {
        let loaded = loadedIDs.contains(source.objectID)
        return HStack(spacing: 12) {
            Image(systemName: loaded ? "checkmark.circle.fill" : "questionmark.circle")
                .font(.system(size: 20, weight: .regular))
                .frame(width: 28, height: 28)
                .foregroundStyle(loaded ? Color.green : Color.secondary)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: source.name ?? ZagAppLanguage.localized("Unnamed Repository"))
                Text(verbatim: loaded ? ZagAppLanguage.localized("Repository data available") : ZagAppLanguage.localized("Not loaded in this session"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
