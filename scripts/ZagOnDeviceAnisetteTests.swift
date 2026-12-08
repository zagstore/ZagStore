import Foundation

// Phase C: the on-device apple-auth anisette provider and its broker wiring.
// Host tests — the ZagAppleAuth module is not linked here, so the provider's
// native path is compiled out and reports "not linked"; the header-shaping,
// validation, gating and broker-fallback logic is exercised directly. Nothing
// contacts Apple. The native path itself is validated on device.

@main
struct ZagOnDeviceAnisetteTests {
	static var failures = 0
	static func check(_ condition: Bool, _ name: String) {
		if condition { print("PASS: \(name)") } else { print("FAIL: \(name)"); failures += 1 }
	}

	// A representative header set as apple-auth's aauth_client_headers emits it.
	static let sampleHeaders: [String: String] = [
		"X-Apple-I-MD": "AAAA....", "X-Apple-I-MD-M": "BBBB....", "X-Apple-I-MD-RINFO": "17106176",
		"X-Mme-Device-Id": "00000000-0000-0000-0000-000000000000",
		"X-MMe-Client-Info": "<iPhone15,2> <iPhone OS;17.4;21E219> <com.apple.AuthKit/1 (com.apple.akd/1.0)>",
		"X-Apple-I-Client-Time": "2026-11-23T22:00:00Z", "X-Apple-I-TimeZone": "UTC", "X-Apple-Locale": "en_US",
		"User-Agent": "akd/1.0 CFNetwork/1410", "Content-Type": "application/x-www-form-urlencoded"
	]

