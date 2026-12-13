import SwiftUI
import NukeUI

// App Activity's presentation: the pulse, what needs a decision, and the
// timeline. Everything here reads ZagAppActivityModel; nothing records or
// changes history.

// MARK: - Outcome styling

extension ZagActivityOutcome {
	/// One colour per outcome everywhere: timeline nodes, the pulse, filters
	/// and Insights.
	var tint: Color {
		switch self {
		case .updated: return .blue
		case .installed: return .green
		case .signed: return .purple
		case .refreshed: return .teal
		case .failed: return .red
		default: return .gray
		}
	}

	var symbol: String {
		switch self {
		case .updated: return "arrow.up"
		case .installed: return "arrow.down"
		case .signed: return "signature"
		case .imported: return "tray.and.arrow.down"
		case .refreshed: return "arrow.clockwise"
		case .failed: return "exclamationmark"
		case .sourceAdded: return "plus"
		case .sourceRemoved: return "minus"
		case .certificateAdded: return "checkmark.seal"
		case .devicePaired: return "link"
		case .pairingReplaced: return "arrow.triangle.2.circlepath"
		case .storageCleaned: return "sparkles"
		}
	}
}

extension ZagActivityPulse.Kind {
	var tint: Color {
		switch self {
		case .updated: return .blue
		case .installed: return .green
		case .signed: return .purple
		case .refreshed: return .teal
		case .other: return .gray
		case .failed: return .red
		}
	}

	/// "3 updated", for headlines and VoiceOver.
	func phrase(_ count: Int) -> String {
		switch self {
		case .updated: return ZagAppLanguage.dynamic("{0} updated", arguments: [ZagAppLanguage.argument(count)], fallback: ZagAppLanguage.formatted("\(count) updated"))
		case .installed: return ZagAppLanguage.dynamic("{0} installed", arguments: [ZagAppLanguage.argument(count)], fallback: ZagAppLanguage.formatted("\(count) installed"))
		case .signed: return ZagAppLanguage.dynamic("{0} signed", arguments: [ZagAppLanguage.argument(count)], fallback: ZagAppLanguage.formatted("\(count) signed"))
		case .refreshed: return ZagAppLanguage.dynamic("{0} refreshed", arguments: [ZagAppLanguage.argument(count)], fallback: ZagAppLanguage.formatted("\(count) refreshed"))
		case .other: return ZagAppLanguage.dynamic("{0} other", arguments: [ZagAppLanguage.argument(count)], fallback: ZagAppLanguage.formatted("\(count) other"))
		case .failed: return ZagAppLanguage.template("{0} failed", arguments: [ZagAppLanguage.argument(count)])
		}
	}
}

extension ZagActivityPulse.Kind {
	/// The kind a tile's filter counts.
	init(filter: ZagAppActivityFilter) {
		switch filter {
		case .updated: self = .updated
		case .installed: self = .installed
		case .signed: self = .signed
		case .refreshed: self = .refreshed
		case .problems: self = .failed
		default: self = .other
		}
	}
}

// MARK: - Statistic tile

/// One outcome's count for a period: the outcome's node, raised on a pane of
/// its own colour, over the number. Tapping it shows those entries.
struct ZagActivityStatTile: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	let filter: ZagAppActivityFilter
	let count: Int
	/// The same number for the period before, when known.
	var previous: Int? = nil
	var isSelected = false
	/// One line per tile, for accessibility sizes.
	var wide = false
	let action: () -> Void
	@Environment(\.colorScheme) private var colorScheme

	private var outcome: ZagActivityOutcome {
		switch filter {
		case .installed: return .installed
		case .signed: return .signed
		default: return .updated
		}
	}

	private var tint: Color { outcome.tint }

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		Button {
			UISelectionFeedbackGenerator().selectionChanged()
			action()
		} label: {
			Group {
				if wide {
					HStack(spacing: 12) {
						glyph
						Text(verbatim: ZagAppLanguage.localized(filter.title)).font(.headline)
						Spacer(minLength: 8)
						number
					}
				} else {
					VStack(alignment: .leading, spacing: 8) {
						HStack(alignment: .center, spacing: 4) {
							glyph
							Spacer(minLength: 2)
							trend
						}
						VStack(alignment: .leading, spacing: 0) {
							number
							Text(verbatim: ZagAppLanguage.localized(filter.title))
								.font(.footnote.weight(.semibold))
								.foregroundStyle(tint)
								.lineLimit(1)
								.minimumScaleFactor(0.75)
						}
					}
				}
			}
			.padding(.horizontal, 12)
			.padding(.vertical, 11)
			.frame(maxWidth: .infinity, alignment: .leading)
			.background { pane }
			.contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
		}
		.buttonStyle(ZagActivityTileButtonStyle())
		.accessibilityElement(children: .ignore)
		.accessibilityLabel(Text(accessibilityText))
		.accessibilityHint(isSelected ? Text(verbatim: ZagAppLanguage.localized("Shows all activity")) : Text(verbatim: ZagAppLanguage.localized("Shows only these entries")))
		.accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
	}

	/// The timeline node, larger: the same symbol and colour.
	private var glyph: some View {
		Image(systemName: outcome.symbol)
			.font(.system(size: 12, weight: .bold))
			.foregroundStyle(.white)
			.frame(width: 26, height: 26)
			.background(tint.gradient, in: Circle())
			.overlay { Circle().strokeBorder(.white.opacity(0.35), lineWidth: 0.75) }
			.shadow(color: tint.opacity(0.35), radius: 4, y: 2)
			.accessibilityHidden(true)
	}

	private var number: some View {
		Text(count.formatted())
			.font(.system(size: 30, weight: .bold, design: .rounded))
			.monospacedDigit()
			.foregroundStyle(count == 0 ? Color.secondary : Color.primary)
			.lineLimit(1)
			.minimumScaleFactor(0.6)
			.modifier(ZagNumericTextTransition(value: count))
	}

	/// The change on the period before, only when there is one.
	@ViewBuilder
	private var trend: some View {
		if let previous, previous != count {
			let difference = count - previous
			HStack(spacing: 1) {
				Image(systemName: difference > 0 ? "arrow.up.right" : "arrow.down.right")
					.font(.system(size: 8, weight: .heavy))
				Text(abs(difference).formatted())
					.font(.caption2.weight(.semibold))
					.monospacedDigit()
			}
			.foregroundStyle(.secondary)
			.lineLimit(1)
			.fixedSize()
		}
	}

	/// The outcome's colour behind frosted glass, a light edge along the top
	/// and, when chosen, the outcome's colour around it.
	private var pane: some View {
		let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
		return shape
			.fill(.thinMaterial)
			.overlay { shape.fill(tint.opacity(isSelected ? 0.22 : (colorScheme == .dark ? 0.14 : 0.09))) }
			.overlay {
				shape.strokeBorder(
					LinearGradient(colors: [.white.opacity(colorScheme == .dark ? 0.22 : 0.7), .white.opacity(0)],
								   startPoint: .top, endPoint: .center),
					lineWidth: 0.75)
			}
			.overlay { shape.strokeBorder(tint.opacity(isSelected ? 0.85 : 0.18), lineWidth: isSelected ? 1.5 : 0.75) }
			.shadow(color: tint.opacity(isSelected ? 0.28 : 0), radius: 8, y: 3)
	}

	private var accessibilityText: String {
		var parts = ["\(filter.title), \(count.formatted())"]
		if let previous {
			let difference = count - previous
			if difference > 0 { parts.append(ZagAppLanguage.dynamic("{0} more than the 7 days before", arguments: [ZagAppLanguage.argument(difference)], fallback: ZagAppLanguage.formatted("\(difference) more than the 7 days before"))) }
			else if difference < 0 { parts.append(ZagAppLanguage.dynamic("{0} fewer than the 7 days before", arguments: [ZagAppLanguage.argument(-difference)], fallback: ZagAppLanguage.formatted("\(-difference) fewer than the 7 days before"))) }
			else { parts.append(ZagAppLanguage.localized("the same as the 7 days before")) }
		}
		return parts.joined(separator: ", ")
	}
}

/// A slight press, as the Apps page's cards give.
struct ZagActivityTileButtonStyle: ButtonStyle {
	@Environment(\.accessibilityReduceMotion) private var reduceMotion

	func makeBody(configuration: Configuration) -> some View {
		configuration.label
			.scaleEffect(configuration.isPressed && !reduceMotion ? 0.96 : 1)
			.animation(.spring(response: 0.25, dampingFraction: 0.8), value: configuration.isPressed)
	}
}

// MARK: - Collapsing

