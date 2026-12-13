//
//  SourceAppsTableView.swift
//  Feather
//
//  Created by samara on 3.05.2025.
//

import SwiftUI
import AltSourceKit

private struct ZagGitHubHistoricalIPA: Hashable {
	let version: String
	let release: String
	let downloadURL: URL
}

private final class ZagGitHubHistoryResolver {
	static let shared = ZagGitHubHistoryResolver()
	private var cache: [String: [ZagGitHubHistoricalIPA]] = [:]
	private var loading = Set<String>()
	private var waiters: [String: [([ZagGitHubHistoricalIPA]) -> Void]] = [:]
	private let lock = NSLock()

	func cached(for app: ASRepository.App) -> [ZagGitHubHistoricalIPA] {
		let key = cacheKey(for: app)
		lock.lock(); defer { lock.unlock() }
		return cache[key] ?? []
	}

	func resolve(_ app: ASRepository.App, completion: @escaping ([ZagGitHubHistoricalIPA]) -> Void) {
		guard let repository = repositoryForHistory(of: app) else {
			DispatchQueue.main.async { completion([]) }
			return
		}
		let key = cacheKey(for: app)
		lock.lock()
		if let cached = cache[key] {
			lock.unlock()
			DispatchQueue.main.async { completion(cached) }
			return
		}
		waiters[key, default: []].append(completion)
		if loading.contains(key) { lock.unlock(); return }
		loading.insert(key)
		lock.unlock()

		resolveFromPublicGitHub(repository: repository, app: app) { items in
			self.finish(key: key, items: items)
		}
	}

	private func finish(key: String, items: [ZagGitHubHistoricalIPA]) {
		lock.lock()
		cache[key] = items
		loading.remove(key)
		let callbacks = waiters.removeValue(forKey: key) ?? []
		lock.unlock()
		DispatchQueue.main.async { callbacks.forEach { $0(items) } }
	}

	// GitHub's REST API is rate-limited by public IP and returned 403 on-device.
	// Public release HTML and expanded-assets fragments are not API endpoints, so
	// use them for anonymous history discovery without embedding a GitHub token.
	private func resolveFromPublicGitHub(repository: String, app: ASRepository.App, completion: @escaping ([ZagGitHubHistoricalIPA]) -> Void) {
		guard let url = URL(string: "https://github.com/\(repository)/releases") else {
			completion([]); return
		}
		var request = URLRequest(url: url)
		request.setValue("Mozilla/5.0 ZagStore", forHTTPHeaderField: "User-Agent")
		request.timeoutInterval = 15
		URLSession.shared.dataTask(with: request) { data, response, error in
			guard error == nil,
				(response as? HTTPURLResponse)?.statusCode == 200,
				let data,
				let html = String(data: data, encoding: .utf8)
			else { completion([]); return }

			let tags = self.releaseTags(in: html, repository: repository)
			guard !tags.isEmpty else { completion([]); return }

			let group = DispatchGroup()
			let resultLock = NSLock()
			var results: [ZagGitHubHistoricalIPA] = []
			for tag in tags.prefix(30) {
				guard let encoded = tag.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
					let assetsURL = URL(string: "https://github.com/\(repository)/releases/expanded_assets/\(encoded)")
				else { continue }
				group.enter()
				var assetRequest = URLRequest(url: assetsURL)
				assetRequest.setValue("Mozilla/5.0 ZagStore", forHTTPHeaderField: "User-Agent")
				assetRequest.timeoutInterval = 15
				URLSession.shared.dataTask(with: assetRequest) { assetData, assetResponse, _ in
					defer { group.leave() }
					guard (assetResponse as? HTTPURLResponse)?.statusCode == 200,
						let assetData,
						let fragment = String(data: assetData, encoding: .utf8)
					else { return }
					let found = self.parseAssetFragment(fragment, repository: repository, tag: tag, app: app)
					resultLock.lock(); results.append(contentsOf: found); resultLock.unlock()
				}.resume()
			}
			group.notify(queue: .global(qos: .userInitiated)) {
				var seen = Set<String>()
				completion(results.filter { seen.insert($0.version + "|" + $0.downloadURL.absoluteString).inserted })
			}
		}.resume()
	}

