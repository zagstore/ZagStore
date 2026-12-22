import SwiftUI
import os
import LiveContainerSwiftUI

/// Settings › Memory Management (Build 84).
///
/// Shows what is actually signed, never what was merely requested. The
/// toggles only decide what Zag Store asks Apple for at the next Apple ID
/// signing or refresh; Apple's issued profile decides what is granted.
struct ZagMemoryManagementView: View {
	@AppStorage(ZagMemoryCapability.increasedMemoryLimit.preferenceKey) private var increasedLimit = false
	@AppStorage(ZagMemoryCapability.extendedVirtualAddressing.preferenceKey) private var extendedAddressing = false
	@AppStorage(ZagMemoryPreferences.signedAppsKey) private var signedApps = false
	@ObservedObject private var pressure = ZagRuntimeMemoryPressure.shared
	@State private var pending: ZagMemoryCapability?
	@State private var snapshot = Snapshot.empty
	@State private var ledgerCleared = false

	struct Snapshot {
		var store: [ZagMemoryComponentStatus] = []
		var runtime: [ZagMemoryComponentStatus] = []
		var hasRuntime = false
		var storeAvailable: Int64?
		var samples: [ZagRuntimeMemorySample] = []
		var comparison = ZagMemoryComparison.Record()
		static let empty = Snapshot()
	}

	private func binding(_ capability: ZagMemoryCapability) -> Binding<Bool> {
		Binding(
			get: { capability == .increasedMemoryLimit ? increasedLimit : extendedAddressing },
			set: { value in
				if value { pending = capability }
				else if capability == .increasedMemoryLimit { increasedLimit = false }
				else { extendedAddressing = false }
			}
		)
	}

	var body: some View {
		ZagMemoryDashboard(snapshot: dashboard, actions: ZagMemoryDashboardActions(
			setRequested: { id, value in
				guard let capability = ZagMemoryCapability(rawValue: id) else { return }
				binding(capability).wrappedValue = value
			},
			setSignedApps: { signedApps = $0 },
			askAgain: { ZagMemoryCapabilityLedger().clear(); ledgerCleared = true }),
			text: { ZagAppLanguage.localized($0) })
		.navigationTitle(ZagAppLanguage.localized("Memory Management"))
		.alert(ZagAppLanguage.localized(pending?.title ?? ""), isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } })) {
			Button(ZagAppLanguage.localized("Request at Next Refresh")) {
				if pending == .increasedMemoryLimit { increasedLimit = true } else if pending == .extendedVirtualAddressing { extendedAddressing = true }
				pending = nil
			}
			Button(ZagAppLanguage.localized("Cancel"), role: .cancel) { pending = nil }
		} message: {
			Text(verbatim: ZagAppLanguage.localized("At the next Apple ID signing or refresh, Zag Store will ask Apple to enable this capability for Zag Store and its Containers runtime. Apple may refuse. It does not guarantee more memory or background execution."))
		}
		.task { await refresh() }
		.refreshable { await refresh() }
	}

	/// Build 85: the dashboard's view of the snapshot. Every value is read
	/// from the installed files, the issued profile or a real measurement.
	private var dashboard: ZagMemoryDashboardSnapshot {
		var result = ZagMemoryDashboardSnapshot()
		result.available = snapshot.storeAvailable
		let bundle = Bundle.main.bundleIdentifier ?? ""
		let refusals = ZagMemoryCapabilityLedger().refusals
		func stage(_ state: ZagMemoryComponentStatus.State?) -> ZagMemoryStageState {
			switch state {
			case .active: .done
			case .grantedNotSigned: .waiting
			case .notGranted: .no
			case .unknown, nil: .unknown
			}
		}
		result.capabilities = ZagMemoryCapability.allCases.map { capability in
			let store = snapshot.store.first { $0.capability == capability }?.state
			let runtime = snapshot.runtime.first { $0.capability == capability }?.state
			let granted: ZagMemoryStageState = store == .active || store == .grantedNotSigned ? .done : store == .unknown || store == nil ? .unknown : .no
			let refused = !ledgerCleared && refusals.contains { $0.hasSuffix("|" + bundle + "|" + capability.portalCapabilityID) || $0.hasSuffix("|" + bundle + ".LiveProcess|" + capability.portalCapabilityID) }
			return ZagMemoryDashboardCapability(
				id: capability.rawValue, title: capability.title,
				requested: capability == .increasedMemoryLimit ? increasedLimit : extendedAddressing,
				granted: granted, storeSigned: stage(store),
				runtimeSigned: snapshot.hasRuntime ? stage(runtime) : nil, refused: refused)
		}
		result.signedApps = signedApps
		let summary = ZagMemoryStartLog.summary()
		result.with = summary.with.map { (bytes: $0.0, count: $0.1) }
		result.without = summary.without.map { (bytes: $0.0, count: $0.1) }
		result.running = snapshot.samples.map { (name: $0.displayName, bytes: $0.availableBytes) }
		result.events = pressure.events.map { event in
			ZagMemoryDashboardEvent(id: event.id.uuidString, date: event.date,
				kind: event.kind == .critical ? .critical : event.kind == .warning ? .warning : .closed, name: event.name)
		}
		result.askAgainPending = ledgerCleared
		result.hasRefusals = !refusals.isEmpty
		return result
	}

	@ViewBuilder private func statusRows(_ rows: [ZagMemoryComponentStatus]) -> some View {
		ForEach(rows, id: \.capability) { row in
			VStack(alignment: .leading, spacing: 3) {
				LabeledContent(ZagAppLanguage.localized(row.capability.title)) {
					Text(verbatim: ZagAppLanguage.localized(Self.stateTitle(row.state)))
						.foregroundStyle(row.state == .active ? Color.green : Color.secondary)
				}
				if let detail = Self.stateDetail(row.state) {
					Text(verbatim: ZagAppLanguage.localized(detail)).font(.caption).foregroundStyle(.secondary)
				}
			}
		}
	}

	static func stateTitle(_ state: ZagMemoryComponentStatus.State) -> String {
		switch state {
		case .active: "Signed"
		case .grantedNotSigned: "Granted, Not Signed"
		case .notGranted: "Not Granted"
		case .unknown: "Unknown"
		}
	}

	static func stateDetail(_ state: ZagMemoryComponentStatus.State) -> String? {
		switch state {
		case .active: nil
		case .grantedNotSigned: "The profile allows it. Refresh Zag Store to sign it in."
		case .notGranted: "The installed profile does not include it, so iOS applies the standard limit."
		case .unknown: "The signature could not be read on this device."
		}
	}

	static func bytes(_ value: Int64) -> String {
		ByteCountFormatter.string(fromByteCount: value, countStyle: .memory)
	}

	@MainActor private func refresh() async {
		let samples = ZagRuntimeMemory.runningSamples()
		let computed = await Task.detached(priority: .userInitiated) { () -> Snapshot in
			var result = Snapshot()
			let storeSigned = ZagInstalledMemoryStatus.storeSignedEntitlements()
			let storeProfile = ZagInstalledMemoryStatus.storeProfileEntitlements()
			result.store = ZagMemoryCapability.allCases.map { .evaluate($0, signed: storeSigned, profile: storeProfile) }
			let runtimeProfile = ZagRuntimeMemory.installedRuntimeProfileEntitlements()
			let runtimeSigned = ZagRuntimeMemory.installedRuntimeEntitlements()
			result.hasRuntime = Bundle.main.builtInPlugInsURL.map {
				FileManager.default.fileExists(atPath: $0.appendingPathComponent("LiveProcess.appex").path)
			} ?? false
			result.runtime = ZagMemoryCapability.allCases.map { .evaluate($0, signed: runtimeSigned, profile: runtimeProfile) }
			result.storeAvailable = ZagInstalledMemoryStatus.storeAvailableMemory()
			return result
		}.value
		var next = computed
		next.samples = samples
		let runtimeActive = computed.runtime.first { $0.capability == .increasedMemoryLimit }?.state == .active
		next.comparison = ZagMemoryComparison.record(samples.map(\.availableBytes), increasedLimitSigned: runtimeActive)
		snapshot = next
	}
}

