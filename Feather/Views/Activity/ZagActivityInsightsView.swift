import SwiftUI
import NukeUI

// Insights: what the history adds up to. App and Account Activity use the
// page's own scope tabs; the period is a separate control inside App's
// outcomes. Every figure comes from the history the page shows, and each
// outcome, failure or category opens the timeline filtered to it.

struct ZagActivityInsightsView: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	@ObservedObject var appModel: ZagAppActivityModel
	@ObservedObject var accountModel: ZagAccountActivityModel
	/// Opens the page on this scope with these filters, then closes.
	let apply: (ZagActivityScope, ZagActivityViewState) -> Void
	@Environment(\.dismiss) private var dismiss
	@Environment(\.dynamicTypeSize) private var typeSize
	@State private var scopeRaw: String
	@State private var periodRaw = ZagActivityPeriod.week.rawValue
	@State private var figures: Figures?

	init(scope: ZagActivityScope, appModel: ZagAppActivityModel, accountModel: ZagAccountActivityModel,
		 apply: @escaping (ZagActivityScope, ZagActivityViewState) -> Void) {
		self.appModel = appModel
		self.accountModel = accountModel
		self.apply = apply
		_scopeRaw = State(initialValue: scope.rawValue)
	}

	private var scope: ZagActivityScope { ZagActivityScope(rawValue: scopeRaw) ?? .app }
	private var period: ZagActivityPeriod { ZagActivityPeriod(rawValue: periodRaw) ?? .week }

	/// Everything App Insights shows for one period, worked out once.
	struct Figures: Equatable {
		let insights: ZagActivityInsights
		let trend: ZagActivityTrend
		/// The same length of time just before, for 7 and 30 days.
		let previous: ZagAppActivitySummary?
		let total: Int
		let earlier: Int
	}

	private struct Key: Equatable {
		let period: ZagActivityPeriod
		let revision: Int
		let installed: Set<String>
	}

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		NavigationStack {
			ScrollView {
				VStack(alignment: .leading, spacing: 22) {
					ZagScopeBar(
						selection: $scopeRaw,
						titles: ["App Activity", "Account Activity"],
						values: [ZagActivityScope.app.rawValue, ZagActivityScope.account.rawValue]
					)
					.frame(maxWidth: .infinity)
					.frame(height: ZagScopeBar.controlHeight)
					.accessibilityLabel(ZagAppLanguage.localized("Activity Type"))

					switch scope {
					case .app: appInsights
					case .account: accountInsights
					}
				}
				.padding(.horizontal, 16)
				.padding(.top, 8)
				.padding(.bottom, 28)
				.frame(maxWidth: 820)
				.frame(maxWidth: .infinity)
			}
			.background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
			.navigationTitle(ZagAppLanguage.localized("Insights"))
			.navigationBarTitleDisplayMode(.inline)
			.toolbar {
				// The popups' close button (the Avatar popup, Repository Health).
				ToolbarItem(placement: .topBarTrailing) {
					Button { dismiss() } label: {
						Image(systemName: "xmark")
					}
					.tint(.primary)
					.accessibilityLabel(ZagAppLanguage.localized("Close"))
				}
			}
			.task(id: Key(period: period, revision: appModel.revision, installed: appModel.installedNow)) {
				recompute()
			}
		}
	}

	private func recompute() {
		let now = Date()
		let calendar = Calendar.autoupdatingCurrent
		let items = ZagAppActivityTimeline.restricted(appModel.items, period: period, day: nil, now: now, calendar: calendar)
		var previous: ZagAppActivitySummary?
		if period != .all, let start = period.start(now: now, calendar: calendar),
		   let earlier = calendar.date(byAdding: .day, value: period == .week ? -7 : -30, to: start) {
			previous = .make(items: appModel.items.filter { $0.date >= earlier && $0.date < start })
		}
		let next = Figures(
			insights: ZagActivityInsights.make(items, installedNow: appModel.installedNow),
			trend: .make(appModel.items, period: period, now: now, calendar: calendar),
			previous: previous,
			total: items.reduce(0) { $0 + $1.count },
			earlier: items.filter(\.isLegacy).reduce(0) { $0 + $1.count })
		if next != figures { figures = next }
	}

	private func show(_ filter: ZagAppActivityFilter) {
		apply(.app, ZagActivityViewState(filter: filter, period: period))
		dismiss()
	}

	// MARK: App

	@ViewBuilder
	private var appInsights: some View {
		outcomes
		if let figures {
			if figures.trend.total > 0 { trend(figures.trend) }
			if let rate = figures.insights.successRate { reliability(figures.insights, rate: rate) }
			if !figures.insights.topApps.isEmpty {
				ZagInsightsPanel(title: ZagAppLanguage.localized("Most Active Apps")) {
					ranked(figures.insights.topApps) { entry in
						ZagActivityArtworkView(artwork: entry.artwork, symbol: "app.dashed", size: 36)
					}
				}
			}
			if !figures.insights.topSources.isEmpty {
				ZagInsightsPanel(title: ZagAppLanguage.localized("Repositories")) {
					ranked(figures.insights.topSources) { entry in
						ZagInsightsRepositoryIcon(url: entry.iconURL)
					}
				}
			}
			if figures.insights.summary.signed > 0 { onDevice(figures.insights) }
			if figures.earlier > 0 || figures.insights.hasEarlierRecords { completeness(figures) }
		}
	}

	/// The period, then Updated, Installed and Signed as on the page, then
	/// the other outcomes on one line.
	private var outcomes: some View {
		let summary = figures?.insights.summary ?? .make(items: [])
		let previous = figures?.previous
		let wide = typeSize.isAccessibilitySize
		let layout = wide ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(alignment: .top, spacing: 8))
		return ZagInsightsPanel(title: ZagAppLanguage.localized("Outcomes")) {
			VStack(alignment: .leading, spacing: 14) {
				ZagScopeBar(
					selection: $periodRaw,
					titles: ["7 Days", "30 Days", "All Time"],
					values: [ZagActivityPeriod.week.rawValue, ZagActivityPeriod.month.rawValue, ZagActivityPeriod.all.rawValue]
				)
				.frame(maxWidth: .infinity)
				.frame(height: ZagScopeBar.controlHeight)
				.accessibilityLabel(ZagAppLanguage.localized("Period"))

				layout {
					ZagActivityStatTile(filter: .updated, count: summary.updated, previous: previous?.updated, wide: wide) { show(.updated) }
					ZagActivityStatTile(filter: .installed, count: summary.installed, previous: previous?.installed, wide: wide) { show(.installed) }
					ZagActivityStatTile(filter: .signed, count: summary.signed, previous: previous?.signed, wide: wide) { show(.signed) }
				}

				let chips = wide ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
				chips {
					chip(.refreshed, summary.refreshed, tint: ZagActivityOutcome.refreshed.tint)
					chip(.imported, summary.imported, tint: ZagActivityOutcome.imported.tint)
					chip(.problems, summary.problems, tint: .red)
				}
			}
		} footer: {
			Text(period == .all
				 ? ZagAppLanguage.localized("Each figure counts apps: refreshing three apps at once counts three.")
				 : ZagAppLanguage.dynamic("Each figure counts apps: refreshing three apps at once counts three. Arrows compare with the {0} days before.", arguments: [ZagAppLanguage.argument(period == .week ? 7 : 30)], fallback: ZagAppLanguage.formatted("Each figure counts apps: refreshing three apps at once counts three. Arrows compare with the \(period == .week ? 7 : 30) days before.")))
		}
	}

	private func chip(_ filter: ZagAppActivityFilter, _ count: Int, tint: Color) -> some View {
		Button { show(filter) } label: {
			HStack(spacing: 6) {
				Circle().fill(tint).frame(width: 7, height: 7)
				Text(verbatim: ZagAppLanguage.localized(filter.title))
					.font(.footnote.weight(.medium))
					.foregroundStyle(.primary)
					.lineLimit(1)
					.minimumScaleFactor(0.75)
				Spacer(minLength: 2)
				Text(count.formatted())
					.font(.footnote.weight(.semibold).monospacedDigit())
					.foregroundStyle(count > 0 ? Color.primary : Color.secondary)
					.modifier(ZagNumericTextTransition(value: count))
			}
			.padding(.horizontal, 10)
			.padding(.vertical, 8)
			.frame(maxWidth: .infinity)
			.background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
			.contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
		}
		.buttonStyle(ZagActivityTileButtonStyle())
		.accessibilityElement(children: .ignore)
		.accessibilityLabel(Text("\(filter.title), \(count.formatted())"))
		.accessibilityHint(ZagAppLanguage.localized("Shows these entries"))
	}

	/// Stacked bars in the outcome colours: a day each, or a month each for
	/// longer histories.
	private func trend(_ trend: ZagActivityTrend) -> some View {
		ZagInsightsPanel(title: ZagAppLanguage.localized("Over Time")) {
			ZagInsightsTrendChart(trend: trend)
				.accessibilityElement(children: .ignore)
				.accessibilityLabel(Text(trendDescription(trend)))
			HStack(spacing: 12) {
				ForEach([ZagActivityPulse.Kind.updated, .installed, .signed, .refreshed], id: \.self) { kind in
					HStack(spacing: 4) {
						Circle().fill(kind.tint).frame(width: 7, height: 7)
						Text(verbatim: ZagAppLanguage.localized(ZagAppActivityFilter(kind: kind).title))
					}
				}
			}
			.font(.caption2)
			.foregroundStyle(.secondary)
			.accessibilityHidden(true)
		} footer: {
			Text(trend.unit == .day
				 ? ZagAppLanguage.localized("Each bar is a day.")
				 : trend.isTruncated ? ZagAppLanguage.localized("Each bar is a month; the last 12 are shown.") : ZagAppLanguage.localized("Each bar is a month."))
		}
	}

	private func trendDescription(_ trend: ZagActivityTrend) -> String {
		guard let busiest = trend.buckets.max(by: { $0.total < $1.total }), busiest.total > 0 else { return "" }
		let date = busiest.start.formatted(trend.unit == .day ? .dateTime.weekday(.wide).day().month(.wide)
										   : .dateTime.month(.wide).year())
		return ZagAppLanguage.dynamic("{0} entries. Busiest: {1}, with {2}.", arguments: [ZagAppLanguage.argument(trend.total), ZagAppLanguage.argument(date), ZagAppLanguage.argument(busiest.total)], fallback: ZagAppLanguage.formatted("\(trend.total) entries. Busiest: \(date), with \(busiest.total)."))
	}

	/// The share of finished operations that succeeded, as a ring.
	private func reliability(_ insights: ZagActivityInsights, rate: Double) -> some View {
		let tint: Color = rate >= 0.9 ? .green : rate >= 0.7 ? .orange : .red
		let percent = rate.formatted(.percent.precision(.fractionLength(0)))
		return ZagInsightsPanel(title: ZagAppLanguage.localized("Reliability")) {
			HStack(spacing: 16) {
				ZStack {
					Circle().stroke(tint.opacity(0.16), lineWidth: 8)
					Circle()
						.trim(from: 0, to: rate)
						.stroke(tint, style: StrokeStyle(lineWidth: 8, lineCap: .round))
						.rotationEffect(.degrees(-90))
					Text(percent)
						.font(.system(.headline, design: .rounded, weight: .bold))
						.monospacedDigit()
						.minimumScaleFactor(0.6)
				}
				.frame(width: 66, height: 66)
				.accessibilityHidden(true)
				VStack(alignment: .leading, spacing: 4) {
					Text(insights.operations == 1
						 ? ZagAppLanguage.localized("1 operation")
						 : ZagAppLanguage.counted("{0} operations", count: insights.operations, fallback: ZagAppLanguage.formatted("\(insights.operations) operations")))
						.font(.headline)
					Text(insights.failures == 0
						 ? ZagAppLanguage.localized("All succeeded")
						 : insights.failures == 1 ? ZagAppLanguage.localized("1 failed") : ZagAppLanguage.template("{0} failed", arguments: [ZagAppLanguage.argument(insights.failures)]))
						.font(.subheadline)
						.foregroundStyle(.secondary)
					if insights.failures > 0 {
						Button(ZagAppLanguage.localized("Show Problems")) { show(.problems) }
							.font(.subheadline.weight(.semibold))
							.accessibilityHint(ZagAppLanguage.localized("Shows these entries"))
					}
				}
				Spacer(minLength: 0)
			}
			.accessibilityElement(children: .contain)
			.accessibilityLabel(Text(verbatim: ZagAppLanguage.template("{0} of {1} operations succeeded", arguments: [ZagAppLanguage.argument(percent), ZagAppLanguage.argument(insights.operations)])))
		} footer: {
			Text(verbatim: ZagAppLanguage.localized("Signing, installing, updating and refreshing; imports aren't counted."))
		}
	}

	private func ranked<Icon: View>(_ entries: [ZagActivityInsights.Ranked],
									@ViewBuilder icon: @escaping (ZagActivityInsights.Ranked) -> Icon) -> some View {
		let most = max(entries.map(\.count).max() ?? 1, 1)
		return VStack(spacing: 12) {
			ForEach(entries) { entry in
				HStack(spacing: 12) {
					icon(entry)
					VStack(alignment: .leading, spacing: 5) {
						HStack(alignment: .firstTextBaseline) {
							Text(entry.name).font(.subheadline.weight(.semibold)).lineLimit(1)
							Spacer(minLength: 8)
							Text(entry.count.formatted())
								.font(.subheadline.weight(.semibold).monospacedDigit())
								.foregroundStyle(.secondary)
						}
						ZagInsightsShareBar(part: entry.count, whole: most, tint: Color.accentColor.opacity(0.75), height: 5)
					}
				}
				.accessibilityElement(children: .ignore)
				.accessibilityLabel(Text("\(entry.name), \(entry.count.formatted())"))
			}
		}
	}

	/// Signed apps in the period that are on the device now: present state,
	/// labelled as such, beside the signing history.
	private func onDevice(_ insights: ZagActivityInsights) -> some View {
		let signed = insights.summary.signed
		let present = insights.signedNowInstalled
		return ZagInsightsPanel(title: ZagAppLanguage.localized("On This Device")) {
			VStack(alignment: .leading, spacing: 8) {
				HStack(alignment: .firstTextBaseline, spacing: 6) {
					Text(present.formatted())
						.font(.system(.title2, design: .rounded, weight: .bold))
						.monospacedDigit()
					Text(ZagAppLanguage.dynamic("of {0} signed apps are on this {1} now", arguments: [ZagAppLanguage.argument(signed), ZagAppLanguage.argument(ZagDeviceWording.noun)], fallback: ZagAppLanguage.formatted("of \(signed) signed apps are on this \(ZagDeviceWording.noun) now")))
						.font(.subheadline)
						.foregroundStyle(.secondary)
						.fixedSize(horizontal: false, vertical: true)
				}
				ZagInsightsShareBar(part: present, whole: signed, tint: ZagActivityOutcome.installed.tint)
			}
			.accessibilityElement(children: .combine)
		} footer: {
			Text(appModel.installedNowIsLive
				 ? ZagAppLanguage.dynamic("From this {0}'s app list. A signed app that is installed now may have been installed by Zag Store or another way.", arguments: [ZagAppLanguage.argument(ZagDeviceWording.noun)], fallback: ZagAppLanguage.formatted("From this \(ZagDeviceWording.noun)'s app list. A signed app that is installed now may have been installed by Zag Store or another way."))
				 : ZagAppLanguage.localized("From the app list Zag Store last confirmed. Check Installed Apps in More to read it again."))
		}
	}

	/// How much of the period has full records.
	private func completeness(_ figures: Figures) -> some View {
		let complete = figures.total - figures.earlier
		return ZagInsightsPanel(title: ZagAppLanguage.localized("Record Completeness")) {
			VStack(alignment: .leading, spacing: 8) {
				HStack(alignment: .firstTextBaseline, spacing: 6) {
					Text(complete.formatted())
						.font(.system(.title2, design: .rounded, weight: .bold))
						.monospacedDigit()
					Text(ZagAppLanguage.dynamic("of {0} entries have full records", arguments: [ZagAppLanguage.argument(figures.total)], fallback: ZagAppLanguage.formatted("of \(figures.total) entries have full records")))
						.font(.subheadline)
						.foregroundStyle(.secondary)
						.fixedSize(horizontal: false, vertical: true)
				}
				ZagInsightsShareBar(part: complete, whole: figures.total, tint: .accentColor)
				if figures.insights.earlierSigned > 0 {
					LabeledContent(ZagAppLanguage.localized("Signed in earlier records"), value: figures.insights.earlierSigned.formatted())
						.font(.subheadline)
				}
			}
			.accessibilityElement(children: .combine)
		} footer: {
			Text(appModel.recordingSince.map {
				ZagAppLanguage.dynamic("Before {0}, Zag Store recorded only updates and certificate signing. Apps installed then appear as Signed, and their installation can't be confirmed after the fact.", arguments: [ZagAppLanguage.argument($0.formatted(date: .long, time: .omitted))], fallback: ZagAppLanguage.formatted("Before \($0.formatted(date: .long, time: .omitted)), Zag Store recorded only updates and certificate signing. Apps installed then appear as Signed, and their installation can't be confirmed after the fact."))
			} ?? ZagAppLanguage.localized("Earlier versions of Zag Store recorded only updates and certificate signing. Apps installed then appear as Signed, and their installation can't be confirmed after the fact."))
		}
	}

	// MARK: Account

	@ViewBuilder
	private var accountInsights: some View {
		let events = accountModel.events
		ZagInsightsPanel(title: ZagAppLanguage.localized("Profile")) {
			VStack(spacing: 10) {
				LabeledContent(ZagAppLanguage.localized("Profile"), value: ZagAppLanguage.localized("Guest"))
				LabeledContent(ZagAppLanguage.localized("Stored"), value: ZagAppLanguage.dynamic("On this {0} only", arguments: [ZagAppLanguage.argument(ZagDeviceWording.noun)], fallback: ZagAppLanguage.formatted("On this \(ZagDeviceWording.noun) only")))
				LabeledContent(ZagAppLanguage.localized("Events"), value: events.count.formatted())
				if let first = events.map(\.occurredAt).min() {
					LabeledContent(ZagAppLanguage.localized("First Recorded"), value: first.formatted(date: .abbreviated, time: .omitted))
				}
			}
			.font(.subheadline)
		} footer: {
			Text(verbatim: ZagAppLanguage.template("Account history is kept apart from app history and never leaves this {0}.", arguments: [String(describing: ZagDeviceWording.noun)]))
		}
		if !accountModel.categories.isEmpty {
			let counts = Dictionary(grouping: events, by: \.category).mapValues(\.count)
			let most = max(counts.values.max() ?? 1, 1)
			ZagInsightsPanel(title: ZagAppLanguage.localized("By Category")) {
				VStack(spacing: 12) {
					ForEach(accountModel.categories, id: \.self) { category in
						let count = counts[category] ?? 0
						Button {
							var state = ZagActivityViewState()
							state.accountCategory = category
							apply(.account, state)
							dismiss()
						} label: {
							VStack(alignment: .leading, spacing: 5) {
								HStack {
									Text(verbatim: ZagAppLanguage.localized(category.title)).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
									Spacer()
									Text(count.formatted())
										.font(.subheadline.weight(.semibold).monospacedDigit())
										.foregroundStyle(.secondary)
									Image(systemName: "chevron.forward")
										.font(.caption.weight(.semibold))
										.foregroundStyle(.tertiary)
								}
								ZagInsightsShareBar(part: count, whole: most, tint: .accentColor, height: 5)
							}
							.contentShape(Rectangle())
						}
						.buttonStyle(.plain)
						.accessibilityElement(children: .ignore)
						.accessibilityLabel(Text("\(category.title), \(count.formatted())"))
						.accessibilityHint(ZagAppLanguage.localized("Shows these entries"))
					}
				}
			}
		}
	}
}

