//
//  ZagCertificateImportQueue.swift
//  Zag Store
//

import Foundation

/// Runs certificate imports one after another (manual, handoff, links and
/// bundled assets), so each sees the library as the previous one left it.
@MainActor
enum ZagCertificateImportQueue {
	private static var _tail: Task<Void, Never>?

	static func run<T>(_ body: @escaping @MainActor () async -> T) async -> T {
		let previous = _tail
		let task = Task { @MainActor () -> T in
			await previous?.value
			return await body()
		}
		_tail = Task { _ = await task.value }
		return await task.value
	}
}

enum ZagCertificateImportError: LocalizedError {
	case duplicateProfile

	var errorDescription: String? {
		switch self {
		case .duplicateProfile: return "This provisioning profile is already in your Certificate Library."
		}
	}
}
