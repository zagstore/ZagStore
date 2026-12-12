import Foundation

@main
struct ZagInstallationIdentityTests {
	typealias Identity = ZagMainInstallationIdentity
	static func rejects(_ expected: Identity.Failure, _ action: () throws -> Identity) {
		do { _ = try action(); fatalError("Accepted invalid evidence") }
		catch { precondition(error as? Identity.Failure == expected, "Unexpected verification stage: \(error)") }
	}

	static func main() throws {
		let work = URL(fileURLWithPath: CommandLine.arguments[1])
		let signer = try Data(contentsOf: work.appendingPathComponent("leaf.der"))
		let certificate = ZagCertificateInspection(der: signer)!
		let team = "TESTTEAM01"
		let id = "app.zagstore.ios"
		let signed: [String: ZagEntitlementValue] = ["application-identifier": .string(team + "." + id),
			"com.apple.developer.team-identifier": .string(team)]
		let expiry = Date().addingTimeInterval(86400)
		func match(_ certs: [Data], _ date: Date, signed values: [String: ZagEntitlementValue] = signed,
				   bundle: String = id) throws -> Identity {
			let profile = ZagProfileContents(teamIdentifier: team, developerCertificates: certs, provisionedDevices: [],
				expiresAt: date, applicationIdentifier: team + "." + id, entitlements: signed)
			return try Identity.match(identifier: bundle, signer: signer, certificate: certificate, profile: profile, signed: values)
		}
		let valid = try match([signer], expiry)
		precondition(valid.expiration == expiry && valid.distribution)
		let expired = try match([signer], .distantPast)
		precondition(expired.expiration == .distantPast)
		rejects(.certificate) { try match([Data([0])], expiry) }
		rejects(.application) { try match([signer], expiry, bundle: "com.cwd43.gu29") }
		rejects(.team) { try match([signer], expiry, signed: [:]) }
		rejects(.entitlements) { try match([signer], expiry, signed: signed.merging(["ungranted": .bool(true)]) { _, new in new }) }
		print("PASS: valid, expired, signer, team, application and entitlement cases")

		var popups = ZagBadgePresentations()
		for order in [["avatar", "vpn"], ["vpn", "avatar"]] {
			popups.set("avatar", presented: true)
			popups.set("vpn", presented: true)
			popups.set(order[0], presented: false)
			popups.set(order[0], presented: false)
			precondition(popups.isPresented)
			popups.set(order[1], presented: false)
			precondition(!popups.isPresented)
		}
		print("PASS: overlapping popup presentations and duplicate dismissal")

		if CommandLine.arguments.count > 2 {
			let root = URL(fileURLWithPath: CommandLine.arguments[2])
			let info = try PropertyListSerialization.propertyList(from: Data(contentsOf: root.appendingPathComponent("Info.plist")),
				format: nil) as! [String: Any]
			let executable = root.appendingPathComponent(info["CFBundleExecutable"] as! String)
			func inspect(_ profile: URL) throws -> Identity {
				try Identity.inspect(executable: executable, identifier: info["CFBundleIdentifier"] as? String, profileURL: profile)
			}
			let actual = try inspect(root.appendingPathComponent("embedded.mobileprovision"))
			precondition(actual.distribution)
			print("PASS: signed main executable and authentic distribution profile, expiry \(actual.expiration)")
			let missing = work.appendingPathComponent("absent")
			rejects(.missingProfile) { try inspect(missing) }
			try Data([1, 2, 3]).write(to: missing)
			rejects(.cms(.notSignedData)) { try inspect(missing) }
			print("PASS: missing and malformed embedded profiles")
		}
	}
}