/// Which day sections are collapsed, remembered under the keys Activity has
/// always used.
@MainActor
final class ZagActivityCollapse: ObservableObject {
	/// The Apps page's section animation (LibraryView).
	static let animation = Animation.easeInOut(duration: 0.28)

	@Published private(set) var collapsed: Set<ZagAppActivitySection.Day>
	private let defaults: UserDefaults

	static func key(_ day: ZagAppActivitySection.Day) -> String { "ZagStore.activity.collapsed.\(day.rawValue)" }

	init(defaults: UserDefaults = .standard) {
		self.defaults = defaults
		collapsed = Set(ZagAppActivitySection.Day.allCases.filter { defaults.bool(forKey: Self.key($0)) })
	}

	func isCollapsed(_ day: ZagAppActivitySection.Day) -> Bool { collapsed.contains(day) }

	func toggle(_ day: ZagAppActivitySection.Day) { set(day, collapsed: !isCollapsed(day)) }

	func setAll(_ isCollapsed: Bool) {
		for day in ZagAppActivitySection.Day.allCases { set(day, collapsed: isCollapsed) }
	}

	private func set(_ day: ZagAppActivitySection.Day, collapsed isCollapsed: Bool) {
		guard self.isCollapsed(day) != isCollapsed else { return }
		if isCollapsed { collapsed.insert(day) } else { collapsed.remove(day) }
		defaults.set(isCollapsed, forKey: Self.key(day))
	}
}

/// A section's content as a List section's rows behave on the Apps page:
/// they fade in where they belong, and leave by sliding up under the header
/// rather than over it, while everything below moves with them. Under
/// Reduce Motion they only fade.
/// A day's card opening and closing as the Apps page's sections do, with
/// the section moving as one piece. Rather than inserting and removing the
/// rows (which a lazy stack animates row by row), the card keeps its own
/// height and a clip around it animates a single height between nothing and
/// the card's: the header stays put, the sections below follow that one
/// height, and the rows fade in place as they appear, or fade and slide up
/// under the header as they go, as the Apps rows do. The rows are created
/// on expanding and released once a section has closed, so closed sections
/// cost nothing however long the history.
struct ZagCollapsibleReveal<Content: View>: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	let isExpanded: Bool
	@ViewBuilder let content: () -> Content
	@Environment(\.accessibilityReduceMotion) private var reduceMotion
	@State private var isMounted: Bool
	/// The card's own height, once measured.
	@State private var measured: CGFloat?
	/// The height shown: the card's, nothing, or between while animating.
	@State private var shown: CGFloat = 0
	@State private var isOpening = false
	@State private var isClosing = false

	init(isExpanded: Bool, @ViewBuilder content: @escaping () -> Content) {
		self.isExpanded = isExpanded
		self.content = content
		_isMounted = State(initialValue: isExpanded)
	}

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		ZStack(alignment: .top) {
			if isMounted {
				content()
					.fixedSize(horizontal: false, vertical: true)
					.background {
						GeometryReader { proxy in
							Color.clear.preference(key: ZagRevealHeightKey.self, value: proxy.size.height)
						}
					}
					.offset(y: isClosing ? shown - (measured ?? 0) : 0)
					.opacity(isExpanded ? 1 : 0)
			}
		}
		.frame(maxWidth: .infinity, alignment: .top)
		.frame(height: frameHeight, alignment: .top)
		.clipped()
		.onPreferenceChange(ZagRevealHeightKey.self) { height in
			measured = height
			guard isExpanded else { return }
			if isOpening {
				isOpening = false
				move(to: height)
			} else {
				shown = height
			}
		}
		.onChange(of: isExpanded) { expanded in
			if expanded {
				isClosing = false
				if isMounted, let measured {
					move(to: measured)
				} else {
					isOpening = true
					isMounted = true
				}
			} else {
				isOpening = false
				isClosing = true
				move(to: 0)
				Task { @MainActor in
					try? await Task.sleep(nanoseconds: 350_000_000)
					if !isExpanded {
						isMounted = false
						isClosing = false
					}
				}
			}
		}
	}

	/// Open at the card's natural height until it has been measured, so a
	/// section shows at once on launch; closed, nothing.
	private var frameHeight: CGFloat? {
		if !isExpanded && !isMounted { return 0 }
		return measured == nil && isExpanded ? nil : shown
	}

	private func move(to height: CGFloat) {
		withTransaction(Transaction(animation: reduceMotion ? nil : ZagActivityCollapse.animation)) {
			shown = height
		}
	}
}

private struct ZagRevealHeightKey: PreferenceKey {
	static let defaultValue: CGFloat = 0
	static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

// MARK: - Presentation

/// What the timeline shows, derived once whenever its inputs change rather
/// than on every redraw.
struct ZagTimelinePresentation: Equatable {
	struct Row: Identifiable, Equatable {
		enum Content: Equatable {
			/// The start of a day, on the spine, with its number of entries.
			case day(Date, count: Int)
			case item(ZagAppActivityItem)
		}
		let id: String
		let content: Content
		var isFirst = false
		var isLast = false
	}

	struct Section: Identifiable, Equatable {
		let day: ZagAppActivitySection.Day
		let rows: [Row]
		let count: Int
		var id: String { day.rawValue }
		var title: String { ZagAppActivitySection(day: day, items: []).title }
	}

	struct Key: Equatable {
		let revision: Int
		let state: ZagActivityViewState
		let query: String
		let today: Date
	}

	var sections: [Section] = []
	var pulse = ZagActivityPulse.empty
	var visibleCount = 0
	var hasEarlierRecords = false

	static func make(items: [ZagAppActivityItem], visible: [ZagAppActivityItem], now: Date, calendar: Calendar) -> Self {
		var result = Self()
		result.pulse = ZagActivityPulse.make(items, now: now, calendar: calendar)
		result.visibleCount = visible.count
		result.hasEarlierRecords = visible.contains(where: \.isLegacy)
		result.sections = ZagAppActivityTimeline.sections(visible, now: now, calendar: calendar).map { section in
			var rows: [Row] = []
			for day in ZagAppActivityTimeline.days(section.items, calendar: calendar) {
				rows.append(Row(id: "day-\(day.start.timeIntervalSince1970)",
								content: .day(day.start, count: day.items.reduce(0) { $0 + $1.count })))
				rows += day.items.map { Row(id: $0.id, content: .item($0)) }
			}
			if !rows.isEmpty {
				rows[0].isFirst = true
				rows[rows.count - 1].isLast = true
			}
			return Section(day: section.day, rows: rows, count: section.items.count)
		}
		return result
	}
}

// MARK: - App Activity content

struct ZagAppActivityContent: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	@ObservedObject var model: ZagAppActivityModel
	@ObservedObject var collapse: ZagActivityCollapse
	@Binding var state: ZagActivityViewState
	let query: String
	@ObservedObject private var transactions = ZagUpdateTransactionManager.shared
	@ObservedObject private var updates = UpdateManager.shared
	@State private var presentation = ZagTimelinePresentation()
	/// The clock the day groups use; advanced when the day, time zone or
	/// clock changes so items move between Today, Yesterday and Earlier.
	@State private var now = Date()
	@Environment(\.zagAccountClose) private var closeAccount

	private var key: ZagTimelinePresentation.Key {
		.init(revision: model.revision, state: state, query: query,
			  today: Calendar.autoupdatingCurrent.startOfDay(for: now))
	}

