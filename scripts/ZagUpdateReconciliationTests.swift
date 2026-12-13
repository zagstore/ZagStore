import Foundation

@main struct UpdateReconciliationTests {
	static func main() {
		var count = 0
		func check(_ condition: Bool, _ name: String) {
			precondition(condition, name)
			count += 1
			print("PASS: \(name)")
		}
		typealias R = ZagInstalledRecordReconciliation.Record
		func day(_ n: Double) -> Date { Date(timeIntervalSince1970: 1_790_000_000 + n * 86_400) }
		let kept = ZagInstalledRecordReconciliation.installedUUIDs

		// The device records that reproduced the regression (build 8, 2026-12-08):
		// an update signed with Install After Signing off, never installed.
		let documents = [R(uuid: "docs-old", identifier: "com.readdle.ReaddleDocsIPad", version: "8.22.9", date: day(0)),
						 R(uuid: "docs-new", identifier: "com.readdle.ReaddleDocsIPad", version: "8.23.2", date: day(47))]
		let tor = [R(uuid: "tor-old", identifier: "com.youssef.developer.Full-Browser", version: "12.5", date: day(0)),
				   R(uuid: "tor-new1", identifier: "com.youssef.developer.Full-Browser", version: "12.9", date: day(25)),
				   R(uuid: "tor-new2", identifier: "com.youssef.developer.Full-Browser", version: "12.9", date: day(25.01))]
		let device = ["com.readdle.ReaddleDocsIPad": "8.22.9", "com.youssef.developer.Full-Browser": "12.5"]
		let result = kept(documents + tor) { device[$0] }
		check(result == ["docs-old", "tor-old"], "duplicates: only the record matching the installed version stays Installed")

		// After a successful update the device reports the new version.
		check(kept(documents) { _ in "8.23.2" } == ["docs-new"], "after a successful update the updated record is the Installed one")
		check(kept(tor) { _ in "12.9" } == ["tor-new2"], "several records matching the installed version: the newest stays Installed")

		// Not proven to be the same installation: nothing is consolidated.
		check(kept(documents) { _ in nil } == ["docs-old", "docs-new"], "no device report: records are left as they are")
		check(kept(documents) { _ in "9.0" } == ["docs-old", "docs-new"], "no record matches the installed version: records are left as they are")
		let variant = R(uuid: "docs-variant", identifier: "com.readdle.ReaddleDocsIPad.zag1", version: "8.23.2", date: day(47))
		check(kept(documents + [variant]) { device[$0] }.contains("docs-variant"), "an independently signed variant is unaffected")
		check(kept([documents[0]]) { _ in "1.0" } == ["docs-old"], "a single record is never demoted")
		check(kept([]) { _ in nil }.isEmpty, "no records")

		// One update per installation, whichever entry point starts it.
		let guardFn = ZagUpdateOperationGuard.conflictingUpdateID
		check(guardFn("popup", "com.x", ["apps": "com.x"]) == "apps", "a second update of the same installation is refused")
		check(guardFn("apps", "com.x", ["apps": "com.x"]) == nil, "the same update record may retry")
		check(guardFn("popup", "com.y", ["apps": "com.x"]) == nil, "different installations update concurrently")
		check(guardFn("popup", nil, ["apps": "com.x"]) == nil, "an update without an installed identifier is not blocked")
        typealias P = ZagRepositoryUpdateCertificatePolicy
        func row(_ version: String?, _ build: String?, _ certificate: String?, staged: Bool = false) -> P.Record {
            .init(version: version, build: build, certificateID: certificate, staged: staged)
        }
        func choose(_ rows: [P.Record], selected: String? = "a", interactive: Bool = true,
                    native: Bool = false, build: String? = "1") -> P.Decision {
            P.resolve(records: rows, version: "1.0", build: build, selected: selected,
                      interactive: interactive, nativeEvidence: native)
        }
        check(choose([row("1.0", "1", "a")], selected: "b") == .recorded("a"), "recorded owner takes precedence over current default")
        check(choose([row("1.0", "1", "a"), row("1.0", "2", "b")]) == .recorded("a"), "build-specific owner is preserved")
        check(choose([row("1.0", "1", "a"), row("1.0", "1", "b")]) == .unavailable, "ambiguous owners are refused")
        check(choose([]) == .confirmSelected, "missing local record permits explicit interactive recovery")
        check(choose([row("0.9", "9", "a")]) == .confirmSelected, "older matching owner permits recovery")
        check(choose([row("0.9", "9", "b")]) == .unavailable, "different historical owner blocks fallback")
        check(choose([], interactive: false) == .unavailable, "background never chooses default certificate")
        check(choose([], native: true) == .unavailable, "native owner never replaced by certificate")
        check(choose([], selected: nil) == .unavailable, "no selected certificate cannot recover")
        check(choose([row("1.0", "1", "b", staged: true)]) == .confirmSelected, "staged copy does not establish ownership")
        check(choose([row("1.0", nil, "a")], build: nil) == .recorded("a"), "version-only match when device build unavailable")
        check(choose([row("1.0", "2", "a")]) == .confirmSelected, "different build requires explicit recovery")
		print("\(count) reconciliation tests passed")
	}
}
