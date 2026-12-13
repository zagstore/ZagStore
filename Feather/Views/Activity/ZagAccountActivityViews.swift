import SwiftUI

// Account Activity: the local guest profile's own history, on the same
// spine as App Activity and kept apart from it. Only what happened on this
// device is shown; there is no Zag Account sign-in yet, so nothing remote.

struct ZagAccountActivityContent: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	@ObservedObject var model: ZagAccountActivityModel
	@Binding var state: ZagActivityViewState
	let query: String
	@Environment(\.zagInsideAccountPopup) private var insideAccountPopup
	@AppStorage("Feather.userTintColor") private var themeColorHex = "#0090FF"
	@State private var showProfile = false
	@State private var avatarRevision = UUID()

	private var tint: Color { Color(hex: themeColorHex) }

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		let visible = model.visible(category: state.accountCategory, query: query)
		let days = Self.days(visible)
		VStack(alignment: .leading, spacing: 22) {
			identity
			if let category = state.accountCategory {
				Button {
					withAnimation(.easeInOut(duration: 0.22)) { state.accountCategory = nil }
				} label: {
					HStack(spacing: 6) {
						Text(verbatim: ZagAppLanguage.localized(category.title))
						Image(systemName: "xmark").font(.caption2.weight(.bold))
					}
					.font(.subheadline.weight(.medium))
					.foregroundStyle(tint)
					.padding(.horizontal, 12)
					.padding(.vertical, 6)
					.background(tint.opacity(0.12), in: Capsule(style: .continuous))
					.overlay { Capsule(style: .continuous).strokeBorder(tint.opacity(0.3), lineWidth: 0.75) }
				}
				.buttonStyle(.plain)
				.accessibilityLabel(Text(verbatim: ZagAppLanguage.template("Remove filter {0}", arguments: [String(describing: category.title)])))
			}
			if days.isEmpty {
				if model.loaded { empty }
			} else {
				ZagActivityGroup {
					LazyVStack(spacing: 0) {
						ForEach(Array(days.enumerated()), id: \.element.start) { dayIndex, day in
							ZagActivityDayMarker(date: day.start, count: day.events.count, now: Date(),
												 isFirst: dayIndex == 0, isLast: false)
							ForEach(Array(day.events.enumerated()), id: \.element.id) { index, event in
								row(event, isLast: dayIndex == days.count - 1 && index == day.events.count - 1)
							}
						}
					}
					.padding(.vertical, 4)
				}
			}
		}
		.onReceive(NotificationCenter.default.publisher(for: .zagProfileAvatarDidChange)) { _ in avatarRevision = UUID() }
		.sheet(isPresented: $showProfile) {
			ZagAccountPopup(onClose: { showProfile = false })
		}
	}

	/// Who the history belongs to and where it lives. Inside the Avatar
	/// popup the profile is one step back, so no second way into it.
	private var identity: some View {
		HStack(alignment: .top, spacing: 14) {
			ZagGlobalProfileAvatar(revision: avatarRevision, animatedBorder: true)
				.frame(width: 60, height: 60)
				.accessibilityHidden(true)
			VStack(alignment: .leading, spacing: 4) {
				HStack(alignment: .firstTextBaseline, spacing: 8) {
					Text(verbatim: ZagAppLanguage.localized("Guest"))
						.font(.system(.title2, design: .rounded, weight: .semibold))
					Spacer(minLength: 8)
					if !insideAccountPopup {
						Button(ZagAppLanguage.localized("Profile")) { showProfile = true }
							.font(.subheadline.weight(.semibold))
							.buttonStyle(.bordered)
							.buttonBorderShape(.capsule)
							.controlSize(.small)
							.fixedSize()
							.accessibilityHint(ZagAppLanguage.localized("Opens your account and profile"))
					}
				}
				Label(ZagAppLanguage.template("Kept on this {0} only", arguments: [String(describing: ZagDeviceWording.noun)]), systemImage: "lock.fill")
					.font(.footnote)
					.foregroundStyle(.secondary)
				if let latest = model.events.map(\.occurredAt).max() {
					Text(model.events.count == 1
						 ? ZagAppLanguage.dynamic("1 event · latest {0}", arguments: [ZagAppLanguage.argument(latest.formatted(.relative(presentation: .named)))], fallback: ZagAppLanguage.formatted("1 event · latest \(latest.formatted(.relative(presentation: .named)))"))
						 : ZagAppLanguage.dynamic("{0} events · latest {1}", arguments: [ZagAppLanguage.argument(model.events.count), ZagAppLanguage.argument(latest.formatted(.relative(presentation: .named)))], fallback: ZagAppLanguage.formatted("\(model.events.count) events · latest \(latest.formatted(.relative(presentation: .named)))")))
						.font(.footnote)
						.foregroundStyle(.secondary)
				}
			}
		}
		.padding(16)
		.frame(maxWidth: .infinity, alignment: .leading)
		.background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
		.overlay {
			RoundedRectangle(cornerRadius: 22, style: .continuous)
				.strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.75)
		}
	}

	private func row(_ event: ZagAccountActivityEvent, isLast: Bool) -> some View {
		let failed = event.outcome == .failed
		let time = event.occurredAt.formatted(date: .omitted, time: .shortened)
		return ZagActivitySpineRow(time: time,
								   node: ZagActivityNode(symbol: Self.symbol(event), tint: failed ? .red : tint),
								   isFirst: false, isLast: isLast, nodeCenter: 25) {
			VStack(alignment: .leading, spacing: 2) {
				Text(verbatim: ZagAppLanguage.localized(event.title))
					.font(.body.weight(.semibold))
				(Text(verbatim: ZagAppLanguage.localized(event.category.title)).foregroundColor(failed ? .red : tint).fontWeight(.medium)
				 + Text(failed ? " · " + ZagAppLanguage.localized("Failed") : ""))
					.font(.subheadline)
					.foregroundStyle(.secondary)
			}
			.padding(.vertical, 10)
			.padding(.trailing, 14)
		}
		.accessibilityElement(children: .ignore)
		.accessibilityLabel(Text([event.title, event.category.title, failed ? ZagAppLanguage.localized("Failed") : nil,
								  event.occurredAt.formatted(date: .complete, time: .shortened)]
			.compactMap { $0 }.joined(separator: ", ")))
	}

	private var empty: some View {
		VStack(spacing: 10) {
			Image(systemName: query.isEmpty && state.accountCategory == nil ? "person.crop.circle.badge.clock" : "magnifyingglass")
				.font(.system(size: 34, weight: .light))
				.foregroundStyle(tint)
				.accessibilityHidden(true)
			Text(verbatim: query.isEmpty && state.accountCategory == nil ? ZagAppLanguage.localized("No Account Activity Yet") : ZagAppLanguage.localized("No Results"))
				.font(.headline)
			Text(query.isEmpty && state.accountCategory == nil
				 ? ZagAppLanguage.dynamic("Profile photo changes and settings backups made on this {0} appear here.", arguments: [ZagAppLanguage.argument(ZagDeviceWording.noun)], fallback: ZagAppLanguage.formatted("Profile photo changes and settings backups made on this \(ZagDeviceWording.noun) appear here."))
				 : ZagAppLanguage.localized("No account activity matches."))
				.font(.subheadline)
				.foregroundStyle(.secondary)
				.multilineTextAlignment(.center)
		}
		.frame(maxWidth: .infinity)
		.padding(.vertical, 32)
	}

	struct Day {
		let start: Date
		let events: [ZagAccountActivityEvent]
	}

	static func days(_ events: [ZagAccountActivityEvent]) -> [Day] {
		let calendar = Calendar.autoupdatingCurrent
		var result: [Day] = []
		for event in events.sorted(by: { $0.occurredAt > $1.occurredAt }) {
			let start = calendar.startOfDay(for: event.occurredAt)
			if let last = result.last, last.start == start {
				result[result.count - 1] = Day(start: start, events: last.events + [event])
			} else {
				result.append(Day(start: start, events: [event]))
			}
		}
		return result
	}

	static func symbol(_ event: ZagAccountActivityEvent) -> String {
		if event.outcome == .failed { return "exclamationmark" }
		switch event.category {
		case .profile: return "person.crop.circle"
		case .backup: return "externaldrive"
		case .preferences: return "slider.horizontal.3"
		case .repositories: return "square.stack.3d.up"
		case .devices: return "iphone"
		case .membership: return "star"
		case .security: return "lock"
		case .account, .other: return "person"
		}
	}
}