	private var showsAttention: Bool {
		!model.attention.isEmpty && query.isEmpty && state.day == nil
			&& (state.filter == .all || state.filter == .problems)
	}

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		VStack(alignment: .leading, spacing: 22) {
			if query.isEmpty && !(model.loaded && model.items.isEmpty) {
				ZagActivityPulseCard(
					pulse: presentation.pulse,
					expiring: model.attention.count,
					selectedDay: $state.day,
					weekFilter: state.period == .week && state.day == nil ? state.filter : nil,
					showProblems: { withAnimation(.easeInOut(duration: 0.25)) { state.filter = .problems; state.day = nil } },
					showWeek: { filter in
						withAnimation(.easeInOut(duration: 0.25)) {
							if let filter {
								state = ZagActivityViewState(filter: filter, period: .week)
							} else {
								state = ZagActivityViewState()
							}
						}
					}
				)
			}
			if state.isFiltered {
				ZagActivityFocusBar(state: $state, count: presentation.visibleCount)
			}
			if !transactions.stages.isEmpty && query.isEmpty && state.filter == .all && state.day == nil {
				inProgress
			}
			if showsAttention {
				ZagActivityAttentionStrip(items: model.attention, open: { open(.apps) })
			}
			if presentation.sections.isEmpty {
				if model.loaded { emptyState }
			} else {
				ForEach(presentation.sections) { section in
					sectionView(section)
				}
				if presentation.hasEarlierRecords {
					ZagActivityEarlierRecordsNote(since: model.recordingSince)
				}
			}
		}
		.onAppear {
			now = Date()
			recompute()
		}
		.onChange(of: key) { _ in recompute() }
		.onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in now = Date() }
		.onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in now = Date() }
		.onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in now = Date() }
	}

	private func recompute() {
		let calendar = Calendar.autoupdatingCurrent
		let visible = model.visibleItems(state: state, query: query, now: now, calendar: calendar)
		let next = ZagTimelinePresentation.make(items: model.items, visible: visible, now: now, calendar: calendar)
		if next != presentation { presentation = next }
	}

	// MARK: Day sections

	/// The Apps page's own collapsible header, then the day's spine, which
	/// expands and collapses as the Apps page's sections do.
	private func sectionView(_ section: ZagTimelinePresentation.Section) -> some View {
		let isCollapsed = collapse.isCollapsed(section.day)
		return VStack(alignment: .leading, spacing: 0) {
			ZagLibraryHeader(title: section.title, count: section.count, isCollapsed: isCollapsed) {
				withAnimation(ZagActivityCollapse.animation) {
					collapse.toggle(section.day)
				}
			}
			ZagCollapsibleReveal(isExpanded: !isCollapsed) {
				ZagActivityGroup {
					LazyVStack(spacing: 0) {
						ForEach(section.rows) { row in
							sectionRow(row)
						}
					}
					.padding(.vertical, 4)
				}
				.modifier(ZagGeometryGroup())
				.padding(.top, 6)
			}
		}
		// A lazy stack's rows, created as they come into view, would
		// otherwise each start from where they are and drift apart.
		.modifier(ZagGeometryGroup())
	}

	@ViewBuilder
	private func sectionRow(_ row: ZagTimelinePresentation.Row) -> some View {
		switch row.content {
		case .day(let date, let count):
			ZagActivityDayMarker(date: date, count: count, now: now, isFirst: row.isFirst, isLast: row.isLast)
		case .item(let item):
			NavigationLink(value: ZagActivityItemRoute(id: item.id)) {
				ZagActivityEntry(item: item, now: now, onDevice: isOnDevice(item),
								 isFirst: row.isFirst, isLast: row.isLast)
			}
			.buttonStyle(ZagActivityRowButtonStyle())
			.contextMenu { ZagActivityActionButtons(item: item) }
		}
	}

	/// A signed-only row whose app is on the device now. Present state,
	/// shown as such; it never changes the row's outcome.
	private func isOnDevice(_ item: ZagAppActivityItem) -> Bool {
		item.outcome == .signed && item.members.isEmpty
			&& item.bundleIdentifier.map(model.installedNow.contains) == true
	}

	// MARK: In progress

	private var inProgress: some View {
		VStack(alignment: .leading, spacing: 8) {
			ZagSectionHeading(title: ZagAppLanguage.localized("In Progress"), count: transactions.stages.count)
			ZagActivityGroup {
				let identifiers = transactions.stages.keys.sorted()
				ForEach(Array(identifiers.enumerated()), id: \.element) { index, identifier in
					if let stage = transactions.stages[identifier] {
						let update = updates.updates.first { $0.id == identifier }
						HStack(spacing: 12) {
							ZagActivityArtworkView(artwork: update?.app.iconURL.map { .remote($0) } ?? .none, symbol: "arrow.down.circle")
							VStack(alignment: .leading, spacing: 2) {
								Text(update?.app.currentName ?? ZagAppActivityTimeline.displayName(forUpdateID: identifier))
									.font(.body.weight(.semibold))
									.lineLimit(1)
								Text(stageText(stage))
									.font(.subheadline)
									.foregroundStyle(isFailed(stage) ? Color.red : Color.secondary)
									.lineLimit(2)
							}
							Spacer(minLength: 8)
							if isRunning(stage) { ProgressView() }
						}
						.padding(.horizontal, 14)
						.padding(.vertical, 10)
						.accessibilityElement(children: .combine)
						if index < identifiers.count - 1 { ZagActivityDivider() }
					}
				}
			}
		}
	}

	private func stageText(_ stage: ZagUpdateTransactionManager.Stage) -> String {
		switch stage {
		case .downloading: return ZagAppLanguage.localized("Downloading update…")
		case .importing: return ZagAppLanguage.localized("Importing…")
		case .signing: return ZagAppLanguage.localized("Signing…")
		case .readyToInstall: return ZagAppLanguage.localized("Ready to install")
		case .installing: return ZagAppLanguage.localized("Installing…")
		case .failed(let message): return message
		}
	}

	private func isRunning(_ stage: ZagUpdateTransactionManager.Stage) -> Bool {
		switch stage {
		case .downloading, .importing, .signing, .installing: return true
		default: return false
		}
	}

	private func isFailed(_ stage: ZagUpdateTransactionManager.Stage) -> Bool {
		if case .failed = stage { return true }
		return false
	}

	// MARK: Empty

	@ViewBuilder
	private var emptyState: some View {
		if model.items.isEmpty {
			ZagActivityWelcome(open: open)
		} else {
			VStack(spacing: 10) {
				Image(systemName: query.isEmpty ? "line.3.horizontal.decrease" : "magnifyingglass")
					.font(.system(size: 30, weight: .light))
					.foregroundStyle(.secondary)
				Text(verbatim: query.isEmpty ? ZagAppLanguage.localized("Nothing to Show") : ZagAppLanguage.localized("No Results"))
					.font(.headline)
				Text(query.isEmpty
					 ? ZagAppLanguage.localized("No activity matches these filters.")
					 : ZagAppLanguage.dynamic("No activity matches \"{0}\".", arguments: [ZagAppLanguage.argument(query)], fallback: ZagAppLanguage.formatted("No activity matches \"\(query)\".")))
					.font(.subheadline)
					.foregroundStyle(.secondary)
					.multilineTextAlignment(.center)
				if state.isFiltered {
					Button(ZagAppLanguage.localized("Reset Filters")) {
						withAnimation(.easeInOut(duration: 0.25)) { state = ZagActivityViewState() }
					}
					.font(.subheadline.weight(.semibold))
					.buttonStyle(.bordered)
					.buttonBorderShape(.capsule)
					.padding(.top, 4)
				}
			}
			.frame(maxWidth: .infinity)
			.padding(.vertical, 36)
		}
	}

	/// Leaving the popup first when Activity is inside it.
	private func open(_ route: ZagStoreRoute) {
		closeAccount?()
		_ = ZagStoreRouter.open(route.url)
	}
}

// MARK: - Pulse

