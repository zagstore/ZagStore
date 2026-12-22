//
//  ZagContainerHandoff.swift
//  Zag Store — Zag Containers (experimental)
//
//  Direct handoff to the Zag Containers host, without the share sheet.
//
//  Identity: Zag Store opens zagcontainers://hello?reply=zagstore-<bundle id>
//  and the host answers on that scheme (containers-host) with its bundle identifier, team,
//  the SHA-1 of each certificate its profile allows and the profile's expiry.
//  All of it is public (it is in the host's embedded profile). Zag Store uses
//  it to check, before preparing a guest, that the selected certificate can
//  sign code the host will load.
//
//  Transfer: Zag Store listens on 127.0.0.1 only, on a random port, and
//  serves the prepared package once to the first client that presents a
//  one-time random token. It opens zagcontainers://install with the port,
//  token, size and SHA-256; the host fetches, verifies and asks the user to
//  confirm. Only the prepared package is served: never a certificate, key,
//  profile, password or session.
//

import CryptoKit
import Foundation
#if canImport(LiveContainerSwiftUI)
import LiveContainerSwiftUI
#endif
import Network
import CryptoKit
import Security
import UIKit

@MainActor
enum ZagContainerHandoff {
    static let containersPreferenceKey = "ZagStore.containersEnabled"
    static var declaresContainers: Bool {
        hasEmbeddedRuntime || Bundle.main.infoDictionary?["ZagRuntimeAppGroup"] != nil ||
            Bundle.main.bundleIdentifier?.hasPrefix("app.zagstore.ios") == true
    }

    // Installed code is immutable while this process runs; cache the read-only
    // signature check. Neither selected certificate nor Apple ID affects it.
    static let supportsContainers: Bool = {
#if canImport(LiveContainerSwiftUI)
        hasEmbeddedRuntime && ZagRuntimeSharedStorage.supportsDevelopmentContainers()
#else
        false
#endif
    }()

    static func containerActionsEnabled(preference: Bool) -> Bool {
        // Legacy non-integrated host builds retain their original path.
        !declaresContainers || (supportsContainers && preference)
    }
    static var containersPreference: Bool {
        let defaults = UserDefaults.standard
        return defaults.object(forKey: containersPreferenceKey) == nil ||
            defaults.bool(forKey: containersPreferenceKey)
    }
    static var unavailableReason: String {
        if declaresContainers && !hasEmbeddedRuntime {
            return ZagAppLanguage.localized("This installation doesn't include Containers. Ordinary app signing remains available.")
        }
        if declaresContainers && !supportsContainers {
            return ZagAppLanguage.localized("Containers are unavailable with this signing configuration. Ordinary app signing remains available.")
        }
        return ZagAppLanguage.localized("Containers are turned off in Settings.")
    }

