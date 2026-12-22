// Build 88: "Open Container", Zag Store's own Apple Shortcuts action.
//
// Declared in the app target, where iOS discovers App Intents (no extension,
// no entitlement). It opens Zag Store and hands a launch link to the
// Containers page, so the launch passes the same checks as the Open button
// (LiveContainerSwiftUI/Zag/ZagHomeScreen.swift). Shortcuts keeps the app's
// folder name and profile UUID, which stay the same across Zag Store updates
// and guest re-signing. Hidden apps are never listed, and nothing is listed
// while Containers is unsupported or off. A shortcut whose app or profile
// was removed still runs, and Zag Store explains what is missing.

import AppIntents
import Foundation
import LiveContainerSwiftUI

@available(iOS 16.0, *)
struct ZagContainerAppEntity: AppEntity {
	static var typeDisplayRepresentation: TypeDisplayRepresentation = "Container App"
	static var defaultQuery = ZagContainerAppQuery()
	/// The app's folder in Containers (relativeBundlePath).
	let id: String
	let name: String
	var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

@available(iOS 16.0, *)
struct ZagContainerAppQuery: EntityQuery {
	func entities(for identifiers: [String]) async throws -> [ZagContainerAppEntity] {
		let all = await ZagOpenContainerCatalog.apps()
		return identifiers.map { id in
			all.first { $0.id == id } ?? ZagContainerAppEntity(id: id, name: String(localized: "Removed App"))
		}
	}
	func suggestedEntities() async throws -> [ZagContainerAppEntity] { await ZagOpenContainerCatalog.apps() }
}

@available(iOS 16.0, *)
struct ZagContainerProfileEntity: AppEntity {
	static var typeDisplayRepresentation: TypeDisplayRepresentation = "Container Profile"
	static var defaultQuery = ZagContainerProfileQuery()
	/// "<app folder>/<profile UUID>"
	let id: String
	let name: String
	var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
	var profileUUID: String? { id.split(separator: "/").last.map(String.init).flatMap { UUID(uuidString: $0) != nil ? $0 : nil } }
}

@available(iOS 16.0, *)
struct ZagContainerProfileQuery: EntityQuery {
	func entities(for identifiers: [String]) async throws -> [ZagContainerProfileEntity] {
		let all = await ZagOpenContainerCatalog.profiles()
		return identifiers.map { id in
			all.first { $0.id == id } ?? ZagContainerProfileEntity(id: id, name: String(localized: "Removed Profile"))
		}
	}
	func suggestedEntities() async throws -> [ZagContainerProfileEntity] { await ZagOpenContainerCatalog.profiles() }
}

@available(iOS 16.0, *)
enum ZagContainerWindowChoice: String, AppEnum {
	case automatic, full, floating
	static var typeDisplayRepresentation: TypeDisplayRepresentation = "Window"
	static var caseDisplayRepresentations: [ZagContainerWindowChoice: DisplayRepresentation] = [
		.automatic: "Profile Setting", .full: "Full Screen", .floating: "Floating Window",
	]
}

@available(iOS 16.0, *)
struct ZagOpenContainerIntent: AppIntent {
	static var title: LocalizedStringResource = "Open Container"
	static var description = IntentDescription("Opens an app in Zag Store Containers, in the profile you choose. If it is already running there, it comes back. Zag Store checks the app, profile and available memory first, as with its Open button.")
	static var openAppWhenRun = true

	@Parameter(title: "App") var app: ZagContainerAppEntity
	@Parameter(title: "Profile") var profile: ZagContainerProfileEntity?
	@Parameter(title: "Open In", default: .automatic) var window: ZagContainerWindowChoice

	static var parameterSummary: some ParameterSummary {
		Summary("Open \(\.$app)") {
			\.$profile
			\.$window
		}
	}

	@MainActor
	func perform() async throws -> some IntentResult {
		// Validated here and again when the Containers page receives it.
		if let url = ZagHomeScreenBridge.launchURL(app: app.id, profile: profile?.profileUUID, window: window.rawValue) {
			ZagHomeScreenLaunch.route(url)
		}
		return .result()
	}
}

/// What Shortcuts may list: visible guests and their profiles, only while
/// Containers is supported and turned on.
@available(iOS 16.0, *)
@MainActor
enum ZagOpenContainerCatalog {
	private static var allowed: Bool {
		ZagContainerHandoff.containerActionsEnabled(
			preference: UserDefaults.standard.object(forKey: "ZagStore.containersEnabled") as? Bool ?? true)
	}
	static func apps() -> [ZagContainerAppEntity] {
		guard allowed else { return [] }
		return ZagHomeScreenBridge.apps().map { ZagContainerAppEntity(id: $0.id, name: $0.name) }
	}
	static func profiles() -> [ZagContainerProfileEntity] {
		guard allowed else { return [] }
		return ZagHomeScreenBridge.profiles().map { ZagContainerProfileEntity(id: $0.id, name: $0.name) }
	}
}

/// Build 88: a Home Screen or Shortcuts launch opens Apps → Containers, which
/// receives the link (LibraryView) and opens it through the normal path.
enum ZagHomeScreenLaunch {
	/// For FeatherApp, which can't import LiveContainerSwiftUI (its `App` type clashes with SwiftUI's).
	static func claims(_ url: URL) -> Bool { ZagHomeScreenBridge.claims(url) }

	static func route(_ url: URL) {
		ZagHomeScreenBridge.deliver(url)
		_ = ZagStoreRouter.open(ZagStoreURL.apps)
	}
}