extension ZagAppActivityFilter {
	/// The filter showing a pulse kind's entries.
	init(kind: ZagActivityPulse.Kind) {
		switch kind {
		case .updated: self = .updated
		case .installed: self = .installed
		case .signed: self = .signed
		case .refreshed: self = .refreshed
		case .failed: self = .problems
		case .other: self = .setup
		}
	}
}

/// One Insights section: a title, a frosted pane, and an optional note.
private struct ZagInsightsPanel<Content: View, Footer: View>: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	let title: String
	@ViewBuilder let content: () -> Content
	@ViewBuilder let footer: () -> Footer

	init(title: String, @ViewBuilder content: @escaping () -> Content,
		 @ViewBuilder footer: @escaping () -> Footer) {
		self.title = title
		self.content = content
		self.footer = footer
	}

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		VStack(alignment: .leading, spacing: 8) {
			Text(title)
				.font(.title3.weight(.bold))
				.accessibilityAddTraits(.isHeader)
			VStack(alignment: .leading, spacing: 12) { content() }
				.padding(16)
				.frame(maxWidth: .infinity, alignment: .leading)
				.background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
				.overlay {
					RoundedRectangle(cornerRadius: 22, style: .continuous)
						.strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.75)
				}
			footer()
				.font(.footnote)
				.foregroundStyle(.secondary)
				.padding(.horizontal, 4)
		}
	}
}