/// The fortnight at a glance. The headline adds up the last seven days,
/// which the strip frames, so the figures and the days they came from sit
/// together; tapping a day shows only that day.
private struct ZagActivityPulseCard: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	let pulse: ZagActivityPulse
	let expiring: Int
	@Binding var selectedDay: Date?
	/// The outcome the timeline shows for these 7 days, when a tile chose it.
	let weekFilter: ZagAppActivityFilter?
	let showProblems: () -> Void
	/// Shows one outcome for the last 7 days, or everything again (nil).
	let showWeek: (ZagAppActivityFilter?) -> Void
	@AppStorage("Feather.userTintColor") private var themeColorHex = "#0090FF"
	@Environment(\.accessibilityReduceMotion) private var reduceMotion
	@Environment(\.dynamicTypeSize) private var typeSize
	@State private var revealed = false

	private static let barHeight: CGFloat = 52
	private var tint: Color { Color(hex: themeColorHex) }

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		VStack(alignment: .leading, spacing: 14) {
			// At accessibility sizes the status goes under the label, whole.
			let header = typeSize.isAccessibilitySize
				? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
				: AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
			header {
				Text(verbatim: ZagAppLanguage.localized("Last 7 Days"))
					.font(.footnote.weight(.semibold))
					.foregroundStyle(.secondary)
					.textCase(.uppercase)
				if !typeSize.isAccessibilitySize { Spacer(minLength: 8) }
				status
			}
			tiles
			if let subline {
				Text(subline)
					.font(.subheadline)
					.foregroundStyle(.secondary)
					.fixedSize(horizontal: false, vertical: true)
			}
			strip
		}
		.padding(16)
		.background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
		.overlay {
			RoundedRectangle(cornerRadius: 22, style: .continuous)
				.strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.75)
		}
		.onAppear {
			guard !revealed else { return }
			if reduceMotion {
				revealed = true
			} else {
				withAnimation(.spring(response: 0.6, dampingFraction: 0.85).delay(0.05)) { revealed = true }
			}
		}
	}

	/// Updated, Installed and Signed for these 7 days: the history's own
	/// records. Signed counts signing, never whether the app is on the device.
	private var tiles: some View {
		let layout = typeSize.isAccessibilitySize
			? AnyLayout(VStackLayout(spacing: 8))
			: AnyLayout(HStackLayout(alignment: .top, spacing: 8))
		return layout {
			ForEach([ZagAppActivityFilter.updated, .installed, .signed], id: \.self) { filter in
				let kind = ZagActivityPulse.Kind(filter: filter)
				ZagActivityStatTile(
					filter: filter,
					count: pulse.weekCount(kind),
					previous: pulse.previousWeekCount(kind),
					isSelected: weekFilter == filter,
					wide: typeSize.isAccessibilitySize
				) {
					showWeek(weekFilter == filter ? nil : filter)
				}
			}
		}
	}

	/// What the tiles don't say: refreshes, then when the history last moved.
	private var subline: String? {
		guard let latest = pulse.latest else { return ZagAppLanguage.localized("Nothing has been recorded yet.") }
		let relative = latest.formatted(.relative(presentation: .named))
		let refreshed = pulse.weekCount(.refreshed)
		if pulse.weekTotal == 0 { return ZagAppLanguage.dynamic("A quiet week · last activity {0}", arguments: [ZagAppLanguage.argument(relative)], fallback: ZagAppLanguage.formatted("A quiet week · last activity \(relative)")) }
		if refreshed > 0 {
			return ZagAppLanguage.dynamic("{0} · most recent {1}", arguments: [ZagAppLanguage.argument(ZagActivityPulse.Kind.refreshed.phrase(refreshed)), ZagAppLanguage.argument(relative)], fallback: ZagAppLanguage.formatted("\(ZagActivityPulse.Kind.refreshed.phrase(refreshed)) · most recent \(relative)"))
		}
		return ZagAppLanguage.dynamic("Most recent {0}", arguments: [ZagAppLanguage.argument(relative)], fallback: ZagAppLanguage.formatted("Most recent \(relative)"))
	}

	@ViewBuilder
	private var status: some View {
		if pulse.problems > 0 {
			Button(action: showProblems) {
				Label(pulse.problems == 1 ? ZagAppLanguage.localized("1 Problem") : ZagAppLanguage.counted("{0} Problems", count: pulse.problems, fallback: ZagAppLanguage.formatted("\(pulse.problems) Problems")),
					  systemImage: "exclamationmark.triangle.fill")
					.font(.footnote.weight(.semibold))
					.foregroundStyle(.red)
					.padding(.horizontal, 10)
					.padding(.vertical, 4)
					.background(Color.red.opacity(0.12), in: Capsule())
					.fixedSize()
			}
			.buttonStyle(.plain)
			.accessibilityHint(ZagAppLanguage.localized("Shows only problems"))
		} else if expiring > 0 {
			Label(ZagAppLanguage.dynamic("{0} Expiring", arguments: [ZagAppLanguage.argument(expiring)], fallback: ZagAppLanguage.formatted("\(expiring) Expiring")), systemImage: "clock.badge.exclamationmark")
				.font(.footnote.weight(.semibold))
				.foregroundStyle(.orange)
		} else if pulse.weekTotal > 0 {
			Label(pulse.weekCount(.failed) > 0 ? ZagAppLanguage.localized("All Resolved") : ZagAppLanguage.localized("All Succeeded"),
				  systemImage: "checkmark.circle.fill")
				.font(.footnote.weight(.semibold))
				.foregroundStyle(.green)
		}
	}

	// MARK: Strip

	/// Fourteen days, oldest first. The last seven sit on a faint plate: the
	/// days the headline counts.
	private var strip: some View {
		let busiest = max(pulse.busiestDay, 1)
		let split = max(pulse.days.count - 7, 0)
		return HStack(alignment: .bottom, spacing: 4) {
			HStack(alignment: .bottom, spacing: 4) {
				ForEach(pulse.days.prefix(split)) { day in column(day, busiest: busiest) }
			}
			.padding(4)
			HStack(alignment: .bottom, spacing: 4) {
				ForEach(pulse.days.suffix(from: split)) { day in column(day, busiest: busiest) }
			}
			.padding(4)
			.background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
		}
		.accessibilityElement(children: .contain)
		.accessibilityLabel(ZagAppLanguage.localized("Daily Activity"))
	}

	private func column(_ day: ZagActivityPulse.Day, busiest: Int) -> some View {
		let calendar = Calendar.autoupdatingCurrent
		let isToday = calendar.isDateInToday(day.start)
		let isSelected = selectedDay.map { calendar.isDate($0, inSameDayAs: day.start) } ?? false
		return Button {
			withAnimation(.easeInOut(duration: 0.22)) { selectedDay = isSelected ? nil : day.start }
		} label: {
			VStack(spacing: 5) {
				bar(day, busiest: busiest)
					.frame(height: Self.barHeight, alignment: .bottom)
				// One letter per column must fit, so they stop growing at
				// extra large, even at 320 points; VoiceOver reads the full date.
				Text(day.start.formatted(.dateTime.weekday(.narrow)))
					.font(.caption2.weight(isToday || isSelected ? .bold : .regular))
					.foregroundStyle(isToday || isSelected ? tint : Color.secondary)
					.dynamicTypeSize(...DynamicTypeSize.xLarge)
			}
			.frame(maxWidth: .infinity)
			.padding(.vertical, 4)
			.background {
				if isSelected {
					RoundedRectangle(cornerRadius: 8, style: .continuous).fill(tint.opacity(0.16))
				}
			}
			.contentShape(Rectangle())
		}
		.buttonStyle(.plain)
		.disabled(day.total == 0 && !isSelected)
		.accessibilityLabel(accessibilityLabel(day))
		.accessibilityHint(isSelected ? Text(verbatim: ZagAppLanguage.localized("Shows all days")) : Text(verbatim: ZagAppLanguage.localized("Shows only this day")))
		.accessibilityAddTraits(isSelected ? .isSelected : [])
	}

	/// Bottom to top: updated, installed, signed, refreshed, other, failed.
	@ViewBuilder
	private func bar(_ day: ZagActivityPulse.Day, busiest: Int) -> some View {
		if day.total == 0 {
			Capsule()
				.fill(Color.primary.opacity(0.12))
				.frame(width: 6, height: 4)
		} else {
			let kinds = ZagActivityPulse.Kind.allCases.reversed().filter { day.count($0) > 0 }
			let height = max(8, Self.barHeight * CGFloat(day.total) / CGFloat(busiest)) * (revealed ? 1 : 0.08)
			let spacing: CGFloat = 1.5
			let available = max(height - spacing * CGFloat(kinds.count - 1), 1)
			VStack(spacing: spacing) {
				ForEach(kinds, id: \.self) { kind in
					RoundedRectangle(cornerRadius: 2, style: .continuous)
						.fill(kind.tint)
						.frame(height: max(1.5, available * CGFloat(day.count(kind)) / CGFloat(day.total)))
				}
			}
			.frame(maxWidth: 12)
			.frame(height: height)
			.clipShape(RoundedRectangle(cornerRadius: 3.5, style: .continuous))
		}
	}

	private func accessibilityLabel(_ day: ZagActivityPulse.Day) -> Text {
		let date = day.start.formatted(date: .complete, time: .omitted)
		let phrases = ZagActivityPulse.Kind.allCases.filter { day.count($0) > 0 }.map { $0.phrase(day.count($0)) }
		return Text(verbatim: phrases.isEmpty ? ZagAppLanguage.template("{0}, no activity", arguments: [String(describing: date)]) : "\(date), \(ListFormatter.localizedString(byJoining: phrases))")
	}
}

// MARK: - Focus bar

