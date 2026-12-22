// Build 88: ZagHomeScreenLink, the shipping source, against valid and hostile links.
import Foundation
var failures = 0
func check(_ ok: Bool, _ label: String) { print(ok ? "ok  " : "FAIL", label); if !ok { failures += 1 } }
let s = "zagstore-com.example.store"
let p1 = "11111111-2222-4333-8444-555555555555", p2 = "AAAAAAAA-2222-4333-8444-555555555555"
func parse(_ t: String) -> ZagHomeScreenLink.Request? { URL(string: t).flatMap(ZagHomeScreenLink.parse) }

MainActor.assumeIsolated {
	// Accepted
	check(parse("\(s)://livecontainer-launch?bundle-name=Notes.app")?.bundle == "Notes.app", "plain link accepted")
	let full = parse("\(s)://livecontainer-launch?bundle-name=Notes.app&container-folder-name=\(p1)&zag-bundle-id=com.ex.notes&zag-window=floating")
	check(full?.profile == p1 && full?.bundleID == "com.ex.notes" && full?.window == .floating, "profile, bundle id and window accepted")
	let link = Data("https://example.com/x".utf8).base64EncodedString()
	check(parse("\(s)://livecontainer-launch?bundle-name=Notes.app&open-url=\(link)")?.link == "https://example.com/x", "upstream open-url accepted")
	check(parse("ZAGSTORE-COM.EXAMPLE.STORE://LiveContainer-Launch?bundle-name=Notes.app") != nil, "scheme and host case-insensitive")
	// Rejected
	let bad: [(String, String)] = [
		("zagstore://livecontainer-launch?bundle-name=Notes.app", "the shared scheme"),
		("livecontainer://livecontainer-launch?bundle-name=Notes.app", "another app's scheme"),
		("\(s)://other?bundle-name=Notes.app", "another host"),
		("\(s)://livecontainer-launch", "no app"),
		("\(s)://livecontainer-launch?bundle-name=../Notes.app", "path traversal"),
		("\(s)://livecontainer-launch?bundle-name=a/Notes.app", "a slash in the folder"),
		("\(s)://livecontainer-launch?bundle-name=Notes", "a folder that is not .app"),
		("\(s)://livecontainer-launch?bundle-name=.app", "an empty .app name"),
		("\(s)://livecontainer-launch?bundle-name=Notes.app&container-folder-name=../../x", "a profile that is not a UUID"),
		("\(s)://livecontainer-launch?bundle-name=Notes.app&zag-window=maximized", "an unknown window value"),
		("\(s)://livecontainer-launch?bundle-name=Notes.app&zag-window=automatic", "an explicit automatic window"),
		("\(s)://livecontainer-launch?bundle-name=Notes.app&jit=true", "an unknown field"),
		("\(s)://livecontainer-launch?bundle-name=Notes.app&bundle-name=Other.app", "a duplicated field"),
		("\(s)://user:pw@livecontainer-launch?bundle-name=Notes.app", "credentials"),
		("\(s)://livecontainer-launch:8080?bundle-name=Notes.app", "a port"),
		("\(s)://livecontainer-launch/extra?bundle-name=Notes.app", "a path"),
		("\(s)://livecontainer-launch?bundle-name=Notes.app#frag", "a fragment"),
		("\(s)://livecontainer-launch?bundle-name=Notes.app&zag-bundle-id=com.ex/../x", "a malformed bundle id"),
		("\(s)://livecontainer-launch?bundle-name=Notes.app&open-url=%%%", "an undecodable open-url"),
		("\(s)://livecontainer-launch?bundle-name=Notes.app&open-url=\(Data("no scheme".utf8).base64EncodedString())", "an open-url without a scheme"),
		("\(s)://livecontainer-launch?bundle-name=Notes.app&x=" + String(repeating: "a", count: 9000), "an oversized link"),
	]
	for (t, why) in bad { check(parse(t) == nil, "rejected: \(why)") }

	// Resolution: by folder; by bundle id after a reinstall into another folder; missing app or profile.
	let notes = LCAppModel("Notes.app", "com.ex.notes", [LCContainer(p1, "Work")])
	let moved = LCAppModel("Notes-2.app", "com.ex.notes", [LCContainer(p2, "Home")])
	func res(_ r: ZagHomeScreenLink.Request?, _ g: [LCAppModel]) -> String {
		guard let r else { return "nil" }
		switch ZagHomeScreenLink.resolve(r, guests: g) {
		case .ready(let m, let p): return "ready \(m.appInfo.relativeBundlePath!) \(p ?? "-")"
		case .appMissing: return "appMissing"
		case .profileMissing: return "profileMissing"
		}
	}
	let r1 = parse("\(s)://livecontainer-launch?bundle-name=Notes.app&container-folder-name=\(p1)&zag-bundle-id=com.ex.notes")
	check(res(r1, [notes]) == "ready Notes.app \(p1)", "resolves by folder and profile")
	check(res(parse("\(s)://livecontainer-launch?bundle-name=Notes.app&zag-bundle-id=com.ex.notes"), [moved]) == "ready Notes-2.app -", "re-installed app found by bundle id")
	check(res(r1, [moved]) == "profileMissing", "removed profile reported, not replaced by another")
	check(res(r1, []) == "appMissing", "removed app reported")
	check(res(parse("\(s)://livecontainer-launch?bundle-name=Notes.app&container-folder-name=\(p2)"), [notes]) == "profileMissing", "another app's profile is not opened")

	// Round trip: links the Store creates pass its own validation.
	for w in ZagHomeScreenLink.Window.allCases {
		let u = ZagHomeScreenLink.url(for: notes, profile: p1, window: w)
		let back = u.flatMap(ZagHomeScreenLink.parse)
		check(back?.bundle == "Notes.app" && back?.profile == p1 && back?.bundleID == "com.ex.notes" && back?.window == w, "created link round-trips (\(w.rawValue))")
	}
	// One-launch window preference.
	ZagHomeScreenLink.prepareWindow(.full, profile: p1)
	let saved = UserDefaults.standard.dictionary(forKey: ZagHomeScreenLink.windowOverrideKey)
	check(saved?["folder"] as? String == p1 && saved?["mode"] as? String == "full", "window choice saved for that profile")
	ZagHomeScreenLink.prepareWindow(.automatic, profile: p1)
	check(UserDefaults.standard.object(forKey: ZagHomeScreenLink.windowOverrideKey) == nil, "automatic clears any earlier choice")
}
print(failures == 0 ? "RESULT PASS" : "RESULT FAIL")
exit(failures == 0 ? 0 : 1)