	private func releaseTags(in html: String, repository: String) -> [String] {
		let escapedRepo = NSRegularExpression.escapedPattern(for: repository)
		let pattern = #"/"# + escapedRepo + #"/releases/tag/([^"?#]+)"#
		guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
		var seen = Set<String>()
		return regex.matches(in: html, range: NSRange(html.startIndex..., in: html)).compactMap {
			guard let range = Range($0.range(at: 1), in: html) else { return nil }
			let tag = String(html[range]).removingPercentEncoding ?? String(html[range])
			return seen.insert(tag).inserted ? tag : nil
		}
	}

	private func parseAssetFragment(_ html: String, repository: String, tag: String, app: ASRepository.App) -> [ZagGitHubHistoricalIPA] {
		let escapedRepo = NSRegularExpression.escapedPattern(for: repository)
		let pattern = #"href="(/"# + escapedRepo + #"/releases/download/[^"]+\.ipa)"#
		guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
		let currentVersion = app.currentVersion
		let currentAsset = app.currentDownloadUrl?.lastPathComponent.removingPercentEncoding ?? ""
		let identityTokens = appIdentityTokens(app: app, currentAsset: currentAsset)
		return regex.matches(in: html, range: NSRange(html.startIndex..., in: html)).compactMap {
			guard let range = Range($0.range(at: 1), in: html) else { return nil }
			let path = String(html[range]).replacingOccurrences(of: "&amp;", with: "&")
			guard let url = URL(string: "https://github.com" + path) else { return nil }
			let name = url.lastPathComponent.removingPercentEncoding ?? url.lastPathComponent
			guard matchesApp(assetName: name, identityTokens: identityTokens),
				let version = bestVersion(in: name, currentVersion: currentVersion),
				version != currentVersion else { return nil }
			return ZagGitHubHistoricalIPA(version: version, release: tag, downloadURL: url)
		}
	}

	private func cacheKey(for app: ASRepository.App) -> String {
		(app.id ?? app.name ?? "") + "|" + (app.currentDownloadUrl?.absoluteString ?? "")
	}

	private func repositoryForHistory(of app: ASRepository.App) -> String? {
		if app.currentName.localizedCaseInsensitiveContains("YTKACE") { return "itzzace/ytkace" }
		let candidates = [app.currentDownloadUrl?.absoluteString, app.currentDescription, app.localizedDescription, app.description].compactMap { $0 }
		let text = candidates.joined(separator: "\n")
		if let repo = githubRepository(in: text) { return repo }
		let embeddedPattern = #"([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)/releases/download/"#
		if let regex = try? NSRegularExpression(pattern: embeddedPattern),
			let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
			let range = Range(match.range(at: 1), in: text) { return String(text[range]) }
		return nil
	}

	private func githubRepository(in text: String) -> String? {
		let pattern = #"https?://(?:www\.)?github\.com/([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)"#
		guard let regex = try? NSRegularExpression(pattern: pattern),
			let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
			let range = Range(match.range(at: 1), in: text) else { return nil }
		return String(text[range]).replacingOccurrences(of: ".git", with: "")
	}

	private func appIdentityTokens(app: ASRepository.App, currentAsset: String) -> [String] {
		var values = [app.currentName, app.name ?? "", currentAsset]
		if let id = app.id { values.append(id) }
		return values.flatMap { tokenize($0) }.filter { $0.count >= 4 }
	}

	private func tokenize(_ value: String) -> [String] {
		value.lowercased().replacingOccurrences(of: ".ipa", with: "")
			.components(separatedBy: CharacterSet.alphanumerics.inverted)
			.filter { !$0.isEmpty && versions(in: $0).isEmpty }
	}

	private func matchesApp(assetName: String, identityTokens: [String]) -> Bool {
		let assetTokens = Set(tokenize(assetName))
		guard !assetTokens.isEmpty else { return false }
		return identityTokens.contains { assetTokens.contains($0) }
	}

