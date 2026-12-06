import Foundation

/// IPA archive safety (scripts/test-zag-ipa-archive-safety.sh): the app's
/// real ZagIPAArchiveSafety against the pinned Minizip, on fixtures from
/// zag_ipa_archive_fixtures.py (accept-*.ipa must pass, reject-*.ipa must not).
@main struct ZagIPAArchiveSafetyTests {
	nonisolated(unsafe) static var failures = 0
	typealias S = ZagIPAArchiveSafety

	static func expect(_ condition: Bool, _ label: String) {
		if condition { print("PASS  \(label)") } else { print("FAIL  \(label)"); failures += 1 }
	}

	static func accepts(_ url: URL, _ limits: S.Limits = .init()) -> Bool {
		(try? S.validate(url, limits: limits)) != nil
	}

	static func main() {
		let folder = URL(fileURLWithPath: CommandLine.arguments[1])
		let fixtures = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil))?
			.filter { $0.pathExtension == "ipa" }.sorted { $0.lastPathComponent < $1.lastPathComponent } ?? []
		expect(fixtures.count == 29, "all 29 fixtures present (\(fixtures.count))")
		for fixture in fixtures {
			let name = fixture.deletingPathExtension().lastPathComponent
			let shouldAccept = name.hasPrefix("accept-")
			expect(accepts(fixture) == shouldAccept, "\(name): \(shouldAccept ? "accepted" : "rejected")")
		}

		// Default limits, as specified.
		let limits = S.Limits()
		expect(limits.entries == 150_000 && limits.entryBytes == 8 << 30 && limits.totalBytes == 16 << 30 && limits.linkTargetBytes == 1024,
		       "default limits: 150,000 entries, 8 GiB per entry, 16 GiB in total, 1 KiB link targets")

		// The same limits, checked at their boundaries on real archives.
		let plain = folder.appendingPathComponent("accept-plain.ipa")
		var tight = S.Limits()
		tight.entries = 4
		expect(accepts(plain, tight), "exactly the entry limit is accepted (4 entries)")
		tight.entries = 3
		expect(!accepts(plain, tight), "one entry over the entry limit is rejected")
		tight = S.Limits()
		tight.entryBytes = 64
		expect(accepts(plain, tight), "an entry exactly at the per-entry limit is accepted (64 bytes)")
		tight.entryBytes = 63
		expect(!accepts(plain, tight), "an entry one byte over the per-entry limit is rejected")
		let declared = UInt64(64 + 57)  // A.dylib + Info.plist
		tight = S.Limits()
		tight.totalBytes = declared
		expect(accepts(plain, tight), "an archive exactly at the aggregate limit is accepted")
		tight.totalBytes = declared - 1
		expect(!accepts(plain, tight), "an archive one byte over the aggregate limit is rejected")
		let links = folder.appendingPathComponent("accept-safe-link.ipa")
		tight = S.Limits()
		tight.linkTargetBytes = 9
		expect(!accepts(links, tight), "a link target over the target limit is rejected (10-byte target, 9-byte limit)")
		tight.linkTargetBytes = 13
		expect(accepts(links, tight), "link targets within the limit are accepted")

		// Paths and link targets directly.
		for (path, safe) in [("Payload/A.app/x", true), ("..x/y", true), ("a/..", false), ("a/./b", false), ("/a", false),
		                     ("\\a", false), ("a\\..\\..\\b", false), ("C:a", false), ("z:/a", false), ("a:b/c", false), ("", false), ("/", false)] {
			expect(S.isSafePath(path) == safe, "path \(path.debugDescription) is \(safe ? "safe" : "unsafe")")
		}
		for (link, target, safe) in [("P/A.app/L", "Frameworks", true), ("P/A.app/F/L", "../Info.plist", true), ("P/A.app/L", "../../x", true),
		                             ("P/A.app/L", "../../../x", false), ("P/A.app/L", "/x", false), ("P/A.app/L", "", false),
		                             ("P/A.app/L", "a/../../../../x", false), ("L", "..", false), ("P/L", "..", false), ("P/L", ".", true)] {
			expect(S.isSafeLink(at: link, target: target) == safe, "link \(link) -> \(target.debugDescription) is \(safe ? "safe" : "unsafe")")
		}

		if failures > 0 { print("\(failures) archive safety test(s) failed"); exit(1) }
		print("All archive safety tests passed")
	}
}
