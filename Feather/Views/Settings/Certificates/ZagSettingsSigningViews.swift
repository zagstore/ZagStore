import UIKit
import SwiftUI

/// The signing identity shown in Settings › Certificates: an imported
/// certificate or the Active Apple ID's development certificate, with its
/// expiry as the Activity calendar tile and its health in words.
struct ZagSigningIdentityCard: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	enum Kind { case imported, appleID }

	enum Health: Equatable {
		case valid
		case expiringSoon(days: Int)
		case expired
		case revoked
		case incomplete(String)

		/// Same thresholds as the certificate list: 30 days is "soon".
		static func evaluate(expiry: Date?, revoked: Bool, missing: String? = nil, now: Date = Date()) -> Health {
			if revoked { return .revoked }
			if let missing { return .incomplete(missing) }
			guard let expiry else { return .incomplete("Expiry unknown") }
			if expiry <= now { return .expired }
			let days = Int(expiry.timeIntervalSince(now) / 86_400)
			return days < 30 ? .expiringSoon(days: days) : .valid
		}

		var text: String {
			switch self {
			case .valid: return ZagAppLanguage.localized("Not expired")
			case .expiringSoon(let days): return days == 0 ? "Expires today" : days == 1 ? "Expires tomorrow" : "Expires in \(days) days"
			case .expired: return "Expired"
			case .revoked: return "Revoked"
			case .incomplete(let reason): return reason
			}
		}

		var color: Color {
			switch self {
			case .valid: return .secondary
			case .expiringSoon: return .orange
			case .expired, .revoked, .incomplete: return .red
			}
		}

		var symbol: String {
			switch self {
			case .valid: return "calendar"
			case .expiringSoon: return "clock.badge.exclamationmark.fill"
			default: return "exclamationmark.octagon.fill"
			}
		}
	}

	let kind: Kind
	let title: String
	var copyName: String? = nil
	let subtitle: String
	let expiry: Date?
	let health: Health

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		HStack(spacing: 14) {
			if let expiry {
				ZagCalendarTile(date: expiry, now: Date(), width: 46)
					.accessibilityHidden(true)
			} else {
				Image(systemName: "calendar.badge.exclamationmark")
					.font(.title2)
					.foregroundStyle(.secondary)
					.frame(width: 46, height: 46)
			}
			VStack(alignment: .leading, spacing: 3) {
				HStack(spacing: 6) {
					Image(systemName: kind == .appleID ? "person.crop.circle.fill" : "checkmark.seal")
						.font(.footnote)
						.foregroundStyle(.secondary)
						.accessibilityHidden(true)
					HStack(spacing: 5) {
                        Text(title)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
					    if let copyName, !copyName.isEmpty {
					        ZagSummaryCertificateCopyBadge(name: copyName)
					    }
					}
				}
				Text(subtitle)
					.font(.footnote)
					.foregroundStyle(.secondary)
					.lineLimit(1)
				HStack(spacing: 6) {
				    Image(systemName: health.symbol)
				        .accessibilityHidden(true)
				    Text(health.text)
				}
				.font(.caption.weight(.semibold))
				.foregroundStyle(health.color)
			}
			Spacer(minLength: 0)
		}
		.padding(.vertical, 4)
		.contentShape(Rectangle())
		.accessibilityElement(children: .combine)
		.accessibilityLabel("\(title), \(subtitle), \(health.text)\(expiry.map { ", expires \($0.formatted(date: .long, time: .omitted))" } ?? "")")
	}
}

/// Shown when no signing identity is selected or signed in.
struct ZagSigningIdentityEmptyState: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	@AppStorage("Feather.userTintColor") private var themeColorHex = "#0090FF"

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		HStack(spacing: 14) {
			Image(systemName: "seal")
				.font(.system(size: 22, weight: .regular))
				.foregroundStyle(Color(hex: themeColorHex))
				.frame(width: 46, height: 46)
				.background(Color(hex: themeColorHex).opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
			VStack(alignment: .leading, spacing: 2) {
				Text(verbatim: ZagAppLanguage.localized("No Signing Identity"))
					.font(.subheadline.weight(.semibold))
				Text(verbatim: ZagAppLanguage.localized("Import a certificate in Certificates, or sign in to an Apple ID."))
					.font(.footnote)
					.foregroundStyle(.secondary)
					.fixedSize(horizontal: false, vertical: true)
			}
			Spacer(minLength: 0)
		}
		.padding(.vertical, 4)
		.accessibilityElement(children: .combine)
	}
}

/// Signing Method as a row of tiles instead of a pop-up menu. Same values
/// and the same saved preference (ZagSigningPreference).
struct ZagSigningMethodSelector: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	@Binding var selection: ZagSigningPreference
	let options: [ZagSigningPreference]
	@AppStorage("Feather.userTintColor") private var themeColorHex = "#0090FF"
	@Environment(\.dynamicTypeSize) private var typeSize

	private var tint: Color { Color(hex: themeColorHex) }

	private func symbol(_ method: ZagSigningPreference) -> String {
		switch method {
		case .appleAccount: return "person.crop.circle"
		case .importedCertificate: return "checkmark.seal"
		case .askEveryTime: return "questionmark.circle"
		case .trollStore: return "tray.and.arrow.down"
		}
	}

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		VStack(alignment: .leading, spacing: 8) {
			Text(verbatim: ZagAppLanguage.localized("Signing Method"))
				.font(.footnote.weight(.semibold))
				.foregroundStyle(.secondary)
			let layout = typeSize.isAccessibilitySize
				? AnyLayout(VStackLayout(spacing: 8))
				: AnyLayout(HStackLayout(spacing: 8))
			layout {
				ForEach(options, id: \.self) { method in
					let selected = method == selection
					Button {
						guard method != selection else { return }
						UISelectionFeedbackGenerator().selectionChanged()
						selection = method
					} label: {
						VStack(spacing: 5) {
							Image(systemName: selected ? symbol(method) + ".fill" : symbol(method))
								.font(.system(size: 18, weight: .semibold))
							Text(verbatim: ZagAppLanguage.localized(method.title))
								.font(.footnote.weight(.semibold))
								.lineLimit(1)
								.minimumScaleFactor(0.8)
						}
						.foregroundStyle(selected ? tint : .primary)
						.frame(maxWidth: .infinity, minHeight: 58)
						.background(selected ? tint.opacity(0.14) : Color(uiColor: .tertiarySystemFill),
									in: RoundedRectangle(cornerRadius: 14, style: .continuous))
						.overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
							.strokeBorder(selected ? tint.opacity(0.6) : .clear, lineWidth: 1.5))
						.contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
					}
					// Each tile is its own control inside the one Form row.
					.buttonStyle(.borderless)
					.accessibilityLabel(method.title)
					.accessibilityAddTraits(selected ? .isSelected : [])
				}
			}
			.animation(.snappy(duration: 0.2), value: selection)
		}
		.padding(.vertical, 6)
	}
}


private struct ZagSummaryCertificateCopyBadge: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

    @Environment(\.zagTranslationRevision)
    private var zagRuntimeTranslationRevision
    let name: String
    @State private var copied = false
    var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

        let _ = zagRuntimeTranslationRevision
        Button {
            UIPasteboard.general.string = name
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            UIAccessibility.post(notification: .announcement, argument: "Certificate name copied")
            withAnimation(.easeInOut(duration: 0.18)) { copied = true }
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(copied ? Color.green : Color.secondary)
                .frame(width: 21, height: 21)
                .background(Color.primary.opacity(0.05), in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(ZagAppLanguage.localized("Copy Certificate Name"))
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.18)) { copied = false }
        }
    }
}