	private func bestVersion(in value: String, currentVersion: String?) -> String? {
		let found = versions(in: value)
		guard !found.isEmpty else { return nil }
		if let currentVersion, found.contains(currentVersion) { return currentVersion }
		if value.localizedCaseInsensitiveContains("YTKACE"),
			value.localizedCaseInsensitiveContains("YouTube"),
			let youtubeVersion = found.last { return youtubeVersion }
		return found.first
	}

	private func versions(in value: String) -> [String] {
		let regex = try? NSRegularExpression(pattern: #"\d+(?:\.\d+){1,3}"#)
		return regex?.matches(in: value, range: NSRange(value.startIndex..., in: value)).compactMap {
			Range($0.range, in: value).map { String(value[$0]) }
		} ?? []
	}
}

// MARK: - Representable
struct SourceAppsTableRepresentableView: UIViewRepresentable {
    @AppStorage("ZagStore.appLanguage") private var languagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var wordingRevision = 0
	var sources: [ASRepository]
	var repositoryName: String
	@Binding var searchText: String
	@Binding var sortOption: SourceAppsView.SortOption
	@Binding var sortAscending: Bool
	var onSelect: (SourceAppsView.SourceAppRoute) -> Void
	
	func makeUIView(context: Context) -> UITableView {
		let tableView = UITableView(frame: .zero, style: .plain)
		tableView.backgroundColor = .clear
		tableView.delegate = context.coordinator
		tableView.dataSource = context.coordinator
		tableView.register(UITableViewCell.self, forCellReuseIdentifier: "AppCell")
		tableView.register(UITableViewHeaderFooterView.self, forHeaderFooterViewReuseIdentifier: "SectionHeader")
		// Rows draw their own one-physical-pixel separator below.
		tableView.separatorStyle = .none
		tableView.sectionHeaderTopPadding = 0
		let footer = UIView(frame: CGRect(x: 0, y: 0, width: 1, height: ZagListLayout.pageBottomSpacing))
		footer.backgroundColor = .clear
		tableView.tableFooterView = footer
		
		if #available(iOS 17, *) {
			tableView.allowsSelection = true
		} else {
			tableView.allowsSelection = false
		}
		
		// Keep the repository heading in scrolling content, not a sticky section.
		let count = sources.reduce(0) { $0 + $1.apps.count }
		let news = sources.count == 1 ? sources.first?.news : nil
		let hasNews = !(news?.isEmpty ?? true)
		let headerHeight: CGFloat = 76 + (hasNews ? 161 : 0)
		let header = UIHostingController(rootView: VStack(spacing: 0) {
			ZagSectionHeader(title: repositoryName, count: count)
				.padding(.horizontal, ZagListLayout.horizontalInset)
				.frame(height: 76)
			if let news, !news.isEmpty {
				SourceNewsView(news: news).frame(height: 161)
			}
		})
		header.view.backgroundColor = .clear
		header.view.frame = CGRect(x: 0, y: 0, width: tableView.bounds.width, height: headerHeight)
		tableView.tableHeaderView = header.view

		tableView.alpha = 0
		
		UIView.transition(with: tableView,  duration: 0.5, options: [.transitionCrossDissolve], animations: {
			tableView.alpha = 1
		}, completion: nil)
		
		return tableView
	}
	
	func updateUIView(_ tableView: UITableView, context: Context) {
		context.coordinator.uiTableView = tableView
		
        let stamp = "\(languagePreference)|\(wordingRevision)"
        let languageChanged = context.coordinator.languageStamp != stamp
        context.coordinator.languageStamp = stamp
		let sourcesChanged = context.coordinator.sources != sources
		let searchChanged = context.coordinator.searchText != searchText
		let sortOptionChanged = context.coordinator.sortOption != sortOption
		let sortDirectionChanged = context.coordinator.sortAscending != sortAscending
		
		context.coordinator.sources = sources
		context.coordinator.searchText = searchText
		context.coordinator.sortOption = sortOption
		context.coordinator.sortAscending = sortAscending
		
		if sourcesChanged || searchChanged || sortOptionChanged || sortDirectionChanged || languageChanged {
			context.coordinator.invalidateCache()
		}
	}
	
	func makeCoordinator() -> Coordinator {
		Coordinator(
			sources: sources,
			searchText: searchText,
			sortOption: sortOption,
			sortAscending: sortAscending,
			onSelect: onSelect
		)
	}
}