	static let hostScheme = "zagcontainers"
	/// Routing hint only. Multiple installations may claim this scheme.
	static let replyScheme: String = {
		let types = Bundle.main.infoDictionary?["CFBundleURLTypes"] as? [[String: Any]] ?? []
		return types.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }.first { $0.hasPrefix("zagstore-") }?.lowercased() ?? "zagstore"
	}()
	static let identityKey = "ZagContainers.hostIdentity"

	struct HostIdentity: Codable, Equatable {
		let bundleIdentifier: String
		let teamIdentifier: String
		let certificates: [String]
		let expires: Date?
		let version: String
		let received: Date
	}

	// MARK: Host presence and identity

	static var isHostInstalled: Bool {
		URL(string: hostScheme + "://").map { UIApplication.shared.canOpenURL($0) } ?? false
	}

	/// A LiveProcess extension embedded in this application means Containers
	/// runs in the same installed app slot; no external-host transfer is needed.
	static var hasEmbeddedRuntime: Bool {
		guard let plugins = Bundle.main.builtInPlugInsURL else { return false }
		return Bundle(url: plugins.appendingPathComponent("LiveProcess.appex")) != nil
	}

	static func embeddedRuntimeIdentity() -> HostIdentity? {
		guard hasEmbeddedRuntime, let plugins = Bundle.main.builtInPlugInsURL,
			  let runtime = Bundle(url: plugins.appendingPathComponent("LiveProcess.appex")),
			  let profileData = try? Data(contentsOf: runtime.bundleURL.appendingPathComponent("embedded.mobileprovision")),
			  let start = profileData.range(of: Data("<?xml".utf8)),
			  let end = profileData.range(of: Data("</plist>".utf8), in: start.lowerBound..<profileData.endIndex),
			  let profile = try? PropertyListSerialization.propertyList(from: profileData[start.lowerBound..<end.upperBound], format: nil) as? [String: Any],
			  let team = (profile["TeamIdentifier"] as? [String])?.first,
			  let certificates = profile["DeveloperCertificates"] as? [Data], !certificates.isEmpty else { return nil }
		let fingerprints = certificates.map { Insecure.SHA1.hash(data: $0).map { String(format: "%02x", $0) }.joined() }
		return HostIdentity(bundleIdentifier: runtime.bundleIdentifier ?? "", teamIdentifier: team,
							certificates: fingerprints, expires: profile["ExpirationDate"] as? Date,
							version: "embedded", received: Date())
	}

	static var knownHost: HostIdentity? {
		get { UserDefaults.standard.data(forKey: identityKey).flatMap { try? JSONDecoder().decode(HostIdentity.self, from: $0) } }
		set { UserDefaults.standard.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: identityKey) }
	}

	private static var waiting: CheckedContinuation<HostIdentity?, Never>?

	private static var hello: ZagReply?
	private static var installation: ZagReply?

	static func receive(_ url: URL) -> Bool {
		guard url.scheme?.lowercased() == replyScheme, url.host?.lowercased() == "containers-host" else { return false }
		if let fields = ZagReply.consume(url, pending: &installation) {
			let message: String
			switch fields["result"] {
			case "installed": message = "The guest was installed."
			case "failed": message = "The host could not install the guest."
			case "cancelled": message = "Installation cancelled."
			default: return true
			}
			UIAlertController.showAlertWithOk(title: "Zag Containers", message: message, isCancel: true)
			return true
		}
		guard waiting != nil, let fields = ZagReply.consume(url, pending: &hello) else { return true }
		defer { waiting = nil }
		func value(_ name: String) -> String { fields[name] ?? "" }
		let bundle = value("bundle"), team = value("team")
		let certificates = value("certs").split(separator: ",").map { String($0).lowercased() }
			.filter { $0.count == 40 && $0.allSatisfy(\.isHexDigit) }
		let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-.")
		guard !bundle.isEmpty, bundle.count <= 255, bundle.unicodeScalars.allSatisfy(allowed.contains),
			  team.count == 10, team.allSatisfy({ $0.isLetter || $0.isNumber }), !certificates.isEmpty,
			  value("format") == "2" else { waiting?.resume(returning: nil); return true }
		let identity = HostIdentity(bundleIdentifier: bundle, teamIdentifier: team, certificates: certificates,
									expires: ISO8601DateFormatter().date(from: value("expires")),
									version: String(value("version").prefix(32)), received: Date())
		knownHost = identity
		waiting?.resume(returning: identity)
		return true
	}

	/// Asks the host for its identity: a quick switch to the host and back.
	static func requestIdentity() async -> HostIdentity? {
		let challenge = ZagReply(scheme: replyScheme, subject: "hello", lifetime: 30)
		var link = URLComponents()
		link.scheme = hostScheme
		link.host = "hello"
		link.queryItems = challenge.request
		guard waiting == nil, let url = link.url else { return nil }
		return await withCheckedContinuation { continuation in
			hello = challenge
			waiting = continuation
			UIApplication.shared.open(url) { opened in
				if !opened { Task { @MainActor in expire(challenge.id) } }
			}
			Task { @MainActor in
				try? await Task.sleep(nanoseconds: 30_000_000_000)
				expire(challenge.id)
			}
		}
	}

	private static func expire(_ id: String) {
		guard hello?.id == id else { return }
		hello = nil
		waiting?.resume(returning: nil)
		waiting = nil
	}

	/// SHA-1 of the signing certificate in a PKCS#12 file, as the host lists it.
	nonisolated static func certificateFingerprint(p12: URL, password: String) -> String? {
		guard let data = try? Data(contentsOf: p12) else { return nil }
		var items: CFArray?
		guard SecPKCS12Import(data as CFData, [kSecImportExportPassphrase as String: password] as CFDictionary, &items) == errSecSuccess,
			  let first = (items as? [[String: Any]])?.first, let value = first[kSecImportItemIdentity as String] else { return nil }
		var certificate: SecCertificate?
		guard SecIdentityCopyCertificate(value as! SecIdentity, &certificate) == errSecSuccess, let certificate else { return nil }
		return Insecure.SHA1.hash(data: SecCertificateCopyData(certificate) as Data).map { String(format: "%02x", $0) }.joined()
	}

	// MARK: Transfer

	/// Serves `package` once and opens the host to fetch it. `done` runs when
	/// the transfer finished, failed or timed out.
	static func send(_ package: URL, name: String, done: @escaping @Sendable () -> Void) throws {
		let size = try FileManager.default.attributesOfItem(atPath: package.path)[.size] as? NSNumber
		let digest = try ZagContainerGuestPackage.hash(package).1
		let server = try ZagPackageServer(package: package, done: done)
		server.start { port in
			var link = URLComponents()
			link.scheme = hostScheme
			link.host = "install"
			let challenge = ZagReply(scheme: replyScheme, subject: "install/" + digest, lifetime: 600)
			installation = challenge
			Task { @MainActor in
				try? await Task.sleep(nanoseconds: 600_000_000_000)
				if installation?.id == challenge.id { installation = nil }
			}
			link.queryItems = challenge.request + [
				URLQueryItem(name: "port", value: String(port)),
				URLQueryItem(name: "token", value: server.token),
				URLQueryItem(name: "size", value: size?.stringValue ?? "0"),
				URLQueryItem(name: "sha256", value: digest),
				URLQueryItem(name: "name", value: name),
			]
			if let url = link.url { UIApplication.shared.open(url) }
		}
	}
}

