import Foundation

/// The sanitised cause of an AT04 failure in the Apple validation stages of
/// desktop Apple ID transfer (scripts/test-zag-account-transfer-diagnosis.sh).
/// It carries fixed categories, HTTP statuses and Apple's numeric result codes
/// only: never tokens, header values, identifiers, team names, email
/// addresses or Apple's message text.
enum ZagAccountTransferDiagnosis: Equatable, Sendable {

	/// Experimental request compatibility with the desktop developer
	/// session issuer. Preserve all account and authentication headers.
	static func desktopCompatibleHeaders(
		_ headers: [String: String]
	) -> [String: String] {
		var result = headers.filter {
			$0.key.lowercased() != "x-xcode-version"
		}
		result["X-Xcode-Version"] = "27.0 (27A5218g)"
		return result
	}

	/// Why no developer services headers could be made for the transferred session.
	enum HeaderFault: String, Error, Equatable, Sendable {
		case tokenUnusable = "the transferred session is expired or incomplete"
		case profileUnavailable = "the on-device authentication profile is unavailable"
		case generationFailed = "the authentication library could not build the headers"
		case missingSessionToken = "the headers carry no session token"
	}

	/// Why the exact Personal Team guard refused the team list.
	enum TeamFault: String, Equatable, Sendable {
		case noTeams = "Apple returned no teams"
		case expectedTeamAbsent = "the installed team is not one of the account's teams"
		case expectedTeamIdentifierInvalid = "the installed team identifier is not a valid team identifier"
		case expectedTeamInactive = "the installed team is not active"
		case expectedTeamNotPersonal = "the installed team is not a Personal Team"
		case expectedTeamUnrecognised = "the installed team was not recognised as a Personal Team"
	}

	case headers(HeaderFault)
	case sessionRejected(http: Int?, apple: Int?)
	case transport(String)
	case malformedResponse(http: Int?, apple: Int?)
	case rateLimited(http: Int?)
	case appleRejected(http: Int?, apple: Int?)
	case teamClassification(TeamFault, membership: String, status: String)
	case unclassified

	var code: String {
		switch self {
		case .headers: "AT04-H"
		case .sessionRejected: "AT04-S"
		case .transport: "AT04-T"
		case .malformedResponse: "AT04-M"
		case .rateLimited: "AT04-R"
		case .appleRejected: "AT04-A"
		case .teamClassification: "AT04-C"
		case .unclassified: "AT04-U"
		}
	}

	var summary: String {
		switch self {
		case let .headers(fault): "\(code): authentication headers could not be generated (\(fault.rawValue))"
		case let .sessionRejected(http, apple): "\(code): Apple rejected the session\(Self.status(http, apple))"
		case let .transport(reason): "\(code): the request did not reach Apple (\(reason))"
		case let .malformedResponse(http, apple): "\(code): Apple's response could not be read\(Self.status(http, apple))"
		case let .rateLimited(http): "\(code): Apple limited requests\(Self.status(http, nil))"
		case let .appleRejected(http, apple): "\(code): Apple refused the request\(Self.status(http, apple))"
		case let .teamClassification(fault, membership, status): "\(code): \(fault.rawValue) (membership \(membership), status \(status))"
		case .unclassified: "\(code): unexpected failure"
		}
	}

	private static func status(_ http: Int?, _ apple: Int?) -> String {
		let parts = [http.map { "HTTP \($0)" }, apple.map { "Apple code \($0)" }].compactMap { $0 }
		return parts.isEmpty ? "" : " (\(parts.joined(separator: ", ")))"
	}

	/// Classifies an error thrown by header generation or a developer services
	/// request. `lastFailure` is the portal's sanitised fault line; only its
	/// HTTP status and Apple result code are kept.
	static func classify(_ error: Error, lastFailure: String?) -> Self {
		let http = number(after: "HTTP ", in: lastFailure), apple = number(after: "Apple code ", in: lastFailure)
		switch error {
		case let fault as HeaderFault:
			return .headers(fault)
		case let failure as ZagTransportError:
			switch failure {
			case .offline: return .transport("offline")
			case .timedOut: return .transport("timed out")
			case .cancelled: return .transport("cancelled")
			case .responseTooLarge: return .transport("response too large")
			default: return .transport("refused before sending")
			}
		case let failure as ZagPortalOperationFailure:
			return classify(failure.underlying, http: http, apple: failure.resultCode ?? apple)
		case let failure as ZagPortalError:
			return classify(failure, http: http, apple: apple)
		default:
			return .unclassified
		}
	}

	private static func classify(_ error: ZagPortalError, http: Int?, apple: Int?) -> Self {
		switch error {
		case .sessionRejected: .sessionRejected(http: http, apple: apple)
		case .network: .transport("network")
		case .rateLimited: .rateLimited(http: http)
		case .malformedResponse: .malformedResponse(http: http, apple: apple)
		default: .appleRejected(http: http, apple: apple)
		}
	}

	private static func number(after prefix: String, in text: String?) -> Int? {
		guard let text, let start = text.range(of: prefix)?.upperBound else { return nil }
		let digits = text[start...].prefix { $0 == "-" || $0.isNumber }
		return Int(digits.prefix(12))
	}

	/// A team as the guard sees it: identifier, status, Apple's membership
	/// name and whether `isPersonalTeam` holds.
	struct Team: Sendable {
		let teamID: String
		let status: String
		let membership: String?
		let isPersonal: Bool
	}

	/// Why `ZagNativeDeveloperTeam.personalTeam(in:expectedID:)` found no team,
	/// or nil when it would have found one.
	static func teamFault(_ teams: [Team], expectedID: String) -> Self? {
		guard !teams.isEmpty else { return .teamClassification(.noTeams, membership: "none", status: "none") }
		guard let team = teams.first(where: { $0.teamID == expectedID }) else {
			return .teamClassification(.expectedTeamAbsent, membership: "none", status: "none")
		}
		let membership = category(team.membership, known: ["free", "personal", "individual", "company", "organization", "enterprise"])
		let status = category(team.status, known: ["active", "inactive", "expired", "disabled", "revoked", "pending", "unknown"])
		if teams.contains(where: { $0.teamID == expectedID && $0.isPersonal }) { return nil }
		guard ZagDeveloperTeam.isValidIdentifier(team.teamID) else {
			return .teamClassification(.expectedTeamIdentifierInvalid, membership: membership, status: status)
		}
		if ["inactive", "expired", "disabled", "revoked", "pending"].contains(team.status.lowercased()) {
			return .teamClassification(.expectedTeamInactive, membership: membership, status: status)
		}
		let fault: TeamFault = membership == "unrecognised" || membership == "none" ? .expectedTeamUnrecognised : .expectedTeamNotPersonal
		return .teamClassification(fault, membership: membership, status: status)
	}

	/// Apple's membership and status names reduced to a known word, so free
	/// text from a response is never repeated.
	private static func category(_ value: String?, known: [String]) -> String {
		guard let value = value?.lowercased(), !value.isEmpty else { return "none" }
		return known.first { value.contains($0) } ?? "unrecognised"
	}
}
