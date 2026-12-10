import Foundation
import SwiftUI
import AltSourceKit

// Add Source recognition: address parsing, debounce, stale-result and
// duplicate handling with a scripted fetch, the tint contrast rule, and live
// decoding of the official and featured repositories (network permitting).

struct ZagSourceRowMetadata: Sendable {
	let appCount: Int
	init(repository: ASRepository) { appCount = repository.apps.count }
}

private var failures = 0
private var passes = 0
private func check(_ condition: @autoclosure () -> Bool, _ label: String) {
	if condition() { passes += 1; print("PASS: \(label)") } else { failures += 1; print("FAIL: \(label)") }
}

private let sampleJSON = #"{"name":"Sample","identifier":"com.example.sample","subtitle":"Sample apps","apps":[{"name":"A","bundleIdentifier":"com.example.a","developerName":"Dev","localizedDescription":"x","iconURL":"https://example.com/a.png","versions":[{"version":"1.0","date":"2025-01-01","size":1,"downloadURL":"https://example.com/a.ipa"}]}]}"#

private actor FetchLog {
	var urls: [URL] = []
	func record(_ url: URL) { urls.append(url) }
}

@MainActor
private func waitUntil(_ timeout: Double = 3, _ condition: () -> Bool) async {
	let deadline = Date().addingTimeInterval(timeout)
	while !condition() && Date() < deadline { try? await Task.sleep(for: .milliseconds(20)) }
}

