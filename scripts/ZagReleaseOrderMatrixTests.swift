import Foundation

// Compiled together with the production ZagPostUpdateMessage.swift (from the
// current tree, or the published Beta 9 source via ZAG_RELEASE_ORDER_SOURCE).
// The coordinator's discovery checks use the same expression, inlined; the
// shell wrapper asserts that those expressions are unchanged.

struct Case {
    let name: String
    let from: (String, String)
    let to: (String, String)
    let offered: Bool
}

/// The coordinator's inline discovery/eligibility check, verbatim.
func coordinatorOffers(currentVersion: String, currentBuild: String, version: String, build: String) -> Bool {
    let versionOrder = currentVersion.compare(version, options: .numeric)
    let buildOrder = currentBuild.compare(build, options: .numeric)
    return versionOrder == .orderedAscending ||
        (versionOrder == .orderedSame && buildOrder == .orderedAscending)
}

let cases: [Case] = [
    Case(name: "Stable 1.0.1 (10) -> 1.1.0 Beta 1 (11)", from: ("1.0.1", "10"), to: ("1.1.0", "11"), offered: true),
    Case(name: "internal 1.0.1 (11) -> 1.1.0 Beta 1 (11)", from: ("1.0.1", "11"), to: ("1.1.0", "11"), offered: true),
    Case(name: "internal 1.0.1 (12) -> 1.1.0 Beta 1 (11)", from: ("1.0.1", "12"), to: ("1.1.0", "11"), offered: true),
    Case(name: "1.1.0 Beta 1 (11) -> Stable 1.0.1 (10) is never offered", from: ("1.1.0", "11"), to: ("1.0.1", "10"), offered: false),
    Case(name: "1.1.0 Beta 1 (11) -> same release re-signed is not offered", from: ("1.1.0", "11"), to: ("1.1.0", "11"), offered: false),
    Case(name: "Beta 8 (8) -> Beta 9 (90010)", from: ("1.0.0", "8"), to: ("1.0.0", "90010"), offered: true),
    Case(name: "Beta 8 (8) -> 1.0.0 (10)", from: ("1.0.0", "8"), to: ("1.0.0", "10"), offered: true),
    Case(name: "Beta 9 (90010) -> 1.0.0 (10)", from: ("1.0.0", "90010"), to: ("1.0.0", "10"), offered: false),
    Case(name: "Beta 9 (90010) -> 1.0.1 (10)", from: ("1.0.0", "90010"), to: ("1.0.1", "10"), offered: true),
    Case(name: "Beta 8 (8) -> 1.0.1 (10)", from: ("1.0.0", "8"), to: ("1.0.1", "10"), offered: true),
    Case(name: "1.0.0 (10) -> 1.0.0 (11)", from: ("1.0.0", "10"), to: ("1.0.0", "11"), offered: true),
    Case(name: "1.0.1 (10) -> 1.0.1 (11)", from: ("1.0.1", "10"), to: ("1.0.1", "11"), offered: true),
    Case(name: "same version and build", from: ("1.0.0", "10"), to: ("1.0.0", "10"), offered: false),
    Case(name: "genuine downgrade 1.0.1 (10) -> 1.0.0 (8)", from: ("1.0.1", "10"), to: ("1.0.0", "8"), offered: false),
    Case(name: "Beta 9 (90010) -> 1.0.0 (90011)", from: ("1.0.0", "90010"), to: ("1.0.0", "90011"), offered: true),
]

@main
enum ZagReleaseOrderMatrixTests {
    static func main() {
        var failures = 0
        for c in cases {
            let discovery = coordinatorOffers(currentVersion: c.from.0, currentBuild: c.from.1, version: c.to.0, build: c.to.1)
            let handoff = ZagPostUpdateMessage.isReleaseAdvance(version: c.to.0, build: c.to.1, fromVersion: c.from.0, fromBuild: c.from.1)
            let ok = discovery == c.offered && handoff == c.offered
            print("\(ok ? "PASS" : "FAIL")  \(c.name): discovery=\(discovery) handoff=\(handoff) expected=\(c.offered)")
            if !ok { failures += 1 }
        }
        exit(failures == 0 ? 0 : 1)
    }
}