	static func main() async {
		// 1. Catalogue entry.
		let cat = ZagAnisetteProviderCatalogue.onDevice
		check(cat.kind == .onDevice && cat.identifier == "apple-auth-on-device" && cat.endpoint == nil
			  && cat.evaluation == .pending, "on-device catalogue entry is correct")

		// 2. Production gate: disabled without the experiment flag; factory returns nil.
		check(ZagAppleAuthADI.isEnabled == false, "ADI gate is off in a non-experiment build")
		check(ZagAnisetteProviderFactory.make(cat) == nil, "factory yields no provider in production")

		// 3. Header shaping: only X-Apple-*/X-Mme-* survive, and the result validates.
		let subset = ZagAppleAuthMachine.anisetteSubset(sampleHeaders)
		check(subset["User-Agent"] == nil && subset["Content-Type"] == nil, "non-anisette headers are dropped")
		check(subset["X-Apple-I-MD"] != nil && subset["X-Mme-Device-Id"] != nil
			  && subset["X-MMe-Client-Info"] != nil, "anisette headers are kept")
		do {
			let data = try ZagAnisetteData(validating: subset, obtainedAt: Date())
			check(data.isFresh(at: Date()), "derived anisette data validates and is fresh")
		} catch { check(false, "derived anisette data validates: \(error)") }

		// 4. Validation rejects a non-X-Apple/X-Mme header.
		do { _ = try ZagAnisetteData(validating: ["Bad": "x"], obtainedAt: Date()); check(false, "validator rejects bad header name") }
		catch { check(true, "validator rejects bad header name") }

		// 5. Provider on host (module not linked) reports live providers disabled.
		check(ZagAppleAuthMachine.isLinked == false, "ZagAppleAuth module is not linked in host tests")
		let provider = ZagOnDeviceAnisetteProvider()
		do { _ = try await provider.anisetteData(); check(false, "provider errors when module absent") }
		catch let e as ZagAnisetteError { check(e == .liveProvidersDisabled, "provider reports liveProvidersDisabled when unlinked") }
		catch { check(false, "provider error type: \(error)") }

		// 6. Broker with the on-device config falls back to the disabled provider
		//    while live is off, and reports liveProvidersDisabled.
		let settings = ZagAnisetteProviderSettings(choice: .custom(cat))
		let broker = ZagAnisetteBroker(settings: settings) { ZagAnisetteProviderFactory.make($0) }
		do { _ = try await broker.anisetteData(); check(false, "broker errors while live disabled") }
		catch let e as ZagAnisetteError { check(e == .liveProvidersDisabled, "broker falls back to disabled provider") }
		catch { check(false, "broker error type: \(error)") }

		// 7. GrandSlam status-code parsing (used to classify a sign-in rejection).
		check(ZagAppleAuthMachine.grandSlamCode("GrandSlam complete: Apple authentication rejected (code -22410)") == -22410, "parses -22410")
		check(ZagAppleAuthMachine.grandSlamCode("AKAuthenticationError -80045 bad anisette") == -80045, "parses -80045")
		check(ZagAppleAuthMachine.grandSlamCode("GrandSlam HTTP 503") == nil, "ec parser ignores positive HTTP status")
		check(ZagAppleAuthMachine.grandSlamCode("transport failure, no code") == nil, "nil when no ec present")
		check(ZagAppleAuthMachine.grandSlamHTTPStatus("GrandSlam HTTP 503") == 503, "parses HTTP 503")
		check(ZagAppleAuthMachine.grandSlamHTTPStatus("rejected (code -22410)") == nil, "no HTTP status when absent")
		check(ZagAppleAuthMachine.signInStage(requestCount: 2) == "srp-init"
			  && ZagAppleAuthMachine.signInStage(requestCount: 3) == "srp-complete"
			  && ZagAppleAuthMachine.signInStage(requestCount: 1) == "lookup", "maps request count to stage")

		// 9. Apple `em` extraction + sanitization.
		check(ZagAppleAuthMachine.grandSlamMessage("rejected (code -22410)") == nil, "em absent -> nil")
		check(ZagAppleAuthMachine.grandSlamMessage("code -22410 em=[") == nil, "em malformed (unterminated) -> nil")
		check(ZagAppleAuthMachine.grandSlamMessage("em=[]") == nil, "em empty -> nil")
		check(ZagAppleAuthMachine.grandSlamMessage("em=[This action could not be completed.]")
			  == "This action could not be completed.", "em plain passes through")
		// Sensitive values inside em are redacted.
		let sensitive = ZagAppleAuthMachine.grandSlamMessage("em=[problem for user@example.com now]") ?? ""
		check(!sensitive.contains("@example.com") && !sensitive.contains("user@"), "em redacts an email address")
		// Oversized em is length-bounded with an ellipsis.
		let big = "em=[" + String(repeating: "warn ", count: 100) + "]"
		let bounded = ZagAppleAuthMachine.grandSlamMessage(big, limit: 32) ?? ""
		check(bounded.count <= 33 && bounded.hasSuffix("…"), "em is length-bounded")
		// Control characters are stripped.
		check(!(ZagAppleAuthMachine.sanitizeAppleMessage("a\nb\tc").contains("\n")), "em strips control chars")

		// 7b. Platform / client-info consistency (E2 Mac-identity experiment).
		check(ZagAppleAuthPlatform.mac.clientInfoOS == "macOS"
			  && ZagAppleAuthPlatform.iphone.clientInfoOS == "iPhone OS", "platform OS tokens")
		let macHeaders = ["X-MMe-Client-Info": "<MacBookPro18,3> <macOS;13.1;22C65> <com.apple.AuthKit/1 (com.apple.akd/1.0)>"]
		check(ZagAppleAuthMachine.clientInfoConsistent(macHeaders, platform: .mac), "mac headers consistent with .mac")
		check(!ZagAppleAuthMachine.clientInfoConsistent(macHeaders, platform: .iphone), "mac headers inconsistent with .iphone")
		check(ZagAppleAuthMachine.clientInfoConsistent(sampleHeaders, platform: .iphone), "iphone sample consistent with .iphone")
		check(!ZagAppleAuthMachine.clientInfoConsistent(sampleHeaders, platform: .mac), "iphone sample inconsistent with .mac (the -22410 hybrid)")
		check(!ZagAppleAuthMachine.clientInfoConsistent([:], platform: .mac), "missing client-info -> inconsistent")

		// 7d. Legacy Mac identity (E3): client-info OS token, consistency matrix,
		//     header overrides and User-Agent, and shared Mac algorithm.
		check(ZagAppleAuthPlatform.macLegacy.clientInfoOS == "Mac OS X", "macLegacy OS token is 'Mac OS X'")
		check(ZagAppleAuthPlatform.macLegacy.rawValue == "mac-legacy", "macLegacy scope label")
		check(ZagAppleAuthPlatform.macLegacy.usesMacAlgorithm && ZagAppleAuthPlatform.mac.usesMacAlgorithm
			  && !ZagAppleAuthPlatform.iphone.usesMacAlgorithm, "macLegacy shares the Mac algorithm")
		let legacyHeaders = ["X-MMe-Client-Info": "<MacBookPro13,3> <Mac OS X;26.6;25F84> <com.apple.AuthKit/1 (com.apple.akd/1.0)>"]
		check(ZagAppleAuthMachine.clientInfoConsistent(legacyHeaders, platform: .macLegacy), "legacy headers consistent with .macLegacy")
		check(!ZagAppleAuthMachine.clientInfoConsistent(legacyHeaders, platform: .mac), "legacy headers inconsistent with .mac (not 'macOS;')")
		check(!ZagAppleAuthMachine.clientInfoConsistent(legacyHeaders, platform: .iphone), "legacy headers inconsistent with .iphone")
		check(!ZagAppleAuthMachine.clientInfoConsistent(macHeaders, platform: .macLegacy), "mac 'macOS;' headers inconsistent with .macLegacy (the 503 token)")
		// Header overrides: only macLegacy supplies them; values match the
		// independently-confirmed working config; iPhone/Mac supply none.
		check(ZagAppleAuthPlatform.mac.headerOverrides == nil && ZagAppleAuthPlatform.iphone.headerOverrides == nil, "mac/iphone supply no overrides")
		let ov = ZagAppleAuthPlatform.macLegacy.headerOverrides ?? [:]
		check(ov["X-MMe-Client-Info"]?.contains("Mac OS X;") == true && ov["X-MMe-Client-Info"]?.contains("macOS;") == false, "macLegacy override carries the legacy client-info")
		check(ov["User-Agent"] == "akd/1.0 CFNetwork/811.5.4 Darwin/16.7.0", "macLegacy override carries the legacy User-Agent")

		// 7c. Safe HTTP diagnostic capture: header-value sanitizer + trace builder.
		check(ZagAppleAuthTransport.sanitizeHeaderValue(nil) == nil, "header value missing -> nil")
		check(ZagAppleAuthTransport.sanitizeHeaderValue("") == nil, "header value empty -> nil")
		check(ZagAppleAuthTransport.sanitizeHeaderValue("   ") == nil, "header value whitespace-only -> nil")
		check(ZagAppleAuthTransport.sanitizeHeaderValue("120") == "120", "numeric Retry-After passes through")
		check(ZagAppleAuthTransport.sanitizeHeaderValue("Wed, 21 Oct 2026 07:28:00 GMT") == "Wed, 21 Oct 2026 07:28:00 GMT", "HTTP-date Retry-After passes through")
		// Malformed: a CRLF-injecting value must not carry control chars through.
		let malformed = ZagAppleAuthTransport.sanitizeHeaderValue("30\r\nX-Injected: evil") ?? ""
		check(!malformed.contains("\r") && !malformed.contains("\n"), "malformed header value is de-controlled (no CRLF)")
		// Oversized: bounded with an ellipsis.
		let oversized = ZagAppleAuthTransport.sanitizeHeaderValue(String(repeating: "A", count: 500), limit: 32) ?? ""
		check(oversized.count <= 33 && oversized.hasSuffix("…"), "oversized header value is length-bounded")
		check(ZagAppleAuthTransport.allowedResponseHeaders == ["retry-after", "content-type"], "only Retry-After and Content-Type are allowlisted")
		// Stage mapping + trace builder.
		check(ZagAppleAuthMachine.provisionStage(requestCount: 1) == "lookup"
			  && ZagAppleAuthMachine.provisionStage(requestCount: 2) == "start-provisioning"
			  && ZagAppleAuthMachine.provisionStage(requestCount: 3) == "finish-provisioning", "provision stage mapping")
		let rawTrace: [(status: Int, metadata: [String: String])] = [(200, [:]), (200, [:]), (503, ["retry-after": "120"])]
		let built = ZagAppleAuthMachine.httpTrace(rawTrace, stageFor: ZagAppleAuthMachine.signInStage)
		check(built.count == 3 && built[0].stage == "lookup" && built[1].stage == "srp-init"
			  && built[2].stage == "srp-complete" && built[2].status == 503
			  && built[2].metadata["retry-after"] == "120", "trace builder labels stages and keeps allowlisted metadata")

		// 7e. Phase 1 — precise classification of a post-completion ceiling
		//     refusal vs a genuine network error (never from HTTP 200 alone).
		check(ZagAppleAuthMachine.networkErrorOutcome(hitCeiling: true, all200: true) == .twoFactorRequiredAtCeiling,
			  "ceiling refusal after all-200 -> two-factor-required-at-ceiling")
		check(ZagAppleAuthMachine.networkErrorOutcome(hitCeiling: false, all200: true) == .transportFailed,
			  "network error without ceiling refusal -> transport-failed (not 2FA)")
		check(ZagAppleAuthMachine.networkErrorOutcome(hitCeiling: true, all200: false) == .transportFailed,
			  "ceiling refusal but a non-200 occurred -> transport-failed (not 2FA)")

		// 7f. Phase 2 — request classification, per-class ceilings, consent gate,
		//     controller cancellation, session-store round-trip.
		check(ZagAppleAuthRequestClass.classify(url: "https://gsa.apple.com/grandslam/GsService2/lookup", method: "GET") == .authentication, "GsService2/lookup -> authentication")
		check(ZagAppleAuthRequestClass.classify(url: "https://gsa.apple.com/grandslam/GsService2") == .authentication, "GsService2 SRP -> authentication")
		// Opaque URL-bag bases still classify as verification (consent-gated):
		check(ZagAppleAuthRequestClass.classify(url: "https://gsa.apple.com/auth/opaque-secondary", method: "GET") == .verificationInitiation, "post-auth config GET -> verification-initiation")
		check(ZagAppleAuthRequestClass.classify(url: "https://gsa.apple.com/auth/x/verify/phone", method: "PUT") == .verificationInitiation, "SMS delivery PUT -> verification-initiation")
		check(ZagAppleAuthRequestClass.classify(url: "https://gsa.apple.com/auth/opaque-trusteddevice", method: "GET") == .verificationInitiation, "trusted-device push -> verification-initiation")
		check(ZagAppleAuthRequestClass.classify(url: "https://gsa.apple.com/auth/x/verify/phone/securitycode") == .codeSubmission, "SMS securitycode -> code-submission")
		// Trusted-device submit is identified by the security-code request header:
		check(ZagAppleAuthRequestClass.classify(url: "https://gsa.apple.com/auth/opaque-validate", method: "GET", hasSecurityCodeHeader: true) == .codeSubmission, "validateCode w/ security-code header -> code-submission")
		// Regression: validateCode served UNDER /grandslam/GsService2 must still be
		// code-submission (the security-code header wins over the GsService2 path),
		// else it is mis-counted as authentication and exhausts that ceiling.
		check(ZagAppleAuthRequestClass.classify(url: "https://gsa.apple.com/grandslam/GsService2/validate", method: "GET", hasSecurityCodeHeader: true) == .codeSubmission, "GsService2-hosted validateCode w/ header -> code-submission")
		check(ZagAppleAuthRequestClass.classify(url: "https://gsa.apple.com/auth/opaque-validate", method: "GET") == .verificationInitiation, "validate URL w/o header -> verification-initiation")
		check(ZagAppleAuthRequestClass.classify(url: "not-a-url") == .other, "non-https -> other")
		// ADI provisioning (midStart/midFinish, resolved from the URL-bag and NOT
		// under /grandslam/GsService2) is authentication, never verification: it
		// must not be consent-gated, or the sign-in's own provisioning step is
		// refused before any password is sent (the pre-request sign-in failure).
		check(ZagAppleAuthRequestClass.classify(url: "https://gsa.apple.com/grandslam/midStartProvisioning", method: "POST") == .authentication, "ADI midStartProvisioning -> authentication (never consent-gated)")
		check(ZagAppleAuthRequestClass.classify(url: "https://gsa.apple.com/grandslam/midFinishProvisioning", method: "POST") == .authentication, "ADI midFinishProvisioning -> authentication (never consent-gated)")
		let pol = ZagTwoFactorPolicy()
		check(pol.consentToDeliver == false, "consent defaults to NOT granted")
		check(pol.authenticationCeiling == 7 && pol.verificationInitiationCeiling == 2 && pol.codeSubmissionCeiling == 1, "default per-class ceilings (auth sized for provisioning)")
		check(pol.allows(.verificationInitiation, alreadyAccepted: 0) == false, "verification delivery refused without consent")
		var consented = pol; consented.consentToDeliver = true
		check(consented.allows(.verificationInitiation, alreadyAccepted: 0) == true, "verification delivery allowed after consent")
		check(consented.allows(.verificationInitiation, alreadyAccepted: 2) == false, "verification delivery refused past its ceiling")
		check(consented.allows(.codeSubmission, alreadyAccepted: 0) == true && consented.allows(.codeSubmission, alreadyAccepted: 1) == false, "code submission capped at 1")
		check(consented.allows(.authentication, alreadyAccepted: 6) == true && consented.allows(.authentication, alreadyAccepted: 7) == false, "authentication capped at 7 (provisioning + login)")
		// Developer-session apptokens is a POST to /grandslam/GsService2, so it is
		// authentication-class: it can never be classified as verification and so is
		// never consent-gated and can never initiate a 2FA delivery (audit item 5).
		check(ZagAppleAuthRequestClass.classify(url: "https://gsa.apple.com/grandslam/GsService2", method: "POST") == .authentication, "apptokens POST GsService2 -> authentication (never consent-gated)")
		check(pol.allows(.authentication, alreadyAccepted: 0) == true, "authentication never requires consent (unlike verification)")
		// Combined fresh-login -> developer-session flow raises the authentication
		// ceiling by one: a full 2FA login (5 auth) plus the apptokens exchange (1
		// auth) must fit, a further request must not (audit item 4).
		var combined = ZagTwoFactorPolicy(); combined.authenticationCeiling += 1
		check(combined.authenticationCeiling == 8, "combined flow raises authentication ceiling to 8")
		check(combined.allows(.authentication, alreadyAccepted: 7) == true && combined.allows(.authentication, alreadyAccepted: 8) == false, "combined flow admits provisioning + login + apptokens, no more")
		check(combined.verificationInitiationCeiling == pol.verificationInitiationCeiling && combined.codeSubmissionCeiling == pol.codeSubmissionCeiling, "combined flow leaves verification/code ceilings untouched")
		let denier = ZagDenyingTwoFactorController()
		check(denier.consentToDeliver() == false && denier.provideCode() == nil && denier.didCancel, "denying controller cancels cleanly, no code")
		let sessions = ZagAppleAuthSessionStore()
		try? sessions.delete(scope: "unit-test")
		check(sessions.hasSession(scope: "unit-test") == false, "no session before save")
		try? sessions.save(Data("opaque".utf8), scope: "unit-test")
		check(sessions.hasSession(scope: "unit-test") == true, "session present after save")
		try? sessions.delete(scope: "unit-test")
		check(sessions.hasSession(scope: "unit-test") == false, "session gone after delete")

		// Developer-session: verified success is token + unexpired + GS header,
		// never HTTP 200 alone; any shortfall is failed/expired.
		check(ZagAppleAuthMachine.developerSessionOutcome(ok: true, tokenPresent: true, expiryValid: true, headerHasToken: true) == .ok, "dev-session ok = token+unexpired+GS header")
		check(ZagAppleAuthMachine.developerSessionOutcome(ok: true, tokenPresent: false, expiryValid: true, headerHasToken: true) == .failed, "dev-session no token -> failed")
		check(ZagAppleAuthMachine.developerSessionOutcome(ok: true, tokenPresent: true, expiryValid: false, headerHasToken: true) == .expired, "dev-session expired -> expired")
		check(ZagAppleAuthMachine.developerSessionOutcome(ok: true, tokenPresent: true, expiryValid: true, headerHasToken: false) == .failed, "dev-session no GS header -> failed")
		check(ZagAppleAuthMachine.developerSessionOutcome(ok: false, tokenPresent: true, expiryValid: true, headerHasToken: true) == .failed, "dev-session not-ok -> failed")
		// Session store round-trips opaque bytes (used only to reconstruct the session).
		let devStore = ZagAppleAuthSessionStore()
		try? devStore.delete(scope: "unit-test-ds")
		check(devStore.load(scope: "unit-test-ds") == nil, "no session bytes before save")
		try? devStore.save(Data([0x62, 0x70, 0x6c, 0x69, 0x73, 0x74]), scope: "unit-test-ds")
		check(devStore.load(scope: "unit-test-ds") == Data([0x62, 0x70, 0x6c, 0x69, 0x73, 0x74]), "session bytes round-trip")
		try? devStore.delete(scope: "unit-test-ds")

		#if canImport(SwiftUI)
		let coord = ZagTwoFactorCoordinator()
		check(coord.didCancel == false, "coordinator not cancelled initially")
		coord.cancel()
		check(coord.didCancel == true, "coordinator cancelled after cancel()")
		check(coord.requestConsent() == false, "consent denied once cancelled")
		check(coord.provideCode() == nil, "no code provided once cancelled")
		let choices = ZagTwoFactorCoordinator.parseChoices("[{\"id\":42,\"display_number\":\"(•••) •••-1234\"}]")
		check(choices.count == 1 && choices.first?.id == 42, "phone choices parsed from JSON")
		#endif

		// 7j. Apple's edge answers two requests per connection (AltStore#1782).
		//     A local stub reproduces it per session; nothing leaves the host.
		let gsa = "https://gsa.apple.com/grandslam/GsService2"
		func srp(_ o: String) -> Data {
			(try? PropertyListSerialization.data(fromPropertyList: ["Header": ["Version": "1.0.1"], "Request": ["o": o, "u": "redacted"]],
												 format: .xml, options: 0)) ?? Data()
		}
		let signInSequence: [(String, String, Data)] = [("\(gsa)/lookup", "GET", Data()), (gsa, "POST", srp("init")), (gsa, "POST", srp("complete"))]
		func run(_ transport: ZagAppleAuthTransport, _ requests: [(String, String, Data)]) -> [Int] {
			requests.map { transport.perform(url: $0.0, method: $0.1, headers: [:], body: $0.2)?.0 ?? -1 }
		}
		// Control: one connection for the whole sign-in reproduces the reported failure.
		let shared = ZagAppleAuthTransport(allowNetwork: true, maxRequests: 3, configure: { ZagEdgeStub.attach($0, connection: "shared") })
		check(run(shared, signInSequence) == [200, 200, 503], "edge stub: third request on one connection gets 503")
		let sharedReport = ZagAppleAuthMachine.httpTrace(shared.httpTrace, stageFor: shared.operation(forRequest:))
		check(sharedReport.map(\.stage) == ["lookup", "srp-init", "srp-complete"] && shared.currentOperation == "srp-complete"
			  && sharedReport[2].metadata["content-type"] == "text/html", "a 503 at request 3 is labelled srp-complete with its HTML content type")
		// The transport itself opens one connection per request.
		ZagEdgeStub.reset()
		let fresh = ZagAppleAuthTransport(allowNetwork: true, maxRequests: 8, allowedMethods: ["GET", "POST", "PUT"],
										  configure: { ZagEdgeStub.attach($0, connection: UUID().uuidString) })
		let full = signInSequence + [("https://gsa.apple.com/auth/verify/phone", "PUT", Data("{}".utf8)),
									 ("https://gsa.apple.com/auth/verify/phone/securitycode", "POST", Data("{}".utf8)),
									 (gsa, "POST", srp("init")), (gsa, "POST", srp("complete")), (gsa, "POST", srp("apptokens"))]
		check(run(fresh, full) == Array(repeating: 200, count: 8) && ZagEdgeStub.connections == 8,
			  "every request, 2FA and apptokens included, gets its own connection and HTTP 200")
		let labels = (1...8).map(fresh.operation(forRequest:))
		check(labels == ["lookup", "srp-init", "srp-complete", "sms-delivery", "code-submission",
						 "reauth-srp-init", "reauth-srp-complete", "apptokens"], "requests after the third are named by operation, not srp-complete")
		check(!labels.joined().contains("redacted"), "operation labels carry no request content")
		check(ZagAppleAuthTransport.operation(url: "https://gsa.apple.com/grandslam/GsService2/validate", method: "GET", body: Data(),
											  hasSecurityCodeHeader: true, afterVerification: true) == "code-submission"
			  && ZagAppleAuthTransport.operation(url: "https://gsa.apple.com/grandslam/MidService/finishMachineProvisioning", method: "POST",
												 body: Data(), hasSecurityCodeHeader: false, afterVerification: false) == "finish-provisioning",
			  "trusted-device code and provisioning requests are named")

		// 7l. The 90005 trusted-device sequence through the transport. apple-auth
		//     keeps the SRP, 2FA and session state in process; the transport's
		//     part is to deliver each request unchanged and return each
		//     response whole, so that is what is checked, stage by stage.
		let trustedSequence: [(String, String, Data, [String: String])] = [
			("\(gsa)/lookup", "GET", Data(), [:]), (gsa, "POST", srp("init"), [:]), (gsa, "POST", srp("complete"), [:]),
			("https://gsa.apple.com/auth/verify/trusteddevice", "GET", Data(), ["X-Apple-Identity-Token": "identity"]),
			("https://gsa.apple.com/grandslam/GsService2/validate", "GET", Data(), ["X-Apple-Identity-Token": "identity", "security-code": "000000"]),
			(gsa, "POST", srp("init"), [:]), (gsa, "POST", srp("complete"), [:]), (gsa, "POST", srp("apptokens"), [:])]
		let presented = ["X-MMe-Client-Info": "<MacBookPro13,3> <Mac OS X;26.6;25F84> <com.apple.AuthKit/1 (com.apple.akd/1.0)>",
						 "User-Agent": "akd/1.0 CFNetwork/811.5.4 Darwin/16.7.0", "X-Apple-I-MD": "otp"]
		func play(failAt: Int?) -> (statuses: [Int], transport: ZagAppleAuthTransport, configs: [URLSessionConfiguration]) {
			ZagGSAScript.reset(failAt: failAt)
			var configs: [URLSessionConfiguration] = []
			let transport = ZagAppleAuthTransport(allowNetwork: true, maxRequests: 8, configure: {
				configs.append($0); ZagGSAScript.attach($0)
			})
			var statuses: [Int] = []
			for (url, method, body, extra) in trustedSequence {
				guard let response = transport.perform(url: url, method: method, headers: presented.merging(extra) { $1 }, body: body) else { break }
				statuses.append(response.0)
				// apple-auth stops at the first non-200; so does this replay.
				if response.0 != 200 { break }
			}
			return (statuses, transport, configs)
		}
		let complete = play(failAt: nil)
		check(complete.statuses == Array(repeating: 200, count: 8) && ZagGSAScript.connections == 8,
			  "trusted-device sign-in: 8 requests, 8 connections, all delivered")
		check((1...8).map(complete.transport.operation(forRequest:)) == ["lookup", "srp-init", "srp-complete", "verification-request",
			  "code-submission", "reauth-srp-init", "reauth-srp-complete", "apptokens"], "the 90005 sequence is labelled as observed")
		let seen = ZagGSAScript.requests
		check(seen.count == 8 && seen.allSatisfy { $0["X-MMe-Client-Info"] == presented["X-MMe-Client-Info"] && $0["User-Agent"] == presented["User-Agent"] },
			  "client-info and User-Agent reach Apple unchanged on every request")
		check(seen.count == 8 && seen[1].keys.sorted() == seen[5].keys.sorted() && seen[2].keys.sorted() == seen[6].keys.sorted(),
			  "re-authentication sends the same header set as the first SRP exchange")
		check(seen.count == 8 && seen[3]["X-Apple-Identity-Token"] != nil && seen[4]["security-code"] != nil && seen[6]["security-code"] == nil,
			  "2FA headers reach their requests and do not leak into re-authentication")
		check(seen.allSatisfy { $0["Cookie"] == nil }, "no cookie is sent, as in Beta 8")
		check(complete.configs.count == 8 && complete.configs.allSatisfy { !$0.httpShouldSetCookies && $0.requestCachePolicy == .reloadIgnoringLocalAndRemoteCacheData
										 && $0.timeoutIntervalForRequest == 30 && !$0.waitsForConnectivity },
			  "each per-request session keeps Beta 8's single-session settings")
		check(complete.transport.httpTrace.allSatisfy { $0.metadata.keys.allSatisfy { !$0.lowercased().contains("cookie") } },
			  "response cookies are not recorded")
		for stage in 1...8 {
			let failed = play(failAt: stage)
			check(failed.statuses.count == stage && failed.statuses.last == 503 && failed.transport.requestCount == stage,
				  "a 503 at request \(stage) is returned once and nothing follows it")
		}
		let failedReauth = play(failAt: 7)
		let failure = ZagAppleAuthMachine.httpTrace(failedReauth.transport.httpTrace, stageFor: failedReauth.transport.operation(forRequest:)).last
		check(failure?.stage == "reauth-srp-complete" && failure?.status == 503 && failure?.metadata["bytes"] == "190"
			  && failure?.metadata["content-type"] == "text/html" && failure?.metadata["transactions"] != nil && failure?.metadata["ms"] != nil
			  && ["+0", "+1", "-1"].contains(failure?.metadata["skew"] ?? ""),
			  "a reauth 503 records its body size, transactions, duration and clock skew: \(failure?.metadata ?? [:])")
		check(ZagAppleAuthTransport.timingFacts(duration: 0.0554, transactions: 1, redirects: 0) == ["ms": "55", "transactions": "1"]
			  && ZagAppleAuthTransport.timingFacts(duration: 0, transactions: 2, redirects: 1)["redirects"] == "1",
			  "duration, transactions and redirects are counted")
		let clock = Date(timeIntervalSince1970: 1_796_724_038)
		check(ZagAppleAuthTransport.responseFacts(bodyLength: 477, serverDate: "Tue, 08 Dec 2026 10:00:45 GMT", now: clock) == ["bytes": "477", "skew": "+7"]
			  && ZagAppleAuthTransport.responseFacts(bodyLength: 0, serverDate: "Tue, 08 Dec 2026 10:00:30 GMT", now: clock)["skew"] == "-8"
			  && ZagAppleAuthTransport.responseFacts(bodyLength: 0, serverDate: "not a date", now: clock) == ["bytes": "0"],
			  "body size and clock skew are recorded, nothing else from the response")

		// 7k. Only a stored state apple-auth cannot load is replaced, by one
		//     fresh provisioning that deletes nothing; only a successful result
		//     is saved (as anisetteHeaders does). A loadable state is never
		//     replaced, whatever the failure.
		let stored = Data("stored-identity".utf8)
		var keychain: Data? = stored
		var attempts: [Data?] = []
		let (failed, _, recovered) = await ZagAppleAuthMachine.provisioningWithRecovery(
			persisted: stored, persistedReadable: false, allowProvisioning: true) { state in
			attempts.append(state)
			// The fresh provisioning meets a 503 at finish-provisioning.
			return (Result<Data, ZagAppleAuthError>.failure(.provisioningFailed(4)), ZagAppleAuthTransport(allowNetwork: false))
		}
		if case .success(let replacement) = failed { keychain = replacement }
		check(recovered && attempts == [nil] && keychain == stored,
			  "unloadable state: one fresh attempt; if it fails the stored item is kept")
		let (replaced, _, _) = await ZagAppleAuthMachine.provisioningWithRecovery(
			persisted: stored, persistedReadable: false, allowProvisioning: true) { state in
			(state == nil ? .success(Data("new-identity".utf8)) : .failure(.provisioningFailed(1)), ZagAppleAuthTransport(allowNetwork: false))
		}
		if case .success(let replacement) = replaced { keychain = replacement }
		check(keychain == Data("new-identity".utf8), "a successful fresh provisioning replaces an unloadable state")
		keychain = stored
		for code in [1, 2, 4, 5, 6] {
			var loadable: [Data?] = []
			let (result, _, again) = await ZagAppleAuthMachine.provisioningWithRecovery(
				persisted: stored, persistedReadable: true, allowProvisioning: true) { state in
				loadable.append(state)
				return (Result<Data, ZagAppleAuthError>.failure(.provisioningFailed(code)), ZagAppleAuthTransport(allowNetwork: false))
			}
			if case .success(let replacement) = result { keychain = replacement }
			check(!again && loadable == [stored] && keychain == stored,
				  "a loadable identity is never replaced after provisioning status \(code) (503, 429, lost connection or unexpected 200)")
		}
		var offlineAttempts = 0
		_ = await ZagAppleAuthMachine.provisioningWithRecovery(persisted: stored, persistedReadable: false, allowProvisioning: false) { _ in
			offlineAttempts += 1
			return (Result<Data, ZagAppleAuthError>.failure(.provisioningFailed(1)), ZagAppleAuthTransport(allowNetwork: false))
		}
		check(offlineAttempts == 1, "no re-provisioning unless provisioning is allowed")
		let machineSource = (try? String(contentsOfFile: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "", encoding: .utf8)) ?? ""
		if let start = machineSource.range(of: "func anisetteHeaders(allowProvisioning: Bool)"),
		   let end = machineSource.range(of: "\n\t}\n", range: start.upperBound..<machineSource.endIndex) {
			check(!machineSource[start.lowerBound..<end.lowerBound].contains("store.delete"), "anisetteHeaders never deletes the stored identity")
		} else {
			check(false, "anisetteHeaders source located")
		}

		// 8. The gated sign-in experiment is inert when the module is unlinked.
		let signInMachine = ZagAppleAuthMachine()
		do { _ = try await signInMachine.signInExperiment(email: "test@example.com", password: "x", allowNetwork: false)
			 check(false, "sign-in errors when module absent") }
		catch let e as ZagAppleAuthError { check(e == .unavailable, "sign-in reports unavailable when unlinked") }
		catch { check(false, "sign-in error type: \(error)") }

		print(failures == 0 ? "ALL PASS" : "\(failures) FAILED")
		exit(failures == 0 ? 0 : 1)
	}
}