/// Serves one file on 127.0.0.1 to the first client presenting the token.
final class ZagPackageServer: @unchecked Sendable {
	let token: String
	private let package: URL
	private let listener: NWListener
	private let queue = DispatchQueue(label: "app.zagstore.containers.handoff")
	private var finished = false
	private var claimed = false
	private var attempts = 0
	private var background: UIBackgroundTaskIdentifier = .invalid
	private let done: @Sendable () -> Void
	private static var retained: [ObjectIdentifier: ZagPackageServer] = [:]

	init(package: URL, done: @escaping @Sendable () -> Void) throws {
		var bytes = [UInt8](repeating: 0, count: 32)
		guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { throw CocoaError(.featureUnsupported) }
		token = bytes.map { String(format: "%02x", $0) }.joined()
		self.package = package
		self.done = done
		let parameters = NWParameters.tcp
		parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
		parameters.acceptLocalOnly = true
		listener = try NWListener(using: parameters)
	}

	@MainActor
	func start(ready: @escaping @MainActor (UInt16) -> Void) {
		Self.retain(self)
		background = UIApplication.shared.beginBackgroundTask(withName: "Zag Containers transfer") { [weak self] in self?.finish() }
		listener.stateUpdateHandler = { [weak self] state in
			guard let self else { return }
			switch state {
			case .ready:
				if let port = self.listener.port?.rawValue { Task { @MainActor in ready(port) } }
			case .failed, .cancelled: self.finish()
			default: break
			}
		}
		listener.newConnectionHandler = { [weak self] connection in self?.serve(connection) }
		listener.start(queue: queue)
		queue.asyncAfter(deadline: .now() + 600) { [weak self] in self?.finish() }
	}

	private func serve(_ connection: NWConnection) {
		guard !finished, !claimed else { connection.cancel(); return }
		attempts += 1
		if attempts > 5 { connection.cancel(); return }
		connection.start(queue: queue)
		let expected = Data("ZAGXFER1 \(token)\n".utf8)
		connection.receive(minimumIncompleteLength: expected.count, maximumLength: expected.count) { [weak self] data, _, _, _ in
			guard let self, !self.finished, !self.claimed else { connection.cancel(); return }
			guard let data, data.count == expected.count, zip(data, expected).reduce(0, { $0 | ($1.0 ^ $1.1) }) == 0 else {
				connection.cancel(); return
			}
			self.claimed = true
			self.listener.newConnectionHandler = nil
			self.stream(to: connection)
		}
	}

	private func stream(to connection: NWConnection) {
		guard let input = try? FileHandle(forReadingFrom: package) else { connection.cancel(); finish(); return }
		func next() {
			guard let chunk = try? input.read(upToCount: 1 << 20), !chunk.isEmpty else {
				try? input.close()
				connection.send(content: nil, isComplete: true, completion: .contentProcessed { _ in
					connection.cancel(); self.finish()
				})
				return
			}
			connection.send(content: chunk, completion: .contentProcessed { error in
				if error != nil { try? input.close(); connection.cancel(); self.finish() } else { next() }
			})
		}
		next()
	}

	private func finish() {
		queue.async {
			guard !self.finished else { return }
			self.finished = true
			self.listener.cancel()
			self.done()
			Task { @MainActor in
				if self.background != .invalid { UIApplication.shared.endBackgroundTask(self.background) }
				Self.release(self)
			}
		}
	}

	@MainActor private static func retain(_ server: ZagPackageServer) { retained[ObjectIdentifier(server)] = server }
	@MainActor private static func release(_ server: ZagPackageServer) { retained[ObjectIdentifier(server)] = nil }
}
