import Foundation

// Pure, offline-testable classification for the native (Option B) sign-in.
// No SwiftUI and no engine side effects: every branch is a function of the
// engine's sanitized outcome, so scripts/test-zag-native-signin.sh exercises
// it without the ZagAppleAuth xcframework or a device. The engine's own Apple
// strings are never shown; each case maps to a fixed, secret-free message.

/// The user-facing phase of the native sign-in screen.
enum ZagNativeSignInPhase: Equatable, Sendable {
	case signedOut
	case authenticating
	case awaitingConsent
	case selectingPhone
	case awaitingCode
	case submitting
	case signedIn
	case failed

	/// Once verification has started, keep its presentation stable
	/// until authentication finishes or is explicitly cancelled.
	func verificationPresented(previouslyPresented: Bool) -> Bool {
		switch self {
		case .awaitingConsent, .selectingPhone, .awaitingCode:
			return true
		case .authenticating, .submitting:
			return previouslyPresented
		case .signedOut, .signedIn, .failed:
			return false
		}
	}
}

/// A meaningful, secret-free failure with a concrete recovery action. Produced
/// only from the engine's sanitized report/outcome — never from raw Apple
/// responses, and never carrying passwords, codes, tokens or device identifiers.
struct ZagNativeSignInFailure: Equatable, Sendable {
	enum Recovery: Equatable, Sendable {
		case retry                 // transient; try again
		case checkCredentials      // wrong Apple Account / password / code
		case provisionADI          // on-device ADI profile needed first
		case unsupportedBuild      // the native engine is not linked in this build
		case waitAndRetry          // Apple rate-limited or temporarily unavailable
		case deviceIdentity        // Apple rejected the device identity before credentials
	}
	let message: String
	let recovery: Recovery
	/// A sanitized, stage-specific diagnostic (stage, Apple `ec`, HTTP status and
	/// Apple's already-sanitized `em` message). Never a credential, token, session
	/// value or device identifier. Shown to the owner as secondary detail so a
	/// live failure yields evidence rather than a bare message.
	var detail: String? = nil

	var recoveryText: String {
		switch recovery {
		case .retry:            return ZagAppLanguage.localized("Please try signing in again.")
		case .checkCredentials: return ZagAppLanguage.localized("Check your Apple Account, password or code, then try again.")
		case .provisionADI:     return ZagAppLanguage.localized("Complete on-device provisioning first, then sign in.")
		case .unsupportedBuild: return ZagAppLanguage.localized("This build does not include the native sign-in engine.")
		case .waitAndRetry:     return ZagAppLanguage.localized("Wait a moment and try again.")
		case .deviceIdentity:   return ZagAppLanguage.localized("Apple did not accept this device's identity. Re-provision on-device ADI, then try again.")
		}
	}
}

enum ZagNativeSignInClassifier {
	/// A GrandSlam outcome → a failure, or nil when authentication succeeded.
	/// `developerOK` is whether the developer-session exchange also succeeded;
	/// a signed-in account with no developer session is still a failure to use.
	static func failure(outcome: ZagAppleAuthSignInOutcome, developerOK: Bool) -> ZagNativeSignInFailure? {
		switch outcome {
		case .authenticated:
			return developerOK ? nil
				: ZagNativeSignInFailure(message: "Signed in, but a developer session could not be established.",
										 recovery: .retry)
		case .twoFactorRequired, .twoFactorRequiredAtCeiling:
			// The code gate was reached but no code was submitted (cancelled /
			// none provided). Not an error to hide — it needs another attempt.
			return ZagNativeSignInFailure(message: "Two-factor verification was not completed.", recovery: .retry)
		case .rejected(let code):
			if Self.twoFactorRejectionCodes.contains(code) {
				return ZagNativeSignInFailure(message: "The verification code was not accepted.", recovery: .checkCredentials)
			}
			return ZagNativeSignInFailure(message: "Apple did not accept the sign-in.", recovery: .checkCredentials)
		case .httpError(let status):
			if status == 429 { return ZagNativeSignInFailure(message: "Apple is rate-limiting sign-in.", recovery: .waitAndRetry) }
			return ZagNativeSignInFailure(message: "Apple's sign-in service is temporarily unavailable (HTTP \(status)).", recovery: .waitAndRetry)
		case .transportFailed:
			return ZagNativeSignInFailure(message: "Could not reach Apple. Check the network connection.", recovery: .retry)
		case .notProvisioned:
			return ZagNativeSignInFailure(message: "This \(ZagDeviceWording.noun) has no on-device provisioning profile yet.", recovery: .provisionADI)
		}
	}