/// The filters in effect, each removable, so a narrowed timeline is never
/// mistaken for the whole history.
private struct ZagActivityFocusBar: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	@Binding var state: ZagActivityViewState
	let count: Int
	@AppStorage("Feather.userTintColor") private var themeColorHex = "#0090FF"

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		ScrollView(.horizontal, showsIndicators: false) {
			HStack(spacing: 8) {
				if state.filter != .all {
					chip(state.filter.title, color: color(state.filter)) { state.filter = .all }
				}
				if let day = state.day {
					chip(day.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)), color: Color(hex: themeColorHex)) { state.day = nil }
				} else if state.period != .all {
					chip(state.period.title, color: Color(hex: themeColorHex)) { state.period = .all }
				}
				Text(count == 1 ? ZagAppLanguage.localized("1 entry") : ZagAppLanguage.counted("{0} entries", count: count, fallback: ZagAppLanguage.formatted("\(count) entries")))
					.font(.footnote)
					.foregroundStyle(.secondary)
					.padding(.leading, 2)
			}
			.padding(.vertical, 1)
		}
	}

	private func color(_ filter: ZagAppActivityFilter) -> Color {
		switch filter {
		case .updated: return ZagActivityOutcome.updated.tint
		case .installed: return ZagActivityOutcome.installed.tint
		case .signed: return ZagActivityOutcome.signed.tint
		case .refreshed: return ZagActivityOutcome.refreshed.tint
		case .problems: return .red
		default: return Color(hex: themeColorHex)
		}
	}

	private func chip(_ title: String, color: Color, remove: @escaping () -> Void) -> some View {
		Button {
			withAnimation(.easeInOut(duration: 0.22)) { remove() }
		} label: {
			HStack(spacing: 6) {
				Text(title)
				Image(systemName: "xmark")
					.font(.caption2.weight(.bold))
			}
			.font(.subheadline.weight(.medium))
			.foregroundStyle(color)
			.padding(.horizontal, 12)
			.padding(.vertical, 6)
			.background(color.opacity(0.12), in: Capsule(style: .continuous))
			.overlay { Capsule(style: .continuous).strokeBorder(color.opacity(0.3), lineWidth: 0.75) }
		}
		.buttonStyle(.plain)
		.accessibilityLabel(Text(verbatim: ZagAppLanguage.template("Remove filter {0}", arguments: [String(describing: title)])))
	}
}

// MARK: - Needs attention

/// Installed apps whose signature expires soon, each with how much of its
/// validity remains. Opens Apps, where they are refreshed or re-signed.
private struct ZagActivityAttentionStrip: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	let items: [ZagActivityAttention]
	let open: () -> Void

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		VStack(alignment: .leading, spacing: 10) {
			ZagSectionHeading(title: ZagAppLanguage.localized("Needs Attention"), count: items.count)
			ScrollView(.horizontal, showsIndicators: false) {
				HStack(spacing: 10) {
					ForEach(items) { item in
						Button(action: open) { tile(item) }
							.buttonStyle(.plain)
							.accessibilityElement(children: .combine)
							.accessibilityHint(ZagAppLanguage.localized("Opens Apps to refresh or re-sign it"))
					}
				}
				.padding(.horizontal, ZagListLayout.horizontalInset)
				.padding(.vertical, 1)
			}
			.padding(.horizontal, -ZagListLayout.horizontalInset)
		}
	}

	private func tile(_ item: ZagActivityAttention) -> some View {
		let color = expiryColor(item)
		return VStack(spacing: 7) {
			ZStack {
				Circle().stroke(color.opacity(0.18), lineWidth: 3)
				Circle()
					.trim(from: 0, to: remaining(item))
					.stroke(color, style: StrokeStyle(lineWidth: 3, lineCap: .round))
					.rotationEffect(.degrees(-90))
				ZagActivityArtworkView(artwork: item.input.artwork, symbol: "app.dashed", size: 46)
			}
			.frame(width: 62, height: 62)
			Text(item.input.appName)
				.font(.footnote.weight(.semibold))
				.lineLimit(1)
			VStack(spacing: 1) {
				Text(expiryText(item))
					.font(.caption.weight(.medium))
					.foregroundStyle(color)
				HStack(spacing: 3) {
					if item.input.method == .appleAccount {
						ZagAppleIDMark()
					} else {
						Image(systemName: "shield").accessibilityHidden(true)
					}
					Text(verbatim: item.input.installation == .verified ? ZagAppLanguage.localized("On this device") : ZagAppLanguage.localized("When last checked"))
				}
				.font(.caption2)
				.foregroundStyle(.secondary)
			}
			.lineLimit(1)
			.minimumScaleFactor(0.8)
		}
		.frame(width: 112)
		.padding(.vertical, 12)
		.background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
	}

	/// The share of this signature's lifetime still left.
	private func remaining(_ item: ZagActivityAttention) -> CGFloat {
		guard !item.input.revoked, let expiry = item.input.expiresAt else { return 0 }
		let total = expiry.timeIntervalSince(item.input.signedAt)
		guard total > 0 else { return 0 }
		return CGFloat(min(max(expiry.timeIntervalSinceNow / total, 0), 1))
	}

	private func expiryText(_ item: ZagActivityAttention) -> String {
		if item.input.revoked { return ZagAppLanguage.localized("Revoked") }
		guard let expiry = item.input.expiresAt else { return ZagAppLanguage.localized("Expiry unknown") }
		if item.expired { return ZagAppLanguage.localized("Expired") }
		return expiry.formatted(.relative(presentation: .numeric, unitsStyle: .abbreviated))
	}

	/// The Apps page's colours: Apple Account validity, or the certificate
	/// expiration palette; revoked is red as there.
	private func expiryColor(_ item: ZagActivityAttention) -> Color {
		if item.input.revoked { return .red }
		guard let expiry = item.input.expiresAt else { return .secondary }
		switch item.input.method {
		case .appleAccount:
			switch ZagAppleIDProfileValidity(expiresAt: expiry, now: Date()) {
			case .valid: return .green
			case .soon: return .orange
			case .urgent, .expired: return .red
			}
		case .certificate:
			return expiry.zagExpirationInfo(from: Date()).color
		}
	}
}

// MARK: - Timeline

/// A row on the spine: the time, the node, then the content. The spine is
/// drawn around the node, never through it.
struct ZagActivitySpineRow<Gutter: View, Content: View>: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	let time: String?
	let node: ZagActivityNode
	let isFirst: Bool
	let isLast: Bool
	/// From the row's top to the node's centre.
	let nodeCenter: CGFloat
	/// Drawn in the time column, centred on the node (a day's calendar tile).
	let gutter: () -> Gutter
	@ViewBuilder let content: () -> Content
	@ScaledMetric(relativeTo: .caption) private var timeWidth: CGFloat = 46
	@Environment(\.dynamicTypeSize) private var typeSize

	private static var line: Color { Color.primary.opacity(0.12) }

	init(time: String?, node: ZagActivityNode, isFirst: Bool, isLast: Bool, nodeCenter: CGFloat,
		 @ViewBuilder gutter: @escaping () -> Gutter, @ViewBuilder content: @escaping () -> Content) {
		self.time = time
		self.node = node
		self.isFirst = isFirst
		self.isLast = isLast
		self.nodeCenter = nodeCenter
		self.gutter = gutter
		self.content = content
	}

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		HStack(alignment: .top, spacing: 0) {
			if !typeSize.isAccessibilitySize {
				ZStack(alignment: .topTrailing) {
					Text(time ?? "")
						.font(.caption.monospacedDigit())
						.foregroundStyle(.secondary)
						.lineLimit(1)
						.minimumScaleFactor(0.7)
						.padding(.top, max(nodeCenter - 8, 0))
					gutter()
						.frame(height: nodeCenter * 2)
				}
				.frame(width: timeWidth, alignment: .trailing)
				.accessibilityHidden(true)
			}
			VStack(spacing: 0) {
				Rectangle()
					.fill(isFirst ? Color.clear : Self.line)
					.frame(width: 2, height: max(nodeCenter - node.diameter / 2 - 3, 0))
				node.padding(.vertical, 3)
				Rectangle()
					.fill(isLast ? Color.clear : Self.line)
					.frame(width: 2)
					.frame(maxHeight: .infinity)
			}
			.frame(width: 34)
			content()
				.frame(maxWidth: .infinity, alignment: .leading)
		}
		.padding(.leading, typeSize.isAccessibilitySize ? 8 : 4)
		.fixedSize(horizontal: false, vertical: true)
	}
}

extension ZagActivitySpineRow where Gutter == EmptyView {
	init(time: String?, node: ZagActivityNode, isFirst: Bool, isLast: Bool, nodeCenter: CGFloat,
		 @ViewBuilder content: @escaping () -> Content) {
		self.init(time: time, node: node, isFirst: isFirst, isLast: isLast, nodeCenter: nodeCenter,
				  gutter: { EmptyView() }, content: content)
	}
}

struct ZagActivityNode: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	let symbol: String?
	let tint: Color
	var dashed = false
	var diameter: CGFloat = 24

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		ZStack {
			Circle().fill(tint.opacity(symbol == nil ? 0 : 0.16))
			Circle().strokeBorder(tint.opacity(0.6), style: StrokeStyle(lineWidth: symbol == nil ? 1.5 : 1, dash: dashed ? [2.5, 2] : []))
			if let symbol {
				Image(systemName: symbol)
					.font(.system(size: diameter * 0.44, weight: .bold))
					.foregroundStyle(tint)
			}
		}
		.frame(width: diameter, height: diameter)
		.accessibilityHidden(true)
	}
}