// MARK: - Representable Extension: Coordinator
extension SourceAppsTableRepresentableView { class Coordinator: NSObject, UITableViewDataSource, UITableViewDelegate {
	var sources: [ASRepository]
	var searchText: String
	var sortOption: SourceAppsView.SortOption
	var sortAscending: Bool
	let onSelect: (SourceAppsView.SourceAppRoute) -> Void
	
	private var _groupedAppsByNameFirstLetter: [String: [(source: ASRepository, app: ASRepository.App)]] = [:]
	private var _groupedAppsByDate: [String: [(source: ASRepository, app: ASRepository.App)]] = [:]
	private var _sortedSectionTitles: [String] = []
	
	private var _cachedSortedApps: [(source: ASRepository, app: ASRepository.App)] = []
	weak var uiTableView: UITableView?
    var languageStamp: String?
	
	private var _allAppsWithSource: [(source: ASRepository, app: ASRepository.App)] {
		sources.flatMap { source in source.apps.map { (source: source, app: $0) } }
	}
	
	private var _sortedApps: [(source: ASRepository, app: ASRepository.App)] {
		if !_cachedSortedApps.isEmpty {
			return _cachedSortedApps
		}
		_cachedSortedApps = _calculateSortedApps()
		return _cachedSortedApps
	}
	
	init(
		sources: [ASRepository],
		searchText: String,
		sortOption: SourceAppsView.SortOption,
		sortAscending: Bool,
		onSelect: @escaping (SourceAppsView.SourceAppRoute) -> Void
	) {
		self.sources = sources
		self.searchText = searchText
		self.sortOption = sortOption
		self.sortAscending = sortAscending
		self.onSelect = onSelect
		super.init()
		
		if sortOption != .default {
			invalidateCache()
		}
	}
	
