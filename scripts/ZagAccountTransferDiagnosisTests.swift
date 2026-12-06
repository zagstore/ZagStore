import Foundation

/// AT04 diagnostics (scripts/test-zag-account-transfer-diagnosis.sh): every
/// category, the sanitising rules, and agreement with the exact Personal
/// Team guard it explains.
@main struct ZagAccountTransferDiagnosisTests {
	nonisolated(unsafe) static var failures = 0
	typealias D = ZagAccountTransferDiagnosis

	static func expect(_ condition: Bool, _ label: String) {
		if condition { print("PASS  \(label)") } else { print("FAIL  \(label)"); failures += 1 }
	}

	static func main() {

		let originalHeaders = [
			"x-xcode-version": "27.2 (27B52)",
			"X-Apple-GS-Token": "synthetic-token",
			"X-Apple-I-Identity-Id": "synthetic-account",
			"X-Apple-I-MD": "synthetic-otp",
			"X-Apple-I-MD-M": "synthetic-machine"
		]

		let compatible = D.desktopCompatibleHeaders(originalHeaders)

		expect(
			compatible["X-Xcode-Version"] == "27.0 (27A5218g)",
			"desktop Xcode request version aligned"
		)

		expect(
			compatible.keys.filter {
				$0.lowercased() == "x-xcode-version"
			}.count == 1,
			"no duplicate Xcode version headers"
		)

		expect(
			compatible.filter {
				$0.key.lowercased() != "x-xcode-version"
			} == originalHeaders.filter {
				$0.key.lowercased() != "x-xcode-version"
			},
			"all authentication headers preserved exactly"
		)

		// Sensitive material that must never appear in a summary.
		let secrets = ["petar@example.com", "AAAA-GS-TOKEN-SECRET", "TEAMSECRET1", "Petar Zagorski (Personal Team)", "Your session for petar@example.com expired"]
		let fault = "HTTP 401, Apple code 1100 — Your session for petar@example.com expired AAAA-GS-TOKEN-SECRET TEAMSECRET1"
		func clean(_ d: D) -> Bool { !secrets.contains { d.summary.contains($0) } }

		let cases: [(Error, String?, D, String)] = [
			(D.HeaderFault.tokenUnusable, nil, .headers(.tokenUnusable), "AT04-H"),
			(D.HeaderFault.profileUnavailable, fault, .headers(.profileUnavailable), "AT04-H"),
			(D.HeaderFault.generationFailed, nil, .headers(.generationFailed), "AT04-H"),
			(D.HeaderFault.missingSessionToken, nil, .headers(.missingSessionToken), "AT04-H"),
			(ZagPortalError.sessionRejected, fault, .sessionRejected(http: 401, apple: 1100), "AT04-S"),
			(ZagPortalError.sessionRejected, nil, .sessionRejected(http: nil, apple: nil), "AT04-S"),
			(ZagTransportError.offline, nil, .transport("offline"), "AT04-T"),
			(ZagTransportError.timedOut, nil, .transport("timed out"), "AT04-T"),
			(ZagTransportError.hostNotAllowed("evil.example"), nil, .transport("refused before sending"), "AT04-T"),
			(ZagPortalError.network, nil, .transport("network"), "AT04-T"),
			(ZagPortalError.malformedResponse, "HTTP 200 — Missing or invalid: teams", .malformedResponse(http: 200, apple: nil), "AT04-M"),
			(ZagPortalOperationFailure(operation: "/services/QH65B2/listTeams.action", reason: fault, underlying: .malformedResponse),
			 "HTTP 200", .malformedResponse(http: 200, apple: nil), "AT04-M"),
			(ZagPortalOperationFailure(operation: "x", reason: fault, underlying: .sessionRejected, resultCode: 1100),
			 "HTTP 200", .sessionRejected(http: 200, apple: 1100), "AT04-S"),
			(ZagPortalError.rateLimited, "HTTP 429", .rateLimited(http: 429), "AT04-R"),
			(ZagPortalError.deviceLimitReached, "HTTP 200, Apple code 7460", .appleRejected(http: 200, apple: 7460), "AT04-A"),
			(CocoaError(.fileReadCorruptFile), fault, .unclassified, "AT04-U"),
		]
		for (error, last, expected, code) in cases {
			let d = D.classify(error, lastFailure: last)
			expect(d == expected && d.code == code && clean(d), "\(code): \(d.summary)")
		}
		expect(D.classify(ZagPortalError.sessionRejected, lastFailure: "HTTP 4011111111111111111111").summary.count < 120,
		       "an oversized status is bounded")

		// Team classification agrees with the real guard on every case.
		let personal = ZagNativeDeveloperTeam(teamID: "ABCDE12345", name: "Someone (Personal Team)", status: "active", type: "Free")
		let paid = ZagNativeDeveloperTeam(teamID: "PAIDTEAM01", name: "Company Ltd", status: "active", type: "Company/Organization")
		let teamCases: [(String, [ZagNativeDeveloperTeam], String, D.TeamFault?)] = [
			("Personal Team present", [personal, paid], "ABCDE12345", nil),
			("no teams", [], "ABCDE12345", .noTeams),
			("installed team absent", [paid], "ABCDE12345", .expectedTeamAbsent),
			("installed team is paid", [personal, paid], "PAIDTEAM01", .expectedTeamNotPersonal),
			("installed team inactive", [.init(teamID: "ABCDE12345", name: "x (Personal Team)", status: "inactive", type: "Free")], "ABCDE12345", .expectedTeamInactive),
			("installed team with an unknown membership", [.init(teamID: "ABCDE12345", name: "Someone", status: "active", type: "Xcode Club")], "ABCDE12345", .expectedTeamUnrecognised),
			("installed team without membership", [.init(teamID: "ABCDE12345", name: "Someone", status: "active", type: nil)], "ABCDE12345", .expectedTeamUnrecognised),
			("personal by name only", [.init(teamID: "ABCDE12345", name: "A (Personal Team)", status: "active", type: nil)], "ABCDE12345", nil),
			("invalid team identifier", [.init(teamID: "abc", name: "x (Personal Team)", status: "active", type: "Free")], "abc", .expectedTeamIdentifierInvalid),
		]
		for (label, teams, expected, fault) in teamCases {
			let guardFound = ZagNativeDeveloperTeam.personalTeam(in: teams, expectedID: expected) != nil
			let d = D.teamFault(teams.map { .init(teamID: $0.teamID, status: $0.status, membership: $0.type, isPersonal: $0.isPersonalTeam) }, expectedID: expected)
			let reported: D.TeamFault? = if case let .teamClassification(f, _, _) = d { f } else { nil }
			expect(guardFound == (d == nil) && reported == fault && (d.map(clean) ?? true),
			       "team classification, \(label): \(d?.summary ?? "accepted")")
		}
		let odd = D.teamFault([.init(teamID: "ABCDE12345", status: "Suspended by petar@example.com", membership: "Free TEAMSECRET1", isPersonal: false)], expectedID: "ABCDE12345")
		expect(odd?.summary.contains("membership free, status unrecognised") == true && odd.map(clean) == true,
		       "membership and status are reduced to known words")

		if failures > 0 { print("\(failures) diagnosis test(s) failed"); exit(1) }
		print("All AT04 diagnosis tests passed")
	}
}