/// Answers like gsa.apple.com: 200 with a plist for the first two requests on
/// a connection, then 503 text/html. A connection is identified by a header
/// the test adds to each session's configuration.
final class ZagEdgeStub: URLProtocol {
	private static let lock = NSLock()
	private static var served: [String: Int] = [:]
	static var connections: Int { lock.withLock { served.count } }
	static func reset() { lock.withLock { served = [:] } }
	static func attach(_ configuration: URLSessionConfiguration, connection: String) {
		configuration.protocolClasses = [ZagEdgeStub.self]
		configuration.httpAdditionalHeaders = ["X-Zag-Test-Connection": connection]
	}

	override class func canInit(with request: URLRequest) -> Bool { true }
	override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
	override func startLoading() {
		let connection = request.value(forHTTPHeaderField: "X-Zag-Test-Connection") ?? "missing"
		let n = Self.lock.withLock { Self.served[connection, default: 0] += 1; return Self.served[connection]! }
		let ok = n <= 2 && connection != "missing"
		let response = HTTPURLResponse(url: request.url!, statusCode: ok ? 200 : 503, httpVersion: "HTTP/1.1",
									   headerFields: ["Content-Type": ok ? "text/x-xml-plist" : "text/html", "Connection": "keep-alive"])!
		client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
		client?.urlProtocol(self, didLoad: Data((ok ? "<plist/>" : "<html>503</html>").utf8))
		client?.urlProtocolDidFinishLoading(self)
	}
	override func stopLoading() {}
}

