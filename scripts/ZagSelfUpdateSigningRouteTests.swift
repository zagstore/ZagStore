import Foundation
// Every combination of facts about the running installation, and the
// pipeline (or reason) the self-update must use.
typealias Route = ZagSelfUpdateSigningRoute

var failures = 0
func expect(_ label: String, _ actual: Route, _ expected: Route) {
	if actual == expected { print("PASS \(label)") } else { failures += 1; print("FAIL \(label): \(actual), expected \(expected)") }
}

func decide(personal: Bool = false, owner: Bool = false, connected: Bool = false, paired: Bool = false,
			matching: Bool = false, any: Bool = false) -> Route {
	Route.decide(personalTeam: personal, ownerKnown: owner, ownerConnected: connected, paired: paired,
				 matchingCertificate: matching, anyCertificate: any)
}

// Free Apple ID installation.
expect("free Apple ID, owner signed in and paired -> Apple ID pipeline",
	   decide(personal: true, owner: true, connected: true, paired: true), .appleID)
expect("free Apple ID with certificates imported too -> still Apple ID, never a certificate",
	   decide(personal: true, owner: true, connected: true, paired: true, matching: true, any: true), .appleID)
expect("free Apple ID, original Apple ID not on this device (another one active) -> sign in with it",
	   decide(personal: true, owner: false, connected: false, paired: true, any: true), .unavailable(Route.ownerUnknownReason))
expect("free Apple ID, session expired -> sign in again",
	   decide(personal: true, owner: true, connected: false, paired: true, matching: true, any: true), .unavailable(Route.sessionExpiredReason))
expect("free Apple ID, no pairing -> pairing required",
	   decide(personal: true, owner: true, connected: true, paired: false), .unavailable(Route.pairingRequiredReason))

// Certificate installation (AppTesters and similar): unchanged.
expect("certificate installation, matching certificate imported -> that certificate",
	   decide(matching: true, any: true), .matchingCertificate)
expect("certificate installation, pairing state irrelevant",
	   decide(paired: false, matching: true, any: true), .matchingCertificate)
expect("certificate installation, other certificates -> choose one",
	   decide(any: true), .chooseCertificate)
expect("no certificate and no Apple ID -> meaningful error",
	   decide(), .unavailable(Route.noCertificateReason))

if failures > 0 { print("\(failures) failure(s)"); exit(1) }
print("Self-update signing route: all cases passed")