extension ZagInsightsPanel where Footer == EmptyView {
	init(title: String, @ViewBuilder content: @escaping () -> Content) {
		self.init(title: title, content: content, footer: { EmptyView() })
	}
}

/// A part of a whole, as a filled bar.
private struct ZagInsightsShareBar: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	let part: Int
	let whole: Int
	let tint: Color
	var height: CGFloat = 8

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		GeometryReader { proxy in
			Capsule().fill(Color.primary.opacity(0.07))
				.overlay(alignment: .leading) {
					Capsule().fill(tint)
						.frame(width: whole > 0 ? max(proxy.size.width * CGFloat(part) / CGFloat(whole), part > 0 ? height : 0) : 0)
				}
		}
		.frame(height: height)
		.accessibilityHidden(true)
	}
}

/// A repository's icon, as Sources shows it (the same cached image).
private struct ZagInsightsRepositoryIcon: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	let url: URL?

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		Group {
			if let url {
				LazyImage(url: url) { state in
					if let image = state.image {
						image.resizable().scaledToFill()
					} else {
						placeholder
					}
				}
			} else {
				placeholder
			}
		}
		.frame(width: 36, height: 36)
		.clipShape(RoundedRectangle(cornerRadius: 36 * 0.225, style: .continuous))
		.accessibilityHidden(true)
	}

	private var placeholder: some View {
		RoundedRectangle(cornerRadius: 36 * 0.225, style: .continuous)
			.fill(Color.primary.opacity(0.08))
			.overlay { Image(systemName: "square.stack.3d.up").foregroundStyle(.secondary) }
	}
}