/// A scripted gsa.apple.com for the full sign-in: every request on its own
/// connection gets 200, except request `failAt`, which gets the edge's
/// 190-byte HTML 503. Records the headers each request arrived with.
final class ZagGSAScript: URLProtocol {
	private static let lock = NSLock()
	private static var failAt: Int?
	private static var seen: [[String: String]] = []
	private static var connectionIDs: Set<String> = []
	static var requests: [[String: String]] { lock.withLock { seen } }
	static var connections: Int { lock.withLock { connectionIDs.count } }
	static func reset(failAt: Int?) { lock.withLock { Self.failAt = failAt; seen = []; connectionIDs = [] } }
	static func attach(_ configuration: URLSessionConfiguration) {
		configuration.protocolClasses = [ZagGSAScript.self]
		configuration.httpAdditionalHeaders = ["X-Zag-Test-Connection": UUID().uuidString]
	}

	override class func canInit(with request: URLRequest) -> Bool { true }
	override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
	override func startLoading() {
		var headers = request.allHTTPHeaderFields ?? [:]
		let connection = headers.removeValue(forKey: "X-Zag-Test-Connection") ?? "missing"
		let n = Self.lock.withLock { () -> Int in
			Self.seen.append(headers); Self.connectionIDs.insert(connection); return Self.seen.count
		}
		let ok = n != Self.lock.withLock { Self.failAt }
		let formatter = DateFormatter()
		formatter.locale = Locale(identifier: "en_US_POSIX")
		formatter.timeZone = TimeZone(identifier: "GMT")
		formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
		let body = ok ? Data("<plist/>".utf8) : Data(repeating: 0x20, count: 190)
		let response = HTTPURLResponse(url: request.url!, statusCode: ok ? 200 : 503, httpVersion: "HTTP/1.1",
									   headerFields: ["Content-Type": ok ? "text/x-xml-plist" : "text/html",
													  "Date": formatter.string(from: Date()), "Set-Cookie": "edge=1"])!
		client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
		client?.urlProtocol(self, didLoad: body)
		client?.urlProtocolDidFinishLoading(self)
	}
	override func stopLoading() {}
}