	private func _calculateSortedApps() -> [(source: ASRepository, app: ASRepository.App)] {
		let filtered = _allAppsWithSource.filter {
			searchText.isEmpty ||
			($0.app.id?.range(of: searchText, options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US")) != nil) ||
				($0.app.name?.localizedCaseInsensitiveContains(searchText) ?? false) ||
				($0.app.description?.localizedCaseInsensitiveContains(searchText) ?? false) ||
				($0.app.subtitle?.localizedCaseInsensitiveContains(searchText) ?? false) ||
				($0.app.localizedDescription?.localizedCaseInsensitiveContains(searchText) ?? false)
		}
		
		switch sortOption {
		case .default:
			_groupedAppsByDate = [:]
			_groupedAppsByNameFirstLetter = [:]
			_sortedSectionTitles = []
			return sortAscending ? filtered : filtered.reversed()
		case .date:
			let sorted = filtered.sorted {
				let d1 = $0.app.currentDate?.date ?? .distantPast
				let d2 = $1.app.currentDate?.date ?? .distantPast
				return sortAscending ? (d1 < d2) : (d1 > d2)
			}
			
			let formatter = DateFormatter()
			formatter.locale = ZagAppLanguage.current.locale
			formatter.setLocalizedDateFormatFromTemplate("yMMMMd")
			
			let grouped = Dictionary(grouping: sorted) {
				$0.app.currentDate?.date.stripTime() ?? .distantPast
			}
			
			let sortedDates = grouped.keys.sorted(by: { sortAscending ? $0 > $1 : $0 < $1 })
			
			_groupedAppsByDate = grouped.reduce(into: [:]) { result, pair in
				let key = formatter.string(from: pair.key)
				result[key] = pair.value
			}
			
			_sortedSectionTitles = sortedDates.map { formatter.string(from: $0) }
			return sorted
		case .name:
			let sorted = filtered.sorted {
				let n1 = $0.app.name ?? ""
				let n2 = $1.app.name ?? ""
				let comparison = n1.localizedCaseInsensitiveCompare(n2) == .orderedAscending
				return sortAscending ? comparison : !comparison
			}
			_groupedAppsByNameFirstLetter = Dictionary(grouping: sorted) {
				let first = $0.app.name?.trimmingCharacters(in: .whitespacesAndNewlines).first?.uppercased() ?? "#"
				return first.range(of: "[A-Z]", options: .regularExpression) != nil ? first : "#"
			}
			_sortedSectionTitles = _groupedAppsByNameFirstLetter.keys.sorted(by: {
				if $0 == "#" { return false }
				if $1 == "#" { return true }
				return sortAscending ? $0 < $1 : $0 > $1
			})
			return sorted
		}
	}
	
	func invalidateCache() {
		_cachedSortedApps = _calculateSortedApps()
		if let tableView = uiTableView {
			UIView.transition(with: tableView, duration: 0.3, options: [.transitionCrossDissolve], animations: {
				tableView.reloadData()
			})
		}
	}
	
	// MARK: TableView
	
	func numberOfSections(in tableView: UITableView) -> Int {
		switch sortOption {
		case .default: 1
		case .name, .date: _sortedSectionTitles.count
		}
	}
	
	func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
		switch sortOption {
		case .default: _sortedApps.count
		case .name: _groupedAppsByNameFirstLetter[_sortedSectionTitles[section]]?.count ?? 0
		case .date: _groupedAppsByDate[_sortedSectionTitles[section]]?.count ?? 0
		}
	}
	
	func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
		let cell = tableView.dequeueReusableCell(withIdentifier: "AppCell", for: indexPath)
		let entry: (source: ASRepository, app: ASRepository.App)
		switch sortOption {
		case .default: entry = _sortedApps[indexPath.row]
		case .name: entry = _groupedAppsByNameFirstLetter[_sortedSectionTitles[indexPath.section]]?[indexPath.row] ?? _sortedApps[indexPath.row]
		case .date: entry = _groupedAppsByDate[_sortedSectionTitles[indexPath.section]]?[indexPath.row] ?? _sortedApps[indexPath.row]
		}

		cell.backgroundColor = .clear
		cell.contentConfiguration = UIHostingConfiguration {
			SourceAppsCellView(
                source: entry.source,
                app: entry.app,
                showsSourceBadge: sources.count != 1
            )
				.frame(height: ZagListLayout.compactRowHeight)
				.overlay(alignment: .bottom) {
					if indexPath.row < tableView.numberOfRows(inSection: indexPath.section) - 1 {
						Rectangle()
							.fill(Color(uiColor: .separator))
							.frame(height: ZagListLayout.separatorHeight)
					.padding(.leading, ZagListLayout.separatorLeadingInset)
					}
				}
		}
		.margins(.vertical, 0)
		.margins(.horizontal, ZagListLayout.horizontalInset)
		.background(.clear)
		return cell
	}
	
	func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
		if #available(iOS 17, *) {
			tableView.deselectRow(at: indexPath, animated: true)
			
			let entry: (source: ASRepository, app: ASRepository.App)
			switch sortOption {
			case .default: entry = _sortedApps[indexPath.row]
			case .name: entry = _groupedAppsByNameFirstLetter[_sortedSectionTitles[indexPath.section]]?[indexPath.row] ?? _sortedApps[indexPath.row]
			case .date: entry = _groupedAppsByDate[_sortedSectionTitles[indexPath.section]]?[indexPath.row] ?? _sortedApps[indexPath.row]
			}
			
