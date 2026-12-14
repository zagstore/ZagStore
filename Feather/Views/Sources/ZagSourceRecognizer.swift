//
//  ZagSourceRecognizer.swift
//  Zag Store
//

import Foundation
import SwiftUI
import AltSourceKit
import NimbleJSON

/// Recognises a repository address while it is typed or pasted. After a short
/// pause the repository is fetched and decoded with the same decoding Sources
/// uses, so Add Source can preview it and save it from those details.
@MainActor
final class ZagSourceRecognizer: ObservableObject {
	struct Preview {
		let url: URL
		let identifier: String
		let repository: ASRepository
		/// Computed off the main thread with the fetch; adopted by Sources.
		let metadata: ZagSourceRowMetadata

		var name: String { repository.name ?? url.host ?? url.absoluteString }
		var detail: String? {
			[repository.subtitle, repository.description]
				.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
				.first { !$0.isEmpty }
		}
		var appCount: Int { metadata.appCount }
		/// Plain HTTP: the repository and everything it lists can be altered in transit.
		var isUnencrypted: Bool { url.scheme?.lowercased() == "http" }
	}

	enum Phase {
		case empty
		case invalid
		case checking(URL)
		case recognized(Preview)
		case alreadyAdded(URL, name: String?)
		case unreachable(URL, String)

		/// Identity for animations: changes only when what is shown changes.
		var key: String {
			switch self {
			case .empty: "empty"
			case .invalid: "invalid"
			case .checking(let url): "checking " + url.absoluteString
			case .recognized(let preview): "recognized " + preview.url.absoluteString
			case .alreadyAdded(let url, _): "added " + url.absoluteString
			case .unreachable(let url, let reason): "unreachable " + url.absoluteString + reason
			}
		}
	}

	@Published private(set) var phase: Phase = .empty

	/// Typing pauses this long before a request; a paste is checked at once.
	static let typingDelay: Duration = .milliseconds(450)

	private var task: Task<Void, Never>?
	private var lastText = ""
	private let fetch: @Sendable (URL) async throws -> (ASRepository, ZagSourceRowMetadata)

	init(fetch: @escaping @Sendable (URL) async throws -> (ASRepository, ZagSourceRowMetadata) = ZagSourceRecognizer.fetchRepository) {
		self.fetch = fetch
	}

	// MARK: Addresses

	/// A web address from what was typed; a bare host gets https://, as Safari does.
	nonisolated static func address(from text: String) -> URL? {
		let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !text.isEmpty else { return nil }
		let candidate = text.contains("://") ? text : "https://" + text
		guard let url = URL(string: candidate), let scheme = url.scheme?.lowercased(),
			  scheme == "https" || scheme == "http",
			  let host = url.host, host.contains("."), !host.hasPrefix("."), !host.hasSuffix(".") else { return nil }
		return url
	}

	nonisolated static func normalized(_ url: URL) -> String {
		var text = url.absoluteString.lowercased()
		while text.hasSuffix("/") { text.removeLast() }
		return text
	}

	// MARK: Recognition