/// The largest guest-start reading seen with and without Increased Memory
/// Limit in the installed runtime's signature, kept across refreshes so the
/// same device can be compared before and after. Only real readings are kept.
enum ZagMemoryComparison {
	struct Record: Codable, Equatable {
		var with: Int64?
		var without: Int64?
	}
	private static let key = "ZagStore.memory.guestStartComparison"

	static func record(_ readings: [Int64], increasedLimitSigned: Bool, defaults: UserDefaults = .standard) -> Record {
		var record = (defaults.data(forKey: key)).flatMap { try? JSONDecoder().decode(Record.self, from: $0) } ?? Record()
		if let best = readings.filter({ $0 > 0 }).max() {
			if increasedLimitSigned { record.with = max(record.with ?? 0, best) }
			else { record.without = max(record.without ?? 0, best) }
			if let data = try? JSONEncoder().encode(record) { defaults.set(data, forKey: key) }
		}
		return record
	}
}

/// The installed Zag Store's own signature, profile and available memory.
enum ZagInstalledMemoryStatus {
	/// The running Store executable's signed entitlements.
	static func storeSignedEntitlements() -> [String: Any]? {
		guard let executable = Bundle.main.executableURL else { return nil }
		return try? ZagMachOSignatureInspector.entitlements(at: executable)
	}

	static func storeProfileEntitlements() -> [String: Any]? {
		guard let data = try? Data(contentsOf: Bundle.main.bundleURL.appendingPathComponent("embedded.mobileprovision")),
			  data.count <= 1 << 20,
			  let start = data.range(of: Data("<?xml".utf8)),
			  let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex),
			  let plist = try? PropertyListSerialization.propertyList(from: data[start.lowerBound..<end.upperBound], format: nil) as? [String: Any]
		else { return nil }
		return plist["Entitlements"] as? [String: Any]
	}

	/// Bytes this process may still allocate before iOS ends it
	/// (`os_proc_available_memory`), or nil where it is not reported.
	static func storeAvailableMemory() -> Int64? {
		let bytes = os_proc_available_memory()
		return bytes > 0 ? Int64(bytes) : nil
	}
}
