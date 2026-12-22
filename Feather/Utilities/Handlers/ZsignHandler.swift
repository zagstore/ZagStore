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
        try prepareSingleProfileStore(provisionURL: provisionURL)

		// Zsign embeds the provisioning profile in the main app, but some
		// applications expect every bundled app extension to contain one too.
		// Reuse the selected profile for each .appex before recursively signing.
		if let provisionURL {
			try _embedProvisioningProfileInAppExtensions(provisionURL)
		}

		let generatedEntitlementsURL = try _generatedEntitlementsURLIfNeeded(for: cert, preserveProfileKeychainGroups: preserveProfileKeychainGroups)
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
	

    // The legacy signer has one selected profile; it cannot independently
    // provision LiveProcess. Use the ordinary Store configuration instead.
    private func prepareSingleProfileStore(provisionURL: URL?) throws {
        guard ZagSingleProfileStoreCompatibility.isStore(_appUrl) else { return }
        // Never collapse a signed main-profile-compatible Store into the
        // ordinary variant. The per-component imported signer is not yet
        // enabled for this lane.
        if Bundle(url: _appUrl)?.infoDictionary?["ZagMainProfileReuse"] as? Bool == true {
            throw NSError(domain: "ZagStore.Signing", code: 71, userInfo: [NSLocalizedDescriptionKey:
                "This Store update needs separate component entitlements. The existing installation was not changed."])
        }
        guard let provisionURL,
              let verified = ZagMobileProvision.parseAppleVerified(try Data(contentsOf: provisionURL)),
              verified.expiresAt > Date() else {
            throw NSError(domain: "ZagStore.Signing", code: 69, userInfo: [NSLocalizedDescriptionKey: "The selected Store provisioning profile could not be verified."])
        }
        try ZagSingleProfileStoreCompatibility.prepare(
            app: _appUrl, profileID: verified.applicationIdentifier,
            runningIdentifier: Bundle.main.bundleIdentifier,
            runningHasRuntime: Bundle.main.builtInPlugInsURL.map {
                FileManager.default.fileExists(atPath: $0.appendingPathComponent("LiveProcess.appex").path)
            } == true)
    }

	private func _generatedEntitlementsURLIfNeeded(for cert: CertificatePair, preserveProfileKeychainGroups: Bool) throws -> URL? {
		guard _options.appEntitlementsFile == nil,
			let profile = Storage.shared.getProvisionFileDecoded(for: cert),
			let profileEntitlements = profile.Entitlements,
			let teamID = profile.TeamIdentifier.first,
			let bundleIdentifier = NSDictionary(contentsOf: _appUrl.appendingPathComponent("Info.plist"))?["CFBundleIdentifier"] as? String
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

/// Policy used only on a private staged Store copy. Plain third-party apps
/// and the strict per-component Apple ID signing path are left unchanged.
enum ZagSingleProfileStoreCompatibility {
    static func isStore(_ app: URL) -> Bool {
        guard let info = NSDictionary(contentsOf: app.appendingPathComponent("Info.plist")) else { return false }
        return info["CFBundleExecutable"] as? String == "Feather" &&
            info["ZagRuntimeAppGroup"] != nil &&
            info["ZagAutomaticSigningSetup"] as? Bool == true &&
            info["ZagDesktopAccountBootstrap"] as? Bool == true
    }

    static func prepare(app: URL, profileID: String, runningIdentifier: String?, runningHasRuntime: Bool) throws {
        let infoURL = app.appendingPathComponent("Info.plist")
        guard let info = NSMutableDictionary(contentsOf: infoURL),
              info["CFBundleExecutable"] as? String == "Feather",
              info["ZagRuntimeAppGroup"] != nil,
              info["ZagAutomaticSigningSetup"] as? Bool == true,
              info["ZagDesktopAccountBootstrap"] as? Bool == true,
              let oldID = info["CFBundleIdentifier"] as? String else { return }

        guard let dot = profileID.firstIndex(of: ".") else {
            throw NSError(domain: "ZagStore.Signing", code: 69, userInfo: [NSLocalizedDescriptionKey: "The selected profile has no application identifier."])
        }
        let target = String(profileID[profileID.index(after: dot)...])
        let effectiveID = target.contains("*") ? oldID : target
        guard ZagBundleIdentifierMapping.isValid(effectiveID),
              ZagEntitlementCompatibility.matches(String(profileID[...dot]) + effectiveID, profileID) else {
            throw NSError(domain: "ZagStore.Signing", code: 69, userInfo: [NSLocalizedDescriptionKey: "The selected profile does not cover a valid Store identifier."])
        }
        let runtime = app.appendingPathComponent("PlugIns/LiveProcess.appex")
        let fm = FileManager.default
        let replacingRunningStore = oldID == runningIdentifier || effectiveID == runningIdentifier
        if (oldID == runningIdentifier && oldID != effectiveID) ||
            (replacingRunningStore && runningHasRuntime) {
            throw NSError(domain: "ZagStore.Signing", code: 69, userInfo: [NSLocalizedDescriptionKey: "This update would change the installed Store identity or remove its working Containers runtime. The existing installation was preserved."])
        }
        if fm.fileExists(atPath: runtime.path) {
            let properties = try runtime.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard properties.isDirectory == true, properties.isSymbolicLink != true,
                  let extensionInfo = NSDictionary(contentsOf: runtime.appendingPathComponent("Info.plist")),
                  extensionInfo["CFBundleIdentifier"] as? String == oldID + ".LiveProcess",
                  extensionInfo["CFBundleExecutable"] as? String == "LiveProcess" else {
                throw NSError(domain: "ZagStore.Signing", code: 69, userInfo: [NSLocalizedDescriptionKey: "The embedded runtime bundle is malformed."])
            }
        }
        // A single explicit profile cannot authorize other extensions. Do
        // not remove or rewrite them implicitly.
        let plugins = app.appendingPathComponent("PlugIns")
        let extensions = app.appendingPathComponent("Extensions")
        for folder in [plugins, extensions] {
            if (try? fm.contentsOfDirectory(atPath: folder.path))?.contains(where: { $0.hasSuffix(".appex") && !(folder == plugins && $0 == "LiveProcess.appex") }) == true {
                throw NSError(domain: "ZagStore.Signing", code: 69, userInfo: [NSLocalizedDescriptionKey: "Another extension requires its own compatible provisioning profile."])
            }
        }
        if fm.fileExists(atPath: runtime.path) { try fm.removeItem(at: runtime) }
        guard oldID != effectiveID else { return }
        info["CFBundleIdentifier"] = effectiveID
        if var types = info["CFBundleURLTypes"] as? [[String: Any]] {
            for index in types.indices {
                if let schemes = types[index]["CFBundleURLSchemes"] as? [String] {
                    types[index]["CFBundleURLSchemes"] = schemes.map {
                        $0 == "zagstore-" + oldID || $0 == "zagstore-app.zagstore.ios" ? "zagstore-" + effectiveID : $0
                    }
                }
            }
            info["CFBundleURLTypes"] = types
        }
        if let tasks = info["BGTaskSchedulerPermittedIdentifiers"] as? [String] {
            info["BGTaskSchedulerPermittedIdentifiers"] = tasks.map {
                $0.hasPrefix(oldID + ".") ? effectiveID + $0.dropFirst(oldID.count) : $0
            }
        }
        try info.write(to: infoURL)
    }

}