	/// A thrown engine error (not a GrandSlam outcome) → a failure.
	static func failure(error: ZagAppleAuthError) -> ZagNativeSignInFailure {
		switch error {
		case .unavailable:        return ZagNativeSignInFailure(message: "The native Apple engine is not linked in this build.", recovery: .unsupportedBuild)
		case .notProvisioned:     return ZagNativeSignInFailure(message: "This \(ZagDeviceWording.noun) has no on-device provisioning profile yet.", recovery: .provisionADI)
		case .provisioningFailed: return ZagNativeSignInFailure(message: "On-device provisioning failed.", recovery: .provisionADI)
		case .transportBlocked:   return ZagNativeSignInFailure(message: "Could not reach Apple. Check the network connection.", recovery: .retry)
		case .malformedHeaders:   return ZagNativeSignInFailure(message: "The device identity headers were malformed.", recovery: .retry)
		case .keychain:           return ZagNativeSignInFailure(message: "Secure storage could not be read on this device.", recovery: .retry)
		}
	}

	/// Known GrandSlam `ec` codes for a rejected verification code (negative).
	static let twoFactorRejectionCodes: Set<Int> = [-21669, -22406, -28248]

	/// Known GrandSlam `ec` codes for a genuine credential rejection (wrong
	/// Apple Account or password) — Apple validated the SRP proof and refused it.
	static let credentialRejectionCodes: Set<Int> = [-20101, -22406, -20751]

	/// A full classification from the sanitized sign-in report. Uses the stage,
	/// `ec`, HTTP status and Apple message to distinguish a genuine credential
	/// rejection from a device-identity / provisioning / protocol / transport
	/// failure, and attaches a sanitized, stage-specific diagnostic. `nil` when
	/// authentication and the developer session both succeeded.
	static func failure(report: ZagAppleAuthSignInReport, developerOK: Bool) -> ZagNativeSignInFailure? {
		let detail = diagnostic(stage: report.stage, ec: report.ec, http: report.httpStatus,
								message: report.appleMessage, requestCount: report.requestCount,
								refusals: report.refusals ?? [], trace: report.httpTrace)
		switch report.outcome {
		case .authenticated:
			guard !developerOK else { return nil }
			let devDetail = report.developerOutcome.map { "developer session: \($0)" } ?? detail
			return ZagNativeSignInFailure(message: "Signed in, but a developer session could not be established.",
										  recovery: .retry, detail: devDetail)
		case .rejected(let code):
			if twoFactorRejectionCodes.contains(code) {
				return ZagNativeSignInFailure(message: "The verification code was not accepted.", recovery: .checkCredentials, detail: detail)
			}
			// A rejection at the account-lookup stage (request 1), before any SRP
			// password proof, is a device-identity / client-info problem, not a
			// credential one. A rejection at the SRP stages with a known
			// credential `ec` is genuine; otherwise it is identity/protocol.
			let atLookup = report.stage == "lookup" || report.requestCount <= 1
			if atLookup {
				return ZagNativeSignInFailure(message: "Apple rejected this device before any password was checked (account-lookup stage).",
											  recovery: .deviceIdentity, detail: detail)
			}
			if credentialRejectionCodes.contains(code) {
				return ZagNativeSignInFailure(message: "Apple did not accept the Apple Account or password.", recovery: .checkCredentials, detail: detail)
			}
			return ZagNativeSignInFailure(message: "Apple rejected the sign-in at the \(report.stage ?? "SRP") stage.", recovery: .deviceIdentity, detail: detail)
		case .twoFactorRequired, .twoFactorRequiredAtCeiling:
			return ZagNativeSignInFailure(message: "Two-factor verification was not completed.", recovery: .retry, detail: detail)
		case .httpError(let status):
			var message = status == 429 ? "Apple is rate-limiting sign-in." : "Apple's sign-in service returned HTTP \(status)."
			if acceptedCodeThenFailed(report.httpTrace) {
				message = "Your verification code was accepted, but Apple did not complete the final sign-in step. "
					+ "Nothing on this \(ZagDeviceWording.noun) was changed. Sign in again later: Apple may not ask for another code."
			}
			if let wait = retryAfterText(report.httpTrace.last?.metadata["retry-after"]) { message += " " + wait }
			return ZagNativeSignInFailure(message: message, recovery: .waitAndRetry, detail: detail)
		case .transportFailed:
			return ZagNativeSignInFailure(message: "Could not reach Apple. Check the network connection.", recovery: .retry, detail: detail)
		case .notProvisioned:
			return ZagNativeSignInFailure(message: "This \(ZagDeviceWording.noun) has no on-device provisioning profile yet.", recovery: .provisionADI, detail: detail)
		}
	}

