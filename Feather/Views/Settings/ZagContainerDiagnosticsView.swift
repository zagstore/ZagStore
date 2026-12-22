import SwiftUI
import UIKit
#if canImport(LiveContainerSwiftUI)
import LiveContainerSwiftUI
#endif

/// Settings › Diagnostics › Container Diagnostics. One plain line per recent
/// launch of an app in Containers; Copy Diagnostic copies the full report for
/// support. No stage timeline on screen and no laboratory controls.
struct ZagContainerDiagnosticsView: View {
	@AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
	@AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0
	@State private var copied: String?
#if canImport(LiveContainerSwiftUI)
	@State private var launches: [ZagContainerDiagnostics.Launch] = []
#endif

	var body: some View {
		let _ = zagLiveLanguagePreference
		let _ = zagLiveWordingRevision

		Form {
#if canImport(LiveContainerSwiftUI)
			Section {
				if launches.isEmpty {
					Text(verbatim: ZagAppLanguage.localized("No apps have been opened in Containers yet."))
						.foregroundStyle(.secondary)
				}
				ForEach(launches) { launch in
					Button {
						copy(launch.report, id: launch.id)
					} label: {
						HStack {
							VStack(alignment: .leading, spacing: 2) {
								Text(verbatim: launch.app).foregroundStyle(.primary)
								Text(verbatim: Self.resultText(launch.result) + Self.dateSuffix(launch.startedAt))
									.font(.caption)
									.foregroundStyle(launch.result == .failed ? .red : .secondary)
							}
							Spacer()
							Image(systemName: copied == launch.id ? "checkmark" : "doc.on.doc")
								.foregroundStyle(.secondary)
						}
					}
					.accessibilityHint(Text(verbatim: ZagAppLanguage.localized("Copy Diagnostic")))
				}
			} header: {
				Text(verbatim: ZagAppLanguage.localized("Recent Launches"))
			} footer: {
				Text(verbatim: ZagAppLanguage.localized("Tap a launch to copy its diagnostic. Diagnostics describe how an app started and never include passwords or certificates."))
			}

			if let latest = launches.first {
				Section {
					stageRow(ZagAppLanguage.localized("App started"), latest.started)
					stageRow(ZagAppLanguage.localized("Shown in Zag Store"), latest.shown)
					if latest.confirmed != .notChecked {
						stageRow(ZagAppLanguage.localized("Confirmed on screen"), latest.confirmed)
					}
				} header: {
					Text(verbatim: ZagAppLanguage.localized("Latest Launch"))
				}
				Section {
					Button {
						copy(latest.report, id: "latest")
					} label: {
						Label(copied == "latest" ? ZagAppLanguage.localized("Copied") : ZagAppLanguage.localized("Copy Diagnostic"),
							  systemImage: copied == "latest" ? "checkmark" : "doc.on.doc")
					}
				} footer: {
					Text(verbatim: ZagAppLanguage.localized("Copies the diagnostic of the most recent launch."))
				}
			}
#else
			Text(verbatim: ZagAppLanguage.localized("No apps have been opened in Containers yet."))
				.foregroundStyle(.secondary)
#endif
		}
		.navigationTitle(ZagAppLanguage.localized("Container Diagnostics"))
		.zagWallpaperSurface()
#if canImport(LiveContainerSwiftUI)
		.onAppear { launches = ZagContainerDiagnostics.recentLaunches() }
#endif
	}

#if canImport(LiveContainerSwiftUI)
	private func stageRow(_ title: String, _ check: ZagContainerDiagnostics.Launch.Check) -> some View {
		HStack {
			Text(verbatim: title)
			Spacer()
			switch check {
			case .yes: Text(verbatim: ZagAppLanguage.localized("Yes")).foregroundStyle(.secondary)
			case .no: Text(verbatim: ZagAppLanguage.localized("No")).foregroundStyle(.red)
			case .notChecked: Text(verbatim: ZagAppLanguage.localized("Not checked")).foregroundStyle(.secondary)
			}
		}
	}
#endif

	private func copy(_ report: String, id: String) {
		UIPasteboard.general.string = report
		copied = id
		UIImpactFeedbackGenerator(style: .light).impactOccurred()
	}

#if canImport(LiveContainerSwiftUI)
	static func resultText(_ result: ZagContainerDiagnostics.Launch.Result) -> String {
		switch result {
		case .opened: return ZagAppLanguage.localized("Opened")
		case .failed: return ZagAppLanguage.localized("Didn't open")
		case .incomplete: return ZagAppLanguage.localized("Didn't finish opening")
		case .inProgress: return ZagAppLanguage.localized("Opening")
		}
	}
#endif

	static func dateSuffix(_ iso: String) -> String {
		guard let date = ISO8601DateFormatter().date(from: iso) else { return "" }
		return " · " + date.formatted(date: .abbreviated, time: .shortened)
	}
}
