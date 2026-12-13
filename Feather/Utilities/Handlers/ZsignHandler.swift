//
//  ZsignHandler.swift
//  Feather
//
//  Created by samara on 17.04.2025.
//

import Foundation
import ZsignSwift
import UIKit

final class ZsignHandler {
	var hadError: Error?
	
	private var _appUrl: URL
	private var _options: Options
	private var _certificate: CertificatePair?
	
	init(
		appUrl: URL,
		options: Options = OptionsManager.shared.options,
		cert: CertificatePair? = nil
	) {
		self._appUrl = appUrl
		self._options = options
		self._certificate = cert
	}
	
	func disinject() async throws {
		guard !_options.disInjectionFiles.isEmpty else {
			return
		}
		
		let bundle = Bundle(url: _appUrl)
		let execPath = _appUrl.appendingPathComponent(bundle?.exec ?? "").relativePath
		
		if !Zsign.removeDylibs(appExecutable: execPath, using: _options.disInjectionFiles) {
			throw SigningFileHandlerError.disinjectFailed
		}
	}
	
	func sign(sha256Only: Bool = false, preserveProfileKeychainGroups: Bool = false) async throws {
		guard let cert = _certificate else {
			throw SigningFileHandlerError.missingCertifcate
		}

		let provisionURL = Storage.shared.getFile(.provision, from: cert)

		var componentEntitlements: [String: Data] = [:]

		if !preserveProfileKeychainGroups,
		   _options.appEntitlementsFile == nil,
		   let provisionURL {
			componentEntitlements = try _resolveComponentEntitlements(
				for: cert
			)

			try _prepareComponentProfiles(
				provisionURL,
				paths: Array(componentEntitlements.keys)
			)
		}

		// Zsign embeds the provisioning profile in the main app, but some
		// applications expect every bundled app extension to contain one too.
		// Reuse the selected profile for each .appex before recursively signing.
		if componentEntitlements.isEmpty, let provisionURL {
			try _embedProvisioningProfileInAppExtensions(provisionURL)
		}

		let generatedEntitlementsURL = componentEntitlements.isEmpty
			? try _generatedEntitlementsURLIfNeeded(for: cert, preserveProfileKeychainGroups: preserveProfileKeychainGroups)
			: nil
		defer {
			if let generatedEntitlementsURL {
				try? FileManager.default.removeItem(at: generatedEntitlementsURL)
			}
		}

		let entitlementsURL = _options.appEntitlementsFile ?? generatedEntitlementsURL
		let succeeded = Zsign.sign(
			appPath: _appUrl.relativePath,
			provisionPath: provisionURL?.path ?? "",
			p12Path: Storage.shared.getFile(.certificate, from: cert)?.path ?? "",
			p12Password: cert.password ?? "",
			entitlementsPath: entitlementsURL?.path ?? "",
			removeProvision: !_options.removeProvisioning,
			sha256Only: sha256Only,
			componentEntitlements: componentEntitlements,
			completion: { _, error in
				self.hadError = error
			}
		)

		if !succeeded && hadError == nil {
			hadError = NSError(
				domain: "ZagStore.Zsign",
				code: 1,
				userInfo: [NSLocalizedDescriptionKey: "Zsign failed without returning an error."]
			)
		}
	}
	