			onSelect(SourceAppsView.SourceAppRoute(source: entry.source, app: entry.app))
		}
	}
	
	func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
		let headerView = tableView.dequeueReusableHeaderFooterView(withIdentifier: "SectionHeader")
		let title: String
		
		switch sortOption {
		case .default: return nil
		case .name, .date: title = _sortedSectionTitles[section]
		}
		
		headerView?.backgroundView = UIView()
		headerView?.backgroundView?.backgroundColor = .clear
		headerView?.contentConfiguration = UIHostingConfiguration {
			HStack {
				Text(verbatim: title)
				Spacer()
			}
			.font(.headline)
			.padding(.vertical, 2)
		}
		.background(.clear)
		
		return headerView
	}
	
	func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat {
		sortOption == .default ? .leastNormalMagnitude : UITableView.automaticDimension
	}

	func sectionIndexTitles(for tableView: UITableView) -> [String]? {
		sortOption == .name ? _sortedSectionTitles : nil
	}
	
	func tableView(_ tableView: UITableView, sectionForSectionIndexTitle title: String, at index: Int) -> Int {
		_sortedSectionTitles.firstIndex(of: title) ?? 0
	}
	
	func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint) -> UIContextMenuConfiguration? {
		let entry: (source: ASRepository, app: ASRepository.App)
		switch sortOption {
		case .default: entry = _sortedApps[indexPath.row]
		case .name: entry = _groupedAppsByNameFirstLetter[_sortedSectionTitles[indexPath.section]]?[indexPath.row] ?? _sortedApps[indexPath.row]
		case .date: entry = _groupedAppsByDate[_sortedSectionTitles[indexPath.section]]?[indexPath.row] ?? _sortedApps[indexPath.row]
		}
		
		return UIContextMenuConfiguration(
			identifier: nil,
			previewProvider: nil
		) { _ in
			let versionsMenu = UIMenu(
				title: ZagAppLanguage.localized("Copy Download URLs"),
				image: UIImage(systemName: "list.bullet"),
				children: self._contextActions(for: entry.app, with: { version in
					UIPasteboard.general.string = version?.absoluteString
				}, image: UIImage(systemName: "doc.on.clipboard"))
			)
			
				let downloadsMenu = UIMenu(
				title: ZagAppLanguage.localized("Previous Versions"),
				image: UIImage(systemName: "square.and.arrow.down.on.square"),
				children: self._previousVersionElements(for: entry.app, source: entry.source)
			)
			
			return UIMenu(children: [downloadsMenu, versionsMenu])
		}
	}
	
	// MARK: Actions
	
	private func _previousVersionElements(
		for app: ASRepository.App,
		source: ASRepository
	) -> [UIMenuElement] {
		let declared = (app.versions ?? []).filter { version in
			// Keep same-marketing-version historical builds when their URL/build
			// differs from the current release.
			if version.version != app.currentVersion { return true }
			if version.downloadURL != app.currentDownloadUrl { return true }
			return version.build != app.currentAppVersion?.build
		}.map { version in
			let title = version.build.map { $0.isEmpty ? version.version : "\(version.version) (\($0))" } ?? version.version
			return UIAction(title: title, image: UIImage(systemName: "arrow.down")) { _ in
				if let url = version.downloadURL {
					DownloadManager.shared.startHistoricalDownload(
						from: url,
						source: source,
						app: app,
						version: version.version,
						build: version.build
					)
				}
			}
		}
		if !declared.isEmpty { return declared }

		// A context menu is snapshotted when it opens. Starting an async lookup
		// here and reloading the table cannot mutate that already-open menu.
		// UIDeferredMenuElement is UIKit's async menu API: it keeps Previous
		// Versions open while GitHub history resolves, then inserts the actions.
		let deferred = UIDeferredMenuElement.uncached { completion in
			ZagGitHubHistoryResolver.shared.resolve(app) { discovered in
				if discovered.isEmpty {
					completion([
						UIAction(title: ZagAppLanguage.localized("No previous versions found"), attributes: [.disabled]) { _ in }
					])
					return
				}

				completion(discovered.map { item in
					let suffix = item.release.isEmpty ? "" : " — \(item.release)"
					return UIAction(
						title: "\(item.version)\(suffix)",
						image: UIImage(systemName: "arrow.down")
					) { _ in
						DownloadManager.shared.startHistoricalDownload(
							from: item.downloadURL,
							source: source,
							app: app,
							version: item.version
						)
					}
				})
			}
		}
		return [deferred]
	}

	private func _contextActions(
		for app: ASRepository.App,
		with action: @escaping (URL?) -> Void,
		image: UIImage?
	) -> [UIAction] {
		if let versions = app.versions, !versions.isEmpty {
			return versions.map { version in
				let title: String
				if let build = version.build, !build.isEmpty {
					title = "\(version.version) (\(build))"
				} else {
					title = version.version
				}

				return UIAction(
					title: title,
					image: image
				) { _ in
					action(version.downloadURL)
				}
			}
		} else {
			return [
				UIAction(
					title: app.currentVersion ?? "",
					image: image
				) { _ in
					action(app.currentDownloadUrl)
				}
			]
		}
	}
}}