/// An operation on the spine: artwork (with the repository logo, as on
/// Apps), the app, and what happened in a few words.
private struct ZagActivityEntry: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	static let iconSize: CGFloat = 44

	let item: ZagAppActivityItem
	let now: Date
	let onDevice: Bool
	let isFirst: Bool
	let isLast: Bool
	@Environment(\.dynamicTypeSize) private var typeSize

	private var tint: Color { item.isFailure && item.resolved ? .gray : item.outcome.tint }

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		let time = ZagActivityTimestamp.row(item.date, day: .today, now: now, calendar: .autoupdatingCurrent, locale: .autoupdatingCurrent)
		ZagActivitySpineRow(
			time: time,
			node: ZagActivityNode(symbol: item.outcome.symbol, tint: tint, dashed: item.isLegacy),
			isFirst: isFirst, isLast: isLast,
			nodeCenter: 10 + Self.iconSize / 2
		) {
			HStack(spacing: 12) {
				ZagActivityArtworkStack(item: item, size: Self.iconSize)
				VStack(alignment: .leading, spacing: 2) {
					Text(item.appName)
						.font(.body.weight(.semibold))
						.foregroundStyle(.primary)
						.lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
					outcomeLine
						.font(.subheadline)
						.lineLimit(2)
					if typeSize.isAccessibilitySize {
						Text(time).font(.caption).foregroundStyle(.secondary)
					}
					if onDevice {
						Label(ZagAppLanguage.localized("On This Device"), systemImage: "iphone")
							.font(.caption)
							.foregroundStyle(.secondary)
							.labelStyle(ZagCompactLabelStyle())
					}
				}
				Spacer(minLength: 4)
				Image(systemName: "chevron.forward")
					.font(.caption.weight(.semibold))
					.foregroundStyle(.tertiary)
			}
			.padding(.vertical, 10)
			.padding(.trailing, 14)
		}
		.contentShape(Rectangle())
		.accessibilityElement(children: .ignore)
		.accessibilityLabel(Text([item.outcome.title, item.appName, ZagActivityRowText.detail(item),
								  item.source.map { ZagAppLanguage.dynamic("From {0}", arguments: [ZagAppLanguage.argument($0.name)], fallback: ZagAppLanguage.formatted("From \($0.name)")) },
								  onDevice ? ZagAppLanguage.localized("On this device now") : nil,
								  ZagActivityTimestamp.full(item.date, calendar: .autoupdatingCurrent, locale: .autoupdatingCurrent)]
			.compactMap { $0 }.joined(separator: ", ")))
		.accessibilityHint(ZagAppLanguage.localized("Shows details"))
	}

	/// "Updated · To 1.2.3": the outcome in its colour, then the detail.
	private var outcomeLine: Text {
		let verb = Text(verbatim: ZagAppLanguage.localized(item.outcome.title)).foregroundColor(tint).fontWeight(.semibold)
		guard let detail = ZagActivityRowText.compact(item) else { return verb }
		return verb + Text(" · " + detail).foregroundColor(item.isProblem ? .red : .secondary)
	}
}

private struct ZagCompactLabelStyle: LabelStyle {
	func makeBody(configuration: Configuration) -> some View {
		HStack(spacing: 4) {
			configuration.icon.imageScale(.small)
			configuration.title
		}
	}
}

/// The start of an earlier day on the spine.
/// The start of a day: its calendar tile in the time column, where the
/// times of its entries follow, and the weekday beside it.
struct ZagActivityDayMarker: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	let date: Date
	/// Entries that day; nil to leave the count out.
	var count: Int? = nil
	let now: Date
	let isFirst: Bool
	let isLast: Bool
	@Environment(\.dynamicTypeSize) private var typeSize

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		ZagActivitySpineRow(time: nil, node: ZagActivityNode(symbol: nil, tint: .secondary, diameter: 10),
							isFirst: isFirst, isLast: isLast, nodeCenter: 33,
							gutter: { ZagCalendarTile(date: date, now: now) }) {
			HStack(spacing: 10) {
				// Without the time column the tile comes in beside the text.
				if typeSize.isAccessibilitySize { ZagCalendarTile(date: date, now: now) }
				VStack(alignment: .leading, spacing: 1) {
					Text(date.formatted(.dateTime.weekday(.wide)))
						.font(.subheadline.weight(.semibold))
						.foregroundStyle(.primary)
					Text(detail)
						.font(.caption)
						.foregroundStyle(.secondary)
				}
			}
			.padding(.vertical, 8)
			.frame(minHeight: 66, alignment: .center)
		}
		.accessibilityElement(children: .ignore)
		.accessibilityLabel(Text(([date.formatted(date: .complete, time: .omitted)] + (count.map { [entries($0)] } ?? []))
			.joined(separator: ", ")))
		.accessibilityAddTraits(.isHeader)
	}

	/// How long ago, for days before yesterday; then the number of entries.
	private var detail: String {
		let calendar = Calendar.autoupdatingCurrent
		var parts: [String] = []
		if calendar.isDateInToday(date) {
			parts.append(ZagAppLanguage.localized("Today"))
		} else if calendar.isDateInYesterday(date) {
			parts.append(ZagAppLanguage.localized("Yesterday"))
		} else {
			let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date),
											   to: calendar.startOfDay(for: now)).day ?? 0
			parts.append(ZagAppLanguage.counted("{0} days ago", count: days, fallback: ZagAppLanguage.formatted("\(days) days ago")))
		}
		if let count { parts.append(entries(count)) }
		return parts.joined(separator: " · ")
	}

	private func entries(_ count: Int) -> String {
		count == 1 ? ZagAppLanguage.localized("1 entry") : ZagAppLanguage.counted("{0} entries", count: count, fallback: ZagAppLanguage.formatted("\(count) entries"))
	}
}

/// The News calendar tile (the Zag Containers block's date), drawn natively
/// and small: the month on a gradient strip, the day, and the year when it
/// isn't this year. The strip is the theme colour, edged with the News
/// gradient's cyan and violet.
struct ZagCalendarTile: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	let date: Date
	let now: Date
	var width: CGFloat = 40
	@AppStorage("Feather.userTintColor") private var themeColorHex = "#0090FF"
	@Environment(\.colorScheme) private var colorScheme

	private var scale: CGFloat { width / 58 }
	private var showsYear: Bool {
		let calendar = Calendar.autoupdatingCurrent
		return calendar.component(.year, from: date) != calendar.component(.year, from: now)
	}

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		let shape = RoundedRectangle(cornerRadius: 15 * scale, style: .continuous)
		VStack(spacing: 0) {
			Text(date.formatted(.dateTime.month(.abbreviated)).uppercased())
				.font(.system(size: max(10 * scale, 7.5), weight: .heavy))
				.tracking(1.2 * scale)
				.foregroundStyle(.white)
				.lineLimit(1)
				.minimumScaleFactor(0.6)
				.frame(maxWidth: .infinity)
				.padding(.vertical, 4 * scale + 1)
				.background {
					ZStack {
						Color(hex: themeColorHex)
						LinearGradient(colors: [Color(red: 0.075, green: 0.835, blue: 0.929).opacity(0.75), .clear,
												Color(red: 0.737, green: 0.267, blue: 0.898).opacity(0.75)],
									   startPoint: .leading, endPoint: .trailing)
					}
				}
			Text(date.formatted(.dateTime.day()))
				.font(.system(size: 25 * scale + 2, weight: .heavy, design: .rounded))
				.monospacedDigit()
				.foregroundStyle(.primary)
				.lineLimit(1)
				.minimumScaleFactor(0.6)
				.padding(.top, 5 * scale)
				.padding(.bottom, showsYear ? 0 : 6 * scale)
			if showsYear {
				Text(date.formatted(.dateTime.year()))
					.font(.system(size: max(10 * scale, 7.5), weight: .semibold))
					.tracking(0.6 * scale)
					.foregroundStyle(.secondary)
					.lineLimit(1)
					.minimumScaleFactor(0.6)
					.padding(.bottom, 5 * scale)
			}
		}
		.frame(width: width)
		.background(.thinMaterial, in: shape)
		.clipShape(shape)
		.overlay { shape.strokeBorder(Color(red: 0.63, green: 0.71, blue: 1).opacity(colorScheme == .dark ? 0.28 : 0.4), lineWidth: 0.75) }
		.shadow(color: .black.opacity(colorScheme == .dark ? 0.35 : 0.12), radius: 6, y: 3)
		.dynamicTypeSize(...DynamicTypeSize.xxLarge)
		.accessibilityHidden(true)
	}
}