	/// Whether Apple accepted a 2FA code and the SRP exchange repeated after it
	/// then failed. On 2026-11-24 and 2026-12-08 the next sign-in on the same
	/// device identity after an accepted code needed no new code.
	static func acceptedCodeThenFailed(_ trace: [ZagHTTPTraceEntry]) -> Bool {
		guard let last = trace.last, last.status != 200, last.stage.hasPrefix("reauth-srp") else { return false }
		return trace.contains { $0.stage == "code-submission" && $0.status == 200 }
	}

	/// Apple's requested wait, from a sanitized Retry-After (seconds or an
	/// HTTP date), or nil when Apple gave none. No wait is ever invented.
	static func retryAfterText(_ value: String?) -> String? {
		guard let value, !value.isEmpty else { return nil }
		if let seconds = Int(value), seconds >= 0 {
			return "Apple asked to wait \(seconds >= 120 ? "\(seconds / 60) minutes" : "\(seconds) seconds") before trying again."
		}
		return "Apple asked to wait until \(value) before trying again."
	}

	/// A sanitized, human-readable one-line diagnostic. Contains only the stage,
	/// Apple `ec`, HTTP status, Apple's pre-sanitized message and — when a request
	/// was refused before it left the device — the refusal's class and reason
	/// (e.g. `verificationInitiation/no-consent`, `transport/method-put`). No
	/// secrets: the refusal record is only a class name and a fixed reason string.
	/// A failed request is numbered, and a trace with a failure lists every
	/// request by operation and status, with any allowlisted content type and
	/// Retry-After, so the failing operation is shown rather than inferred.
	static func diagnostic(stage: String?, ec: Int?, http: Int?, message: String?, requestCount: Int,
						   refusals: [[String: String]] = [], trace: [ZagHTTPTraceEntry] = []) -> String? {
		var parts: [String] = []
		if let stage { parts.append("request \(requestCount) \(stage)") } else { parts.append("request \(requestCount)") }
		if let ec { parts.append("Apple ec \(ec)") }
		if let http { parts.append("HTTP \(http)") }
		if let message, !message.isEmpty { parts.append(message) }
		if let r = refusals.first, let cls = r["class"], let reason = r["reason"] {
			parts.append("refused: \(cls)/\(reason)")
		}
		if trace.contains(where: { $0.status != 200 }) {
			parts.append("trace " + traceSummary(trace, connections: false))
		}
		return parts.isEmpty ? nil : parts.joined(separator: " · ")
	}

	/// Each request's operation and status, with any content type, Retry-After
	/// and, when `connections`, whether its connection was new and its protocol.
	/// Built only from the sanitized trace: no request or response content.
	static func traceSummary(_ trace: [ZagHTTPTraceEntry], connections: Bool = true) -> String {
		trace.map { entry in
			let m = entry.metadata
			let meta = [m["content-type"].map { String($0.split(separator: ";")[0]) },
						m["retry-after"].map { "retry-after \($0)" },
						connections ? m["bytes"].map { "\($0) B" } : nil,
						connections ? m["connection"] : nil,
						connections ? m["protocol"] : nil,
						connections ? m["transactions"].map { "tx \($0)" } : nil,
						connections ? m["redirects"].map { "redirects \($0)" } : nil,
						connections ? m["ms"].map { "\($0) ms" } : nil,
						connections ? m["skew"].map { "skew \($0)s" } : nil].compactMap { $0 }
			return "\(entry.stage) \(entry.status)" + (meta.isEmpty ? "" : " (\(meta.joined(separator: ", ")))")
		}.joined(separator: " > ")
	}
}
