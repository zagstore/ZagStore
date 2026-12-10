import Foundation

/// What the Sources page's "Your Sources" card shows, from the page's own
/// state: the repositories, how many apps each has loaded, which are being
/// refreshed and what the last refresh found. Nothing is fetched for it.
struct ZagSourcesOverview: Equatable, Sendable {
	struct Entry: Equatable, Sendable, Identifiable {
		let id: String
		let name: String
		let iconURL: URL?
		/// Apps in the repository's loaded data; nil until it has loaded.
		let appCount: Int?
		/// The newest release date among its apps.
		var lastUpdated: Date? = nil
		var isRefreshing = false
	}

	/// One repository's share of all loaded apps, for the spectrum.
	struct Share: Equatable, Sendable, Identifiable {
		let id: String
		let fraction: Double
	}

	/// What the last refresh found (`ZagRepositoryRefreshSummary`).
	struct RefreshOutcome: Equatable, Sendable {
		var missing = 0
		var retained = 0
	}

	enum Status: Equatable, Sendable {
		/// Repositories are being read: how many still, of how many.
		case refreshing(remaining: Int, of: Int)
		/// Nothing has loaded yet.
		case loading
		/// The last refresh couldn't load some, or used saved copies.
		case incomplete(missing: Int, retained: Int)
		/// Every repository has its data.
		case ready(repositories: Int, newest: Date?)
	}

	let entries: [Entry]
	let totalApps: Int
	let loadedCount: Int
	/// Largest first; repositories without apps are left out.
	let shares: [Share]
	let status: Status

	/// The repositories the card names, and what the rest add up to.
	func legend(limit: Int) -> (named: [Entry], others: Int, otherApps: Int) {
		let ranked = Self.ranked(entries)
		let named = Array(ranked.prefix(limit))
		let rest = ranked.dropFirst(limit)
		return (named, rest.count, rest.reduce(0) { $0 + ($1.appCount ?? 0) })
	}

	/// One segment of the spectrum: where it starts and how wide it is.
	struct Segment: Equatable, Sendable {
		let x: Double
		let width: Double
	}

	/// Lays the spectrum out in exactly `width`: the gaps come out first,
	/// each share gets its proportion of what remains, and a share too small
	/// to see gets `minimum` with the difference taken from the larger ones.
	/// When there isn't room for every minimum, the minimum shrinks to an
	/// equal split. The segments and gaps never add up to more than `width`.
	static func segments(_ fractions: [Double], width: Double, spacing: Double, minimum: Double) -> [Segment] {
		let count = fractions.count
		guard count > 0, width > 0 else { return fractions.map { _ in Segment(x: 0, width: 0) } }
		// Narrower than its gaps: drop the gaps before the segments.
		let gap = min(max(spacing, 0), width / Double(2 * count))
		let content = max(width - gap * Double(count - 1), 0)
		let floor = min(max(minimum, 0), content / Double(count))
		let weights = fractions.map { $0.isFinite ? max($0, 0) : 0 }
		var widths = Array(repeating: 0.0, count: count)
		var fixed = Array(repeating: false, count: count)
		// Raise the smallest shares to the minimum until the rest, shared out
		// in proportion, all clear it.
		while true {
			let remaining = content - Double(fixed.filter { $0 }.count) * floor
			let weight = zip(weights, fixed).filter { !$0.1 }.reduce(0) { $0 + $1.0 }
			var changed = false
			for index in 0..<count where !fixed[index] {
				let share = weight > 0 ? remaining * weights[index] / weight : remaining / Double(fixed.filter { !$0 }.count)
				if share < floor {
					fixed[index] = true
					changed = true
				}
				widths[index] = share
			}
			if !changed { break }
		}
		for index in 0..<count where fixed[index] { widths[index] = floor }
		var x = 0.0
		return widths.map { width in
			defer { x += width + gap }
			return Segment(x: x, width: width)
		}
	}

	static func ranked(_ entries: [Entry]) -> [Entry] {
		entries.enumerated()
			.filter { ($0.element.appCount ?? 0) > 0 }
			.sorted { lhs, rhs in
				let l = lhs.element.appCount ?? 0, r = rhs.element.appCount ?? 0
				return l != r ? l > r : lhs.offset < rhs.offset
			}
			.map(\.element)
	}

	static func make(_ entries: [Entry], refresh: RefreshOutcome? = nil) -> ZagSourcesOverview {
		let loaded = entries.filter { $0.appCount != nil }
		let total = loaded.reduce(0) { $0 + ($1.appCount ?? 0) }
		let shares = total > 0
			? ranked(entries).map { Share(id: $0.id, fraction: Double($0.appCount ?? 0) / Double(total)) }
			: []
		let refreshing = entries.filter(\.isRefreshing).count
		let status: Status
		if refreshing > 0 {
			status = .refreshing(remaining: refreshing, of: entries.count)
		} else if loaded.isEmpty, !entries.isEmpty {
			status = .loading
		} else if let refresh, refresh.missing > 0 || refresh.retained > 0 {
			status = .incomplete(missing: refresh.missing, retained: refresh.retained)
		} else if loaded.count < entries.count {
			status = .incomplete(missing: entries.count - loaded.count, retained: 0)
		} else {
			status = .ready(repositories: entries.count, newest: loaded.compactMap(\.lastUpdated).max())
		}
		return ZagSourcesOverview(entries: entries, totalApps: total, loadedCount: loaded.count,
								  shares: shares, status: status)
	}
}