	private func _resolveComponentEntitlements(
		for cert: CertificatePair
	) throws -> [String: Data] {

		func failure(_ message: String) -> NSError {
			NSError(
				domain: "ZagStore.ComponentEntitlements",
				code: 1,
				userInfo: [NSLocalizedDescriptionKey: message]
			)
		}

		guard let profile = Storage.shared.getProvisionFileDecoded(for: cert),
			  let values = profile.Entitlements,
			  let team = profile.TeamIdentifier.first
		else {
			throw failure("Cannot read certificate provisioning entitlements.")
		}

		let granted = values.mapValues { $0.value }
		let root = _appUrl.standardizedFileURL

		var components: [String: URL] = ["/": root]
		var enumerationError: Error?

		guard let enumerator = FileManager.default.enumerator(
			at: root,
			includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
			options: [],
			errorHandler: { _, error in
				enumerationError = error
				return false
			}
		) else {
			throw failure("Cannot enumerate application components.")
		}

		for case let url as URL in enumerator {
			let properties = try url.resourceValues(
				forKeys: [.isDirectoryKey, .isSymbolicLinkKey]
			)

			if properties.isSymbolicLink == true {
				enumerator.skipDescendants()
				continue
			}

			guard properties.isDirectory == true,
				  ["app", "appex"].contains(url.pathExtension)
			else { continue }

			let path = url.standardizedFileURL.path
			let prefix = root.path + "/"

			guard path.hasPrefix(prefix) else {
				throw failure("Invalid application component path.")
			}

			components[String(path.dropFirst(prefix.count))] = url
		}

		if let enumerationError {
			throw enumerationError
		}

		var result: [String: Data] = [:]

		for (path, url) in components {
			guard let info = NSDictionary(
				contentsOf: url.appendingPathComponent("Info.plist")
			),
				  let identifier = info["CFBundleIdentifier"] as? String,
				  let executable = info["CFBundleExecutable"] as? String,
				  !executable.isEmpty,
				  !executable.contains("/"),
				  executable != ".",
				  executable != ".."
			else {
				throw failure("Invalid component metadata: \(path)")
			}

			let binary = url.appendingPathComponent(executable)

			let requested: [String: Any]
			do {
				requested = try ZagMachOSignatureInspector.preSigningEntitlements(at: binary)
			} catch let error as ZagMachOSignatureInspector.InputInspectionError {
				throw failure("Cannot inspect component entitlements: \(path) — \(error.rawValue)")
			} catch {
				throw failure("Cannot read component executable: \(path)")
			}

			let resolved: ZagCertificateEntitlementPolicy.Result
			do {
				resolved = try ZagCertificateEntitlementPolicy.resolve(
					requested: requested,
					profile: granted,
					team: team,
					bundleIdentifier: identifier
				)
			} catch let error as ZagCertificateEntitlementPolicy.Failure {
                // Diagnostics must distinguish the main bundle from an extension
                // even when bundle identifiers are redacted by the reporting UI.
                let kind = path == "/" ? "main app" : (url.pathExtension == "appex" ? "app extension" : "nested app")
                throw failure("Selected provisioning profile cannot authorise the \(kind): \(error.rawValue). No signing performed.")
            } catch {
                throw failure("Cannot resolve component provisioning entitlements.")
            }

			result[path] = try PropertyListSerialization.data(
				fromPropertyList: resolved.entitlements,
				format: .xml,
				options: 0
			)
		}

		return result
	}

	private func _prepareComponentProfiles(
		_ profile: URL,
		paths: [String]
	) throws {
		let manager = FileManager.default

		for path in paths where path != "/" {
			let destination = _appUrl
				.appendingPathComponent(path)
				.appendingPathComponent("embedded.mobileprovision")

			if manager.fileExists(atPath: destination.path) {
				try manager.removeItem(at: destination)
			}

			if !_options.removeProvisioning {
				try manager.copyItem(at: profile, to: destination)
			}
		}
	}

	private func _generatedEntitlementsURLIfNeeded(for cert: CertificatePair, preserveProfileKeychainGroups: Bool) throws -> URL? {
		guard _options.appEntitlementsFile == nil,
			let profile = Storage.shared.getProvisionFileDecoded(for: cert),
			let profileEntitlements = profile.Entitlements,
			let teamID = profile.TeamIdentifier.first,
			let bundleIdentifier = Bundle(url: _appUrl)?.bundleIdentifier
		else {
			return nil
		}

		var entitlements = profileEntitlements.mapValues { $0.value }
		let wildcardGroup = "\(teamID).*"
		let appKeychainGroup = "\(teamID).\(bundleIdentifier)"

		// Preserve the profile's original keychain groups when signing
		// Zag Store itself. Ordinary application signing is unchanged.
		if !preserveProfileKeychainGroups,
			let groups = entitlements["keychain-access-groups"] as? [String],
			groups.contains(wildcardGroup) {
			entitlements["keychain-access-groups"] = groups.map {
				$0 == wildcardGroup ? appKeychainGroup : $0
			}
		}

		guard PropertyListSerialization.propertyList(
			entitlements,
			isValidFor: .xml
		) else {
			return nil
		}

		let data = try PropertyListSerialization.data(
			fromPropertyList: entitlements,
			format: .xml,
			options: 0
		)
		let url = FileManager.default.temporaryDirectory
			.appendingPathComponent("zag-entitlements-\(UUID().uuidString).plist")
		try data.write(to: url, options: .atomic)
		return url
	}

	private func _embedProvisioningProfileInAppExtensions(_ provisionURL: URL) throws {
		guard let enumerator = FileManager.default.enumerator(
			at: _appUrl,
			includingPropertiesForKeys: nil,
			options: [.skipsHiddenFiles]
		) else {
			return
		}

		for case let bundleURL as URL in enumerator
		where bundleURL.pathExtension == "appex" {
			let destinationURL = bundleURL.appendingPathComponent(
				"embedded.mobileprovision"
			)

			try? FileManager.default.removeItem(at: destinationURL)
			try FileManager.default.copyItem(
				at: provisionURL,
				to: destinationURL
			)

			// App extensions cannot contain nested app extensions.
			enumerator.skipDescendants()
		}
	}

	func adhocSign() async throws {
		let _ = Zsign.sign(
			appPath: _appUrl.relativePath,
			entitlementsPath: _options.appEntitlementsFile?.path ?? "",
			adhoc: true,
			removeProvision: !_options.removeProvisioning,
			completion: { _, error in
				self.hadError = error
			}
		)
	}
}
