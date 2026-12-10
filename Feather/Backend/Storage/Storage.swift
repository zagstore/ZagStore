//
//  Persistence.swift
//  Feather
//
//  Created by samara on 10.04.2025.
//

import CoreData
import Foundation
import Combine
import OSLog

// MARK: - Storage
final class Storage: ObservableObject {
	static let shared = Storage()
	let container: NSPersistentContainer
	
	// Never reset the library automatically after a store-load failure.
	private(set) var storeLoadSucceeded = false

	convenience init(inMemory: Bool = false) {
		let container = NSPersistentContainer(name: "Feather")
		if inMemory {
			container.persistentStoreDescriptions.first?.url = URL(fileURLWithPath: "/dev/null")
		}
		self.init(container: container)
	}

	// Injectable container for the recovery regression test.
	init(container: NSPersistentContainer) {
		self.container = container
		ZagStartupDiagnostics.mark("storage.begin")
		let descriptions = container.persistentStoreDescriptions
		// The root UI must know the final result before it can access storage.
		for description in descriptions { description.shouldAddStoreAsynchronously = false }
		var failures = 0
		var callbacks = 0
		container.loadPersistentStores { _, error in
			callbacks += 1
			if let error {
				failures += 1
				ZagStartupDiagnostics.storageFailed(code: (error as NSError).code)
			}
		}
		storeLoadSucceeded = !descriptions.isEmpty && failures == 0 && callbacks == descriptions.count && container.persistentStoreCoordinator.persistentStores.count == descriptions.count
		if storeLoadSucceeded {
			container.viewContext.automaticallyMergesChangesFromParent = true
			container.viewContext.mergePolicy = NSMergeByPropertyObjectTrumpMergePolicy
			ZagStartupDiagnostics.mark("storage.ready")
		} else {
			ZagStartupDiagnostics.mark("storage.recovery-required")
		}
	}

	var context: NSManagedObjectContext {
		container.viewContext
	}
	
	func saveContext() {
		DispatchQueue.main.async {
			if self.storeLoadSucceeded && self.context.hasChanges {
				try? self.context.save()
			}
		}
	}
	
	func clearContext<T: NSManagedObject>(request: NSFetchRequest<T>) {
		guard storeLoadSucceeded, let request = request as? NSFetchRequest<NSFetchRequestResult> else { return }
		let deleteRequest = NSBatchDeleteRequest(fetchRequest: request)
		_ = try? context.execute(deleteRequest)
	}
	
	func countContent<T: NSManagedObject>(for type: T.Type) -> String {
		guard storeLoadSucceeded else { return "0" }
		let request = T.fetchRequest()
		return "\((try? context.count(for: request)) ?? 0)"
	}

}

// Fixed local-only launch markers. No account, certificate, device, URL,
// database path or other identifying data is recorded or transmitted.
// The markers are also kept in a bounded on-device launch history, so a
// launch that ends before the interface is interactive can be reported.
enum ZagStartupDiagnostics {
	private static let log = Logger(subsystem: "app.zagstore.ios", category: "Startup")
	static func mark(_ stage: String) {
		log.notice("\(stage, privacy: .public)")
		ZagLaunchHistory.shared.record(stage)
	}
	static func storageFailed(code: Int) {
		log.error("storage.load-failed code=\(code, privacy: .public)")
		ZagLaunchHistory.shared.record("storage.load-failed")
	}
}
