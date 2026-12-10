import SwiftUI
import UIKit

// The Sources page's Your Sources card, in a page shaped like Sources: the
// real card and model, the page's toolbar arrangement (sort, health and
// refresh on the left, the VPN badge centred, add and the Avatar on the
// right) and its full-width search. The repository rows below are simple
// placeholders; they are not what this harness checks.

struct ZagSourcesPreviewPage: View {
	enum Mode { case many, one, loading, live, uneven }
	let mode: Mode
	@State private var entries: [ZagSourcesOverview.Entry] = []
	@State private var refreshing = false
	@State private var search = ""

	private static let repositories: [(String, String, String, UIColor, UIColor, Int, Color?)] = [
		("zag", "Zag Repo", "z.square.fill", .systemBlue, .systemIndigo, 640, Color(red: 0.2, green: 0.45, blue: 1)),
		("aurora", "Aurora Apps", "sparkles", .systemPink, .systemOrange, 412, Color(red: 1, green: 0.42, blue: 0.4)),
		("emu", "Emulation Hub", "gamecontroller.fill", .systemPurple, .systemIndigo, 118, nil),
		("tweaks", "Tweaked", "wand.and.stars", .systemTeal, .systemGreen, 76, Color(red: 0.1, green: 0.75, blue: 0.65)),
		("dev", "Dev Builds", "hammer.fill", .systemGray, .darkGray, 22, nil),
		("music", "Waveform Labs", "waveform", .systemOrange, .systemRed, 9, nil),
		("read", "Reader Picks", "book.fill", .systemBrown, .systemOrange, 7, nil),
	]

	var body: some View {
		NavigationStack {
			List {
				Section {
					Button {} label: {
						let overview = ZagSourcesOverview.make(entries)
						ZagSourcesOverviewCard(overview: overview, tints: tints, isRefreshing: refreshing)
					}
					.buttonStyle(ZagSourcesCardButtonStyle())
					.listRowSeparator(.hidden)
					.listRowBackground(Color.clear)
				}
				Section {
					ForEach(entries) { entry in
						HStack(spacing: 10) {
							RoundedRectangle(cornerRadius: 12, style: .continuous)
								.fill(Color.primary.opacity(0.08))
								.frame(width: 44, height: 44)
							Text(entry.name)
							Spacer()
							Text("placeholder row").font(.caption).foregroundStyle(.tertiary)
						}
						.listRowBackground(Color.clear)
					}
				} header: {
					Text("Repositories").font(.title3.weight(.bold)).foregroundStyle(.primary).textCase(nil)
				}
			}
			.listStyle(.plain)
			.navigationTitle("Sources")
			.searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always),
						prompt: Text("Repos, Apps, Games and More"))
			.toolbar {
				ToolbarItem(placement: .principal) { ZagLocalVPNToolbarStatus() }
				ToolbarItemGroup(placement: .topBarLeading) {
					Button {} label: { Image(systemName: "line.3.horizontal.decrease") }
					Button {} label: { Image(systemName: "checkmark.shield").font(.system(size: 19)) }
					Button {} label: { Image(systemName: "arrow.clockwise") }
				}
				ToolbarItemGroup(placement: .topBarTrailing) {
					Button {} label: { Image(systemName: "plus") }
					ZagProfileToolbarButton().padding(.trailing, -2)
				}
			}
			.tint(.primary)
		}
		.onAppear(perform: load)
	}

	private var tints: [String: Color] {
		Dictionary(uniqueKeysWithValues: Self.repositories.compactMap { repo in repo.6.map { (repo.0, $0) } })
	}

	private func load() {
		let remote = FileManager.default.temporaryDirectory.appendingPathComponent("ZagPreviewRemote", isDirectory: true)
		try? FileManager.default.createDirectory(at: remote, withIntermediateDirectories: true)
		let now = Date()
		var all: [ZagSourcesOverview.Entry] = []
		for (index, repo) in Self.repositories.enumerated() {
			ZagActivityPreviewData.icon(repo.2, repo.3, repo.4, to: remote.appendingPathComponent("repo-\(repo.0).png"))
			all.append(ZagSourcesOverview.Entry(
				id: repo.0, name: repo.1,
				iconURL: URL(string: "https://example.invalid/repo-\(repo.0).png"),
				appCount: mode == .loading ? nil : repo.5,
				lastUpdated: now.addingTimeInterval(-Double(index + 1) * 5400),
				isRefreshing: mode == .loading))
		}
		switch mode {
		case .one: entries = [all[0]]
		case .uneven:
			// The owner's device: 29,299 apps in 12 repositories.
			let counts = [18_314, 10_757, 210, 6, 4, 3, 2, 1, 1, 1, 0, 0]
			entries = counts.enumerated().map { index, count in
				let base = all[index % all.count]
				return ZagSourcesOverview.Entry(id: "\(base.id)-\(index)", name: index < all.count ? base.name : "\(base.name) \(index)",
												iconURL: base.iconURL, appCount: count, lastUpdated: base.lastUpdated)
			}
		case .loading:
			entries = all
			refreshing = true
		default: entries = all
		}
		guard mode == .live else { return }
		// Repositories finishing their refresh one after another: counts
		// change, a repository appears, the digits flip.
		var step = 0
		Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { _ in
			step += 1
			var next = entries
			let index = step % next.count
			let current = next[index]
			next[index] = ZagSourcesOverview.Entry(
				id: current.id, name: current.name, iconURL: current.iconURL,
				appCount: (current.appCount ?? 0) + [37, -12, 128, 5, -40, 64][step % 6],
				lastUpdated: Date(), isRefreshing: false)
			entries = next
		}
	}
}