@MainActor
private func run() async {
	setvbuf(stdout, nil, _IONBF, 0)
	// Addresses
	check(ZagSourceRecognizer.address(from: "zagstore.app/repo.json")?.absoluteString == "https://zagstore.app/repo.json", "a bare host gets https://")
	check(ZagSourceRecognizer.address(from: "  https://zagstore.app/repo.json \n") != nil, "surrounding whitespace from a paste is ignored")
	check(ZagSourceRecognizer.address(from: "https://zagstore") == nil, "an incomplete host is not an address")
	check(ZagSourceRecognizer.address(from: "ftp://example.com/a.json") == nil, "only web addresses are accepted")
	check(ZagSourceRecognizer.normalized(URL(string: "https://Example.com/Repo/")!) == "https://example.com/repo", "addresses compare without case or trailing slash")

	let sample = try! JSONDecoder().decode(ASRepository.self, from: Data(sampleJSON.utf8))
	let log = FetchLog()
	let recognizer = ZagSourceRecognizer { url in
		await log.record(url)
		try await Task.sleep(for: .milliseconds(url.host == "slow.example" ? 600 : 50))
		if url.host == "down.example" { throw URLError(.cannotFindHost) }
		if url.host == "missing.example" { throw ZagSourceRecognizer.Failure.http(404) }
		return (sample, ZagSourceRowMetadata(repository: sample))
	}

	// Typing: each keystroke restarts the pause; only the final address is fetched.
	var text = ""
	for character in "https://fast.example/a.json" {
		text.append(character)
		recognizer.update(text, addedURLs: [], addedIdentifiers: [])
		try? await Task.sleep(for: .milliseconds(30))
	}
	if case .checking = recognizer.phase { check(false, "nothing is fetched before the typing pause") } else { check(true, "nothing is fetched before the typing pause") }
	await waitUntil { if case .recognized = recognizer.phase { return true }; return false }
	let typed = await log.urls
	check(typed.map(\.absoluteString) == ["https://fast.example/a.json"], "typing fetches once, for the final address (\(typed.count) request)")
	if case .recognized(let preview) = recognizer.phase {
		check(preview.name == "Sample" && preview.appCount == 1 && preview.detail == "Sample apps" && preview.identifier == "com.example.sample",
			  "the preview carries name, subtitle, app count and identifier")
	} else { check(false, "the preview carries name, subtitle, app count and identifier") }

	// A stale slow result never replaces a newer address.
	recognizer.update("https://slow.example/old.json", addedURLs: [], addedIdentifiers: [])
	await waitUntil { if case .checking = recognizer.phase { return true }; return false }
	recognizer.update("https://missing.example/new.json", addedURLs: [], addedIdentifiers: [])
	await waitUntil(2) { if case .unreachable = recognizer.phase { return true }; return false }
	try? await Task.sleep(for: .milliseconds(800))
	if case .unreachable(let url, let reason) = recognizer.phase {
		check(url.host == "missing.example" && reason.contains("404"), "the newer address wins over a slower obsolete request")
	} else { check(false, "the newer address wins over a slower obsolete request") }

	// Paste: checked without the typing pause.
	let before = await log.urls.count
	recognizer.update("", addedURLs: [], addedIdentifiers: [])
	recognizer.update("https://down.example/x.json", addedURLs: [], addedIdentifiers: [])
	try? await Task.sleep(for: .milliseconds(200))
	if case .unreachable(_, let reason) = recognizer.phase {
		check(reason == "Zag Store couldn't find this server.", "a pasted address is checked at once; unreachable is explained")
	} else { check(false, "a pasted address is checked at once; unreachable is explained") }
	let afterPaste = await log.urls.count
	check(afterPaste == before + 1, "the paste made exactly one request")

	// Already added: by address without a request, by identifier after one.
	let count = await log.urls.count
	recognizer.update("", addedURLs: [], addedIdentifiers: [])
	recognizer.update("https://fast.example/a.json/", addedURLs: ["https://fast.example/a.json"], addedIdentifiers: [])
	await waitUntil { if case .alreadyAdded = recognizer.phase { return true }; return false }
	let afterAdded = await log.urls.count
	check(afterAdded == count, "an address already in Sources is recognised without a request")
	recognizer.update("", addedURLs: [], addedIdentifiers: [])
	recognizer.update("https://other.example/a.json", addedURLs: [], addedIdentifiers: ["com.example.sample"])
	await waitUntil { if case .alreadyAdded = recognizer.phase { return true }; return false }
	if case .alreadyAdded(_, let name) = recognizer.phase { check(name == "Sample", "a repository already added under another address is recognised by identifier") }
	else { check(false, "a repository already added under another address is recognised by identifier") }

	// Invalid and empty.
	recognizer.update("not a url", addedURLs: [], addedIdentifiers: [])
	await waitUntil { if case .invalid = recognizer.phase { return true }; return false }
	if case .invalid = recognizer.phase { check(true, "an invalid address is reported after the pause") } else { check(false, "an invalid address is reported after the pause") }
	recognizer.update("", addedURLs: [], addedIdentifiers: [])
	if case .empty = recognizer.phase { check(true, "clearing the field clears the state at once") } else { check(false, "clearing the field clears the state at once") }

	// Tint contrast: white text needs 4.5:1.
	check(ZagSourceTint.accessible(Color(red: 0.36, green: 0.1, blue: 0.75)) != nil, "a dark repository tint colours the Add control")
	check(ZagSourceTint.accessible(Color(red: 1, green: 0.85, blue: 0.2)) == nil, "a light repository tint falls back to the user's tint")
	check(abs(ZagSourceTint.contrastAgainstWhite(red: 0, green: 0, blue: 0) - 21) < 0.01, "contrast follows WCAG relative luminance")

	// Live repositories, with the production fetch.
	if ProcessInfo.processInfo.environment["ZAG_SKIP_NETWORK"] != "1" {
		let live = ["https://zagstore.app/repo.json"] + (ProcessInfo.processInfo.environment["ZAG_FEATURED"] ?? "").split(separator: " ").map(String.init)
		for address in live {
			do {
				let (repository, metadata) = try await ZagSourceRecognizer.fetchRepository(URL(string: address)!)
				let official = address == "https://zagstore.app/repo.json"
				check(metadata.appCount > 0 && (!official || (repository.name == "Zag Store" && repository.id == "app.zagstore.source")),
					  "live: \(address) → \(repository.name ?? "?"), \(metadata.appCount) apps")
			} catch {
				print("UNAVAILABLE: \(address) — \(ZagSourceRecognizer.reason(for: error))")
				if address == "https://zagstore.app/repo.json" { check(false, "live: the official repository is recognised") }
			}
		}
	}
	print(failures == 0 ? "SUCCESS: \(passes) source recognition checks passed" : "FAILED: \(failures) of \(passes + failures)")
	exit(failures == 0 ? 0 : 1)
}

@main struct ZagSourceRecognizerTestMain {
	static func main() async { await run() }
}