/// One app's artwork with its repository logo, or a batch's first apps
/// fanned out.
struct ZagActivityArtworkStack: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	let item: ZagAppActivityItem
	let size: CGFloat

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		if item.members.count > 1 {
			let small = (size * 0.68).rounded()
			let step = (size - small) / 2
			ZStack(alignment: .topLeading) {
				ForEach(Array(item.members.prefix(3).enumerated()), id: \.element.id) { index, member in
					ZagActivityArtworkView(artwork: member.artwork, symbol: "app.dashed", size: small)
						.overlay {
							RoundedRectangle(cornerRadius: small * 0.225, style: .continuous)
								.strokeBorder(Color(uiColor: .systemBackground).opacity(0.85), lineWidth: 1.5)
						}
						.offset(x: CGFloat(index) * step, y: CGFloat(index) * step)
				}
			}
			.frame(width: size, height: size, alignment: .topLeading)
			.accessibilityHidden(true)
		} else {
			ZStack(alignment: .bottomLeading) {
				ZagActivityArtworkView(artwork: item.artwork, symbol: ZagActivityRowText.symbol(item), size: size)
				if item.outcome.isAppOutcome, let icon = item.source?.iconURL.flatMap(URL.init(string:)) {
					ZagRepositoryIconBadge(url: icon, iconSize: size)
						.accessibilityHidden(true)
				}
			}
		}
	}
}

/// Why older rows say less: what earlier versions recorded, and how to read
/// a Signed row from that time.
private struct ZagActivityEarlierRecordsNote: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	let since: Date?

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		HStack(alignment: .top, spacing: 12) {
			Image(systemName: "clock.arrow.circlepath")
				.font(.title3)
				.foregroundStyle(.secondary)
				.accessibilityHidden(true)
			VStack(alignment: .leading, spacing: 4) {
				Text(verbatim: ZagAppLanguage.localized("About Earlier Records"))
					.font(.subheadline.weight(.semibold))
				Text(since.map { ZagAppLanguage.dynamic("Before {0}, Zag Store recorded only updates and certificate signing, so apps installed then appear as Signed.", arguments: [ZagAppLanguage.argument($0.formatted(date: .long, time: .omitted))], fallback: ZagAppLanguage.formatted("Before \($0.formatted(date: .long, time: .omitted)), Zag Store recorded only updates and certificate signing, so apps installed then appear as Signed.")) }
					 ?? ZagAppLanguage.localized("Earlier versions of Zag Store recorded only updates and certificate signing, so apps installed then appear as Signed."))
				Text(verbatim: ZagAppLanguage.localized("On This Device marks a signed app that is installed now. Rows with a dashed outline come from these records."))
			}
			.font(.footnote)
			.foregroundStyle(.secondary)
			.fixedSize(horizontal: false, vertical: true)
		}
		.padding(14)
		.frame(maxWidth: .infinity, alignment: .leading)
		.background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
		.accessibilityElement(children: .combine)
	}
}

/// The first visit: what will appear here, and where to start.
private struct ZagActivityWelcome: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	let open: (ZagStoreRoute) -> Void
	@AppStorage("Feather.userTintColor") private var themeColorHex = "#0090FF"

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		let tint = Color(hex: themeColorHex)
		VStack(spacing: 16) {
			ZStack {
				Circle().fill(tint.opacity(0.12)).frame(width: 84, height: 84)
				Image(systemName: "waveform.path.ecg")
					.font(.system(size: 34, weight: .medium))
					.foregroundStyle(tint)
			}
			.accessibilityHidden(true)
			VStack(spacing: 6) {
				Text(verbatim: ZagAppLanguage.localized("Nothing Here Yet"))
					.font(.title3.weight(.semibold))
				Text(verbatim: ZagAppLanguage.localized("Every app you get, sign, install, update or refresh is recorded here, with what changed and when."))
					.font(.subheadline)
					.foregroundStyle(.secondary)
					.multilineTextAlignment(.center)
			}
			VStack(spacing: 0) {
				step("square.stack.3d.up", "Get an app from Sources", route: .sources)
				ZagActivityDivider(leading: 52)
				step("signature", "Sign and install it from Apps", route: .apps)
				ZagActivityDivider(leading: 52)
				step("arrow.up.circle", "Updates and refreshes are recorded automatically", route: nil)
			}
			.background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
		}
		.frame(maxWidth: .infinity)
		.padding(.top, 12)
	}

	@ViewBuilder
	private func step(_ symbol: String, _ title: String, route: ZagStoreRoute?) -> some View {
		let label = HStack(spacing: 12) {
			Image(systemName: symbol)
				.font(.body)
				.foregroundStyle(Color(hex: themeColorHex))
				.frame(width: 26)
			Text(verbatim: ZagAppLanguage.localized(title))
				.font(.subheadline)
				.foregroundStyle(.primary)
				.multilineTextAlignment(.leading)
			Spacer(minLength: 0)
			if route != nil {
				Image(systemName: "chevron.forward")
					.font(.caption.weight(.semibold))
					.foregroundStyle(.tertiary)
			}
		}
		.padding(.horizontal, 14)
		.padding(.vertical, 12)
		.contentShape(Rectangle())
		if let route {
			Button { open(route) } label: { label }
				.buttonStyle(ZagActivityRowButtonStyle())
		} else {
			label.accessibilityElement(children: .combine)
		}
	}
}

// MARK: - Artwork

/// A fixed-size icon slot: real artwork when it can be shown, otherwise the
/// operation's symbol on a neutral tile. The size never changes, so rows do
/// not reflow while artwork loads.
struct ZagActivityArtworkView: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	let artwork: ZagActivityArtwork
	let symbol: String
	var size: CGFloat = 44

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		ZStack {
			switch artwork {
			case .localFile(let url):
				ZagLocalArtwork(url: url, size: size) { placeholder }
			case .remote(let url):
				LazyImage(url: url) { state in
					if let image = state.image {
						image.appIconStyle(size: size)
					} else {
						placeholder
					}
				}
			case .none:
				placeholder
			}
		}
		.frame(width: size, height: size)
		.accessibilityHidden(true)
	}

	private var placeholder: some View {
		RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
			.fill(Color(uiColor: .tertiarySystemFill))
			.overlay {
				Image(systemName: symbol)
					.font(.system(size: size * 0.42, weight: .regular))
					.foregroundStyle(.secondary)
			}
			.frame(width: size, height: size)
	}
}

/// Decodes local icon files off the main thread once and keeps them in a
/// small memory cache, so scrolling history never re-reads the disk.
private struct ZagLocalArtwork<Placeholder: View>: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	let url: URL
	let size: CGFloat
	@ViewBuilder let placeholder: () -> Placeholder
	@State private var image: UIImage?

	private static var cache: NSCache<NSURL, UIImage> {
		ZagLocalArtworkCache.shared
	}

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		Group {
			if let image = image ?? Self.cache.object(forKey: url as NSURL) {
				Image(uiImage: image).appIconStyle(size: size)
			} else {
				placeholder()
			}
		}
		.task(id: url) {
			guard Self.cache.object(forKey: url as NSURL) == nil else { return }
			let pixel = size * 3
			let loaded = await Task.detached(priority: .utility) { () -> UIImage? in
				guard let source = UIImage(contentsOfFile: url.path) else { return nil }
				return source.preparingThumbnail(of: CGSize(width: pixel, height: pixel)) ?? source
			}.value
			if let loaded {
				Self.cache.setObject(loaded, forKey: url as NSURL)
				image = loaded
			}
		}
	}
}

private enum ZagLocalArtworkCache {
	static let shared: NSCache<NSURL, UIImage> = {
		let cache = NSCache<NSURL, UIImage>()
		cache.countLimit = 200
		return cache
	}()
}

// MARK: - Shared surfaces

/// The grouped surface Activity and Devices share: one continuous rounded
/// container per section, full width.
struct ZagActivityGroup<Content: View>: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@ViewBuilder let content: () -> Content
	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		VStack(spacing: 0) { content() }
			.frame(maxWidth: .infinity, alignment: .leading)
			.background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
			.clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
	}
}

struct ZagActivityDivider: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	var leading: CGFloat = 70
	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		Rectangle()
			.fill(Color(uiColor: .separator))
			.frame(height: ZagListLayout.separatorHeight)
			.padding(.leading, leading)
	}
}

struct ZagActivityRowButtonStyle: ButtonStyle {
	func makeBody(configuration: Configuration) -> some View {
		configuration.label
			.background(configuration.isPressed ? Color.primary.opacity(0.08) : Color.clear)
	}
}