/// Stacked bars in the outcome colours, drawn like the page's 7-day strip:
/// no chart framework, so nothing more is loaded at launch.
private struct ZagInsightsTrendChart: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	let trend: ZagActivityTrend
	@Environment(\.accessibilityReduceMotion) private var reduceMotion
	@State private var revealed = false

	private static let height: CGFloat = 120
	private static let kinds: [ZagActivityPulse.Kind] = [.failed, .other, .refreshed, .signed, .installed, .updated]

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		let busiest = max(trend.busiest, 1)
		VStack(alignment: .leading, spacing: 6) {
			HStack(alignment: .bottom, spacing: trend.buckets.count > 14 ? 2 : 5) {
				ForEach(trend.buckets) { bucket in
					bar(bucket, busiest: busiest)
						.frame(maxWidth: .infinity)
				}
			}
			.frame(height: Self.height, alignment: .bottom)
			// The busiest bucket's level, labelled above it.
			.overlay(alignment: .top) {
				Rectangle().fill(Color.primary.opacity(0.06)).frame(height: 0.5)
			}
			.padding(.top, 14)
			.overlay(alignment: .topLeading) {
				Text(busiest.formatted())
					.font(.caption2.monospacedDigit())
					.foregroundStyle(.tertiary)
			}
			HStack {
				if let first = trend.buckets.first { Text(label(first.start)) }
				Spacer()
				if trend.buckets.count > 2 { Text(label(trend.buckets[trend.buckets.count / 2].start)) }
				Spacer()
				if let last = trend.buckets.last { Text(label(last.start)) }
			}
			.font(.caption2)
			.foregroundStyle(.secondary)
		}
		.onAppear {
			guard !revealed else { return }
			if reduceMotion { revealed = true } else {
				withAnimation(.spring(response: 0.6, dampingFraction: 0.85)) { revealed = true }
			}
		}
	}

	@ViewBuilder
	private func bar(_ bucket: ZagActivityTrend.Bucket, busiest: Int) -> some View {
		if bucket.total == 0 {
			Capsule().fill(Color.primary.opacity(0.1)).frame(height: 3)
		} else {
			let kinds = Self.kinds.filter { bucket.count($0) > 0 }
			let height = max(6, Self.height * CGFloat(bucket.total) / CGFloat(busiest)) * (revealed ? 1 : 0.06)
			let spacing: CGFloat = 1.5
			let available = max(height - spacing * CGFloat(kinds.count - 1), 1)
			VStack(spacing: spacing) {
				ForEach(kinds, id: \.self) { kind in
					RoundedRectangle(cornerRadius: 2, style: .continuous)
						.fill(kind.tint)
						.frame(height: max(1.5, available * CGFloat(bucket.count(kind)) / CGFloat(bucket.total)))
				}
			}
		}
	}

	private func label(_ date: Date) -> String {
		trend.unit == .day
			? date.formatted(.dateTime.day().month(.abbreviated))
			: date.formatted(.dateTime.month(.abbreviated).year(.twoDigits))
	}
}