	/// Call for every change of the field. Obsolete requests are cancelled and
	/// their results are never shown.
	func update(_ text: String, addedURLs: Set<String>, addedIdentifiers: Set<String>) {
		let pasted = abs(text.count - lastText.count) > 1
		lastText = text
		task?.cancel()
		task = nil
		let address = Self.address(from: text)
		guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
			phase = .empty
			return
		}
		// A card for another address leaves at once; the new one waits for the pause.
		if shownURL.map(Self.normalized) != address.map(Self.normalized) {
			phase = .empty
		}
		task = Task { [weak self] in
			if !pasted {
				try? await Task.sleep(for: Self.typingDelay)
			}
			guard !Task.isCancelled, let self else { return }
			await self.recognize(address, addedURLs: addedURLs, addedIdentifiers: addedIdentifiers)
		}
	}

	/// Checks the current text again at once, as after Try Again.
	func retry(addedURLs: Set<String>, addedIdentifiers: Set<String>) {
		let text = lastText
		lastText = ""
		update(text, addedURLs: addedURLs, addedIdentifiers: addedIdentifiers)
	}

	/// After this repository was added from the preview.
	func markAdded(_ preview: Preview) {
		guard shownURL == preview.url else { return }
		phase = .alreadyAdded(preview.url, name: preview.name)
	}

	func cancel() {
		task?.cancel()
		task = nil
	}

	private var shownURL: URL? {
		switch phase {
		case .empty, .invalid: nil
		case .checking(let url), .alreadyAdded(let url, _), .unreachable(let url, _): url
		case .recognized(let preview): preview.url
		}
	}

	private func recognize(_ address: URL?, addedURLs: Set<String>, addedIdentifiers: Set<String>) async {
		guard let address else {
			phase = .invalid
			return
		}
		if addedURLs.contains(Self.normalized(address)) {
			phase = .alreadyAdded(address, name: nil)
			return
		}
		phase = .checking(address)
		do {
			let (repository, metadata) = try await fetch(address)
			// A newer address replaced this request while it ran.
			guard !Task.isCancelled else { return }
			let identifier = repository.id ?? address.absoluteString
			if addedIdentifiers.contains(identifier) {
				phase = .alreadyAdded(address, name: repository.name)
			} else {
				phase = .recognized(Preview(url: address, identifier: identifier, repository: repository, metadata: metadata))
			}
		} catch {
			guard !Task.isCancelled, !(error is CancellationError) else { return }
			if (error as? URLError)?.code == .cancelled { return }
			phase = .unreachable(address, Self.reason(for: error))
		}
	}

	// MARK: Fetching

	/// One fresh, cancellable request under the repository redirect policy,
	/// decoded exactly as Sources decodes it.
	nonisolated static func fetchRepository(_ url: URL) async throws -> (ASRepository, ZagSourceRowMetadata) {
		let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
		let (data, response) = try await URLSession.shared.data(for: request, delegate: RedirectGuard())
		if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
			throw Failure.http(http.statusCode)
		}
		try Task.checkCancellation()
		let repository = try JSONDecoder().decode(ASRepository.self, from: data)
		return (repository, ZagSourceRowMetadata(repository: repository))
	}

	enum Failure: Error { case http(Int) }

	nonisolated static func reason(for error: Error) -> String {
		if let failure = error as? Failure, case .http(let status) = failure {
			return status == 404
				? "Nothing was found at this address (HTTP 404)."
				: "The server didn't return the repository (HTTP \(status))."
		}
		if let error = error as? URLError {
			switch error.code {
			case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed:
				return ZagAppLanguage.localized("You're offline. Connect to the internet to check this repository.")
			case .timedOut:
				return ZagAppLanguage.localized("The server took too long to respond.")
			case .cannotFindHost, .dnsLookupFailed:
				return ZagAppLanguage.localized("Zag Store couldn't find this server.")
			case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
				 .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot, .clientCertificateRejected:
				return ZagAppLanguage.localized("This server's secure connection couldn't be verified.")
			default:
				return ZagAppLanguage.localized("Zag Store couldn't reach this repository.")
			}
		}
		if (error as NSError).domain == "FeatherSources", (error as NSError).code == 44521 {
			return ZagAppLanguage.localized("This repository doesn't list any apps.")
		}
		return ZagAppLanguage.localized("This address doesn't contain an AltStore-compatible repository.")
	}

	private final class RedirectGuard: NSObject, URLSessionTaskDelegate {
		func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
						newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
			completionHandler(NBFetchRedirectPolicy.allows(original: task.originalRequest?.url ?? response.url,
														   destination: request.url) ? request : nil)
		}
	}
}

// MARK: - Tint

enum ZagSourceTint {
	/// The repository's tint when white text on it meets 4.5:1 contrast;
	/// otherwise nil, and the user's tint is used.
	static func accessible(_ color: Color?) -> Color? {
		guard let color else { return nil }
		var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
		guard UIColor(color).getRed(&red, green: &green, blue: &blue, alpha: &alpha), alpha > 0.9 else { return nil }
		return contrastAgainstWhite(red: red, green: green, blue: blue) >= 4.5 ? color : nil
	}

	static func contrastAgainstWhite(red: CGFloat, green: CGFloat, blue: CGFloat) -> CGFloat {
		func linear(_ c: CGFloat) -> CGFloat {
			let c = min(max(c, 0), 1)
			return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
		}
		let luminance = 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
		return 1.05 / (luminance + 0.05)
	}
}