/// The outcome as a small tinted capsule, in the detail header.
struct ZagActivityOutcomeBadge: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	let outcome: ZagActivityOutcome
	var muted = false

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		Text(verbatim: ZagAppLanguage.localized(outcome.title))
			.font(.caption2.weight(.semibold))
			.lineLimit(1)
			.padding(.horizontal, 7)
			.padding(.vertical, 2.5)
			.foregroundStyle(muted ? Color.secondary : outcome.tint)
			.background((muted ? Color.secondary : outcome.tint).opacity(0.14), in: Capsule())
			.fixedSize()
	}
}

// MARK: - Actions

/// What can be done about an entry: in its context menu and its details.
struct ZagActivityActionButtons: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	let item: ZagAppActivityItem
	@ObservedObject private var transactions = ZagUpdateTransactionManager.shared
	@ObservedObject private var updates = UpdateManager.shared
	@Environment(\.zagAccountClose) private var closeAccount

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		if let updateID = item.updateID, item.isProblem,
		   let update = updates.updates.first(where: { $0.id == updateID }),
		   transactions.isRetryable(update) || transactions.stage(for: update) == nil {
			Button {
				retry(update)
			} label: { Label(ZagAppLanguage.localized("Retry Update"), systemImage: "arrow.clockwise") }
		}
		if let bundle = item.bundleIdentifier, item.members.isEmpty, !item.isZagStore,
		   [.installed, .updated, .refreshed].contains(item.outcome) {
			Button {
				UIApplication.openApp(with: bundle)
			} label: { Label(ZagAppLanguage.localized("Open App"), systemImage: "arrow.up.forward.app") }
		}
		if item.isProblem, item.attribution != nil || item.outcome == .failed && item.updateID == nil {
			Button {
				closeAccount?()
				_ = ZagStoreRouter.open(ZagStoreRoute.apps.url)
			} label: { Label(ZagAppLanguage.localized("Resolve in Apps"), systemImage: "wrench.and.screwdriver") }
		}
		if let message = item.failureMessage {
			Button {
				UIPasteboard.general.string = "\(item.appName): \(message)"
			} label: { Label(ZagAppLanguage.localized("Copy Error"), systemImage: "doc.on.doc") }
		}
	}

	/// The same path as the Apps page and background updates: prepare, then
	/// install the prepared copy. Outcomes are recorded by the manager.
	private func retry(_ update: UpdateManager.AvailableUpdate) {
		Task {
			do {
				let signedUUID = try await transactions.prepareAsync(update)
				_ = try await transactions.installPreparedUpdate(signedUUID: signedUUID)
			} catch {
				ZagLogger.shared.warning("Activity", "Retry did not finish: \(error.localizedDescription)")
			}
		}
	}
}

// MARK: - Detail

struct ZagActivityItemRoute: Hashable {
	let id: String
}

/// Resolves a pushed entry against the current history, so details stay
/// right while history changes underneath.
struct ZagActivityDetailRoute: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	let route: ZagActivityItemRoute
	@ObservedObject var model: ZagAppActivityModel

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		if let item = model.items.first(where: { $0.id == route.id }) {
			ZagActivityDetailView(item: item, onDevice: item.bundleIdentifier.map(model.installedNow.contains) == true,
								  onDeviceIsLive: model.installedNowIsLive)
		} else {
			Text(verbatim: ZagAppLanguage.localized("This activity is no longer in the history."))
				.foregroundStyle(.secondary)
				.frame(maxWidth: .infinity, maxHeight: .infinity)
		}
	}
}

private struct ZagActivityDetailView: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	let item: ZagAppActivityItem
	let onDevice: Bool
	let onDeviceIsLive: Bool

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		List {
			Section {
				HStack(spacing: 14) {
					ZagActivityArtworkStack(item: item, size: 62)
					VStack(alignment: .leading, spacing: 4) {
						ZagActivityOutcomeBadge(outcome: item.outcome, muted: item.isFailure && item.resolved)
						Text(item.appName).font(.title3.weight(.semibold)).lineLimit(2)
						if let detail = ZagActivityRowText.detail(item), !item.isFailure {
							Text(detail).font(.subheadline).foregroundStyle(.secondary)
						}
					}
				}
				.padding(.vertical, 4)
				.accessibilityElement(children: .combine)
			}
			if let message = item.failureMessage {
				Section(ZagAppLanguage.localized("What Happened")) {
					Text(message).textSelection(.enabled)
					if item.resolved {
						Text(verbatim: ZagAppLanguage.localized("A later attempt succeeded."))
							.font(.footnote)
							.foregroundStyle(.secondary)
					} else if item.failureNeedsUser {
						Text(verbatim: ZagAppLanguage.localized("Zag Store will not retry this automatically until it is resolved."))
							.font(.footnote)
							.foregroundStyle(.secondary)
					}
				}
			}
			Section(ZagAppLanguage.localized("Details")) {
				// "Thu, 10 Dec 2026 at 12:36 am"; VoiceOver reads the whole date.
				LabeledContent(ZagAppLanguage.localized("Date"), value: ZagActivityTimestamp.detail(item.date, calendar: .autoupdatingCurrent,
																		   locale: .autoupdatingCurrent))
					.accessibilityElement(children: .ignore)
					.accessibilityLabel(Text(verbatim: ZagAppLanguage.localized("Date")))
					.accessibilityValue(Text(ZagActivityTimestamp.full(item.date, calendar: .autoupdatingCurrent,
																	   locale: .autoupdatingCurrent)))
				if let version = item.version {
					LabeledContent(item.outcome == .updated ? ZagAppLanguage.localized("New Version") : ZagAppLanguage.localized("Version"), value: version)
				}
				if let previous = item.previousVersion, item.outcome == .updated {
					LabeledContent(ZagAppLanguage.localized("Previous Version"), value: previous)
				}
				if let source = item.source, item.outcome.isAppOutcome {
					LabeledContent(ZagAppLanguage.localized("Source"), value: source.name)
				}
				if let attribution = item.attribution {
					LabeledContent(ZagAppLanguage.localized("Signed With"), value: attribution)
				}
				if let bytes = item.bytes {
					LabeledContent(ZagAppLanguage.localized("Space Freed"), value: ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
				}
				if let bundle = item.bundleIdentifier, item.members.isEmpty {
					LabeledContent(ZagAppLanguage.localized("Bundle ID")) { Text(bundle).textSelection(.enabled) }
				}
				if item.outcome.isAppOutcome, item.members.isEmpty, item.bundleIdentifier != nil, !item.isZagStore {
					LabeledContent(ZagAppLanguage.localized("On This Device Now"), value: onDevice
								   ? (onDeviceIsLive ? ZagAppLanguage.localized("Yes") : ZagAppLanguage.localized("Yes, when last checked"))
								   : ZagAppLanguage.localized("Not that Zag Store knows"))
				}
			}
			if item.isLegacy {
				Section {
					Text(verbatim: item.outcome == .signed
						 ? ZagAppLanguage.localized("Recorded by an earlier version of Zag Store, which didn't record installations. Whether this copy was installed then isn't known.")
						 : ZagAppLanguage.localized("Recorded by an earlier version of Zag Store, which kept less detail."))
						.font(.footnote)
						.foregroundStyle(.secondary)
				}
			}
			if !item.members.isEmpty {
				Section(item.outcome.isAppOutcome ? ZagAppLanguage.localized("Apps") : ZagAppLanguage.localized("Items")) {
					ForEach(item.members) { member in
						HStack(spacing: 12) {
							ZagActivityArtworkView(artwork: member.artwork, symbol: "app.dashed", size: 32)
							Text(member.name)
							Spacer()
							if let version = member.version {
								Text(version).foregroundStyle(.secondary).monospacedDigit()
							}
						}
					}
				}
			} else if item.milestones.count > 1 {
				Section(ZagAppLanguage.localized("Steps")) {
					ForEach(Array(item.milestones.enumerated()), id: \.offset) { _, milestone in
						HStack(spacing: 10) {
							Image(systemName: milestone.failed ? "xmark.circle.fill" : "checkmark.circle.fill")
								.foregroundStyle(milestone.failed ? Color.red : Color.accentColor)
								.accessibilityHidden(true)
							VStack(alignment: .leading, spacing: 2) {
								Text(verbatim: ZagAppLanguage.localized(milestone.title))
								if let detail = milestone.detail {
									Text(detail).font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
								}
							}
							Spacer()
							Text(milestone.date.formatted(date: .omitted, time: .shortened))
								.font(.footnote)
								.foregroundStyle(.secondary)
						}
						.accessibilityElement(children: .combine)
					}
				}
			}
			Section { ZagActivityActionButtons(item: item) }
		}
		.navigationTitle(item.outcome.title)
		.navigationBarTitleDisplayMode(.inline)
	}
}
