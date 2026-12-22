//
//  ZagContainerInstallAction.swift
//  Zag Store — Zag Containers (experimental)
//
//  "Install in Container": prepares an imported app as a guest on this device
//  and hands the package to the Zag Containers host. Signing happens here,
//  with the selected certificate; the host receives only the signed guest and
//  its manifest, never the certificate, key, profile or any session.
//
//  Before preparing, the selected certificate is checked against the host's
//  public identity (ZagContainerHandoff): iOS only lets the host load code
//  signed by a certificate its own profile includes.
//

import UIKit
import ZsignSwift
#if canImport(LiveContainerSwiftUI)
import LiveContainerSwiftUI
#endif

@MainActor
enum ZagContainerInstallAction {
	static let hostIdentifierOverrideKey = "ZagContainers.hostBundleIdentifier"

	nonisolated private static func text(_ key: String, _ english: String) -> String {
		ZagAppLanguage.localized("ZagContainers." + key, fallback: english)
	}

	/// The container host's bundle identifier for a host that cannot answer a
	/// hello: the app ID of the certificate's profile, unless one was set.
	static func hostIdentifier(for profile: Certificate) -> String? {
		if let override = UserDefaults.standard.string(forKey: hostIdentifierOverrideKey), !override.isEmpty { return override }
		guard let appID = profile.Entitlements?["application-identifier"]?.value as? String,
			  let team = profile.TeamIdentifier.first, appID.hasPrefix(team + ".") else { return nil }
		let id = String(appID.dropFirst(team.count + 1))
		return id.isEmpty || id.contains("*") ? nil : id
	}

	static func start(_ app: AppInfoPresentable, appleID: Bool = false) {
        guard ZagContainerHandoff.containerActionsEnabled(preference: ZagContainerHandoff.containersPreference) else {
            fail(ZagContainerHandoff.unavailableReason)
            return
        }
        if Bundle.main.infoDictionary?["ZagRuntimeAppGroup"] != nil,
           !ZagContainerHandoff.hasEmbeddedRuntime {
            fail("Containers is unavailable for this signing configuration. You can still sign and install apps normally.")
            return
        }
        Task {
            var useNativeIdentity = appleID
#if canImport(ZagAppleAuth) && ZAG_ZSIGN_STRICT
            if !appleID && ZagContainerHandoff.hasEmbeddedRuntime {
                await ZagRunningInstallation.shared.inspect()
                let method = ZagRunningInstallation.shared.method
                useNativeIdentity = method != .imported && method != .certificate
            }
#endif
            await begin(app, appleID: useNativeIdentity)
        }
	}

	private static func fail(_ message: String) {
		UIAlertController.showAlertWithOk(title: text("failedTitle", "Couldn’t Install in Container"), message: message, isCancel: true)
	}

	private static func fail(_ error: ZagContainerRuntimeValidationError) {
#if canImport(LiveContainerSwiftUI)
        if error.failedChecks == ["host.credentials.main_profile_ready"] {
            let preview = ZagRuntimeSharedStorage.mainProfileMigrationPreview()
            let detail = preview["detail"] as? String ?? "Credential inventory unavailable."
            let alert = UIAlertController(title: "Protect Existing Credentials",
                message: error.localizedDescription + "\n\n" + detail,
                preferredStyle: .alert)
            if preview["plan"] != nil {
                alert.message = detail + "\n\nThis one-time move keeps your existing credentials and certificate. Older Store builds may no longer access them. Containers remains locked until the move is verified. Approve only if you trust the previous installation and have not run untrusted code with the shared App ID. Nothing changes unless you approve."
                alert.addAction(UIAlertAction(title: "Move Recognised Items", style: .default) { _ in
                    let result = ZagRuntimeSharedStorage.authorizeMainProfileMigration(preview)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                        UIAlertController.showAlertWithOk(title: "Credential Migration", message: result, isCancel: true)
                    }
                })
            }
            alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
            UIApplication.topViewController()?.present(alert, animated: true)
            return
        }
#endif
		let alert = UIAlertController(title: text("failedTitle", "Couldn’t Install in Container"),
			message: error.localizedDescription + "\n\nCheck: " + error.firstFailure,
			preferredStyle: .alert)
		#if canImport(ZagAppleAuth) && ZAG_ZSIGN_STRICT
		// Only the local-identity ownership checks failed: offer the one repair
		// that establishes this install's own key. Any other failure stays fatal.
		if ZagContainerHandoff.hasEmbeddedRuntime, ZagRunningIdentityEnrollment.isRepairable(error) {
			alert.message = "This install was signed by another Zag Store, so it does not yet hold its own signing key. Set up Apple ID signing for this install once; Zag Store then updates itself and Install in Container can sign guests."
			alert.addAction(UIAlertAction(title: text("setUpSigning", "Set Up Signing for This Install"), style: .default) { _ in
				Task { @MainActor in await ZagRunningIdentityEnrollment.present() }
			})
		}
		#endif
		alert.addAction(UIAlertAction(title: text("copyDiagnostic", "Copy Diagnostic"), style: .default) { _ in
			UIPasteboard.general.string = error.report
		})
		alert.addAction(UIAlertAction(title: text("ok", "OK"), style: .cancel))
		UIApplication.topViewController()?.present(alert, animated: true)
	}

	/// Checks the selected certificate against the installed host before any
	/// preparation. Returns the host's bundle identifier and whether the
	/// direct handoff is available, or nil after showing what to do.
	private static func preflight(certificate: CertificatePair, p12: URL, password: String, profile: Certificate) async -> (host: String, direct: Bool)? {
		if ZagContainerHandoff.hasEmbeddedRuntime {
#if canImport(ZagAppleAuth) && ZAG_ZSIGN_STRICT
            do {
                guard let der = ZagCertificateArchive.storedCertificate(for: certificate),
                      let url = Storage.shared.getFile(.provision, from: certificate) else {
                    throw ZagContainerAppleID.Recovery.identity
                }
                try ZagContainerAppleID.verifyImportedRuntime(certificate: der, profile: Data(contentsOf: url))
            } catch let error as ZagContainerRuntimeValidationError {
                fail(error)
                return nil
            } catch {
                fail(error.localizedDescription)
                return nil
            }
#else
            fail("This build cannot verify the embedded runtime signing boundary.")
            return nil
#endif
			let team = profile.TeamIdentifier.first ?? ""
			let fingerprint = await Task.detached { ZagContainerHandoff.certificateFingerprint(p12: p12, password: password) }.value
			guard let identity = ZagContainerHandoff.embeddedRuntimeIdentity(),
				  identity.teamIdentifier == team,
				  identity.bundleIdentifier == Bundle.main.bundleIdentifier.map({ $0 + ".LiveProcess" }),
				  fingerprint.map(identity.certificates.contains) == true else {
				fail(text("mismatch", "The selected certificate is not included in the embedded runtime profile. Sign the containing Store and LiveProcess extension with the same approved identity."))
				return nil
			}
			guard let storeIdentifier = Bundle.main.bundleIdentifier else {
				fail(text("noHost", "The installed Store bundle identifier is unavailable."))
				return nil
			}
			return (storeIdentifier, true)
		}
		guard ZagContainerHandoff.isHostInstalled else {
			// A host without the zagcontainers scheme: the share sheet still works.
			guard let host = hostIdentifier(for: profile) else {
				fail(text("noHost", "Install Zag Containers first. It must be signed with the certificate you select here."))
				return nil
			}
			return (host, false)
		}
		let team = profile.TeamIdentifier.first ?? ""
		let fingerprint = await Task.detached { ZagContainerHandoff.certificateFingerprint(p12: p12, password: password) }.value
		func compatible(_ identity: ZagContainerHandoff.HostIdentity) -> Bool {
			identity.teamIdentifier == team && (fingerprint.map { identity.certificates.contains($0) } ?? false)
		}
		let identity = await ZagContainerHandoff.requestIdentity()
		guard let identity else {
			fail(text("noAnswer", "Zag Containers did not answer. Open Zag Containers once, return to Zag Store and try again."))
			return nil
		}
		if compatible(identity) { return (identity.bundleIdentifier, true) }

		// Actionable recovery: offer an imported certificate that does match.
		let all = Storage.shared.getAllCertificates()
		let match = all.indices.first { index in
			guard let file = Storage.shared.getFile(.certificate, from: all[index]),
				  let print = ZagContainerHandoff.certificateFingerprint(p12: file, password: all[index].password ?? "") else { return false }
			return identity.certificates.contains(print)
		}
		var message = String(format: text("mismatch", "Zag Containers (%@) was signed by team %@ with a certificate other than “%@”. Guests must be signed with a certificate the host’s profile includes."),
							 identity.bundleIdentifier, identity.teamIdentifier, certificate.nickname ?? text("selected", "the selected certificate"))
		let alert = UIAlertController(title: text("mismatchTitle", "Certificate Doesn’t Match Zag Containers"), message: nil, preferredStyle: .alert)
		if let index = match {
			message += "\n\n" + String(format: text("useMatch", "“%@” matches. Use it, then choose Install in Container again."), all[index].nickname ?? "")
			alert.addAction(UIAlertAction(title: text("useCertificate", "Use This Certificate"), style: .default) { _ in
				UserDefaults.standard.set(index, forKey: "feather.selectedCert")
			})
		} else {
			message += "\n\n" + text("resign", "Re-sign Zag Containers with this certificate, keeping its bundle identifier so its apps and data stay, or import the certificate that signed it.")
		}
		alert.message = message
		alert.addAction(UIAlertAction(title: text("ok", "OK"), style: .cancel))
		UIApplication.topViewController()?.present(alert, animated: true)
		return nil
	}

	private static func begin(_ app: AppInfoPresentable, appleID: Bool) async {
        guard ZagContainerHandoff.containerActionsEnabled(preference: ZagContainerHandoff.containersPreference) else {
            return fail(ZagContainerHandoff.unavailableReason)
        }
		guard let source = Storage.shared.getAppDirectory(for: app) else {
			return fail(text("noApp", "The imported app could not be found."))
		}
		#if canImport(ZagAppleAuth) && ZAG_ZSIGN_STRICT
		if appleID {
			do {
				let integrated = ZagContainerHandoff.hasEmbeddedRuntime
				let identity = try await (integrated ? ZagContainerAppleID.prepareEmbeddedRuntime() : ZagContainerAppleID.prepare())
				let host = integrated ? Bundle.main.bundleIdentifier : ZagContainerDevelopment.host
				guard let host else { throw ZagContainerAppleID.Recovery.identity }
				await prepare(app, source: source, host: host, direct: true, seal: { try identity.seal($0) }) {
					try identity.sign($0, identifier: host)
				}
			} catch let error as ZagContainerRuntimeValidationError { fail(error) }
			catch { fail(error.localizedDescription) }
			return
		}
		#endif
		guard let certificate = ZagCertificateSelection.activeCertificate(),
			  let p12 = Storage.shared.getFile(.certificate, from: certificate),
			  let provision = Storage.shared.getFile(.provision, from: certificate),
			  let profile = Storage.shared.getProvisionFileDecoded(for: certificate) else {
			return fail(text("noCertificate", "Select the certificate that signed your Zag Containers host in Settings."))
		}
		guard let profileTeam = profile.TeamIdentifier.first else {
			return fail(text("team", "The certificate and its profile belong to different teams."))
		}
		let password = certificate.password ?? ""
		guard let target = await preflight(certificate: certificate, p12: p12, password: password, profile: profile) else { return }
		await prepare(app, source: source, host: target.host, direct: target.direct, seal: { payload in
			let identity = try ZagImportedSigningIdentity.importIdentity(pkcs12: Data(contentsOf: p12), password: password).get()
			guard let signature = ZagImportedSigningIdentity.sign(payload, identity: identity) else {
				throw ZagContainerGuestPackage.Failure.unsupported("Could not sign the guest manifest.")
			}
			return signature
		}) { files in
			let signed = Zsign.signMachOFiles(files.map(\.path), provisionPath: provision.path, p12Path: p12.path,
											   p12Password: password, identifier: target.host)
			if let error = signed.error { throw ZagContainerGuestPackage.Failure.unsupported(error) }
			guard let team = signed.team, team == profileTeam else {
				throw ZagContainerGuestPackage.Failure.unsupported(text("team", "The certificate and its profile belong to different teams."))
			}
			return team
		}
	}

	private static func prepare(_ app: AppInfoPresentable, source: URL, host: String, direct: Bool,
								seal: @escaping @Sendable (Data) throws -> Data, sign: @escaping @Sendable ([URL]) throws -> String) async {
        guard ZagContainerHandoff.containerActionsEnabled(preference: ZagContainerHandoff.containersPreference) else {
            return fail(ZagContainerHandoff.unavailableReason)
        }
		guard let presenter = UIApplication.topViewController() else { return }
		let progress = UIAlertController(title: text("title", "Install in Container"), message: text("preparing", "Preparing…"), preferredStyle: .alert)
		presenter.present(progress, animated: true)

		let root = FileManager.default.temporaryDirectory.appendingPathComponent("ZagContainers", isDirectory: true)
		try? FileManager.default.removeItem(at: root)        // no other preparation can be running: this one is modal
		let work = root.appendingPathComponent(UUID().uuidString, isDirectory: true)

		let result = await Task.detached(priority: .userInitiated) {
			Result {
				try ZagContainerGuestPreparer.prepare(
					source: source, hostIdentifier: host, work: work,
					stage: { stage in
						let message: String
						switch stage {
						case .validating: message = text("checking", "Checking compatibility…")
						case .patching: message = text("patching", "Preparing the app for the container…")
						case .signing: message = text("signing", "Signing…")
						case .packaging: message = text("packaging", "Packaging…")
						}
						Task { @MainActor in progress.message = message }
					},
					patch: { bundle, executable in
						var mismatch: ObjCBool = false
						var error: NSString?
						switch ZagLCPrepareGuestExecutable(bundle.path, executable, &mismatch, &error) {
						case 0: return mismatch.boolValue
						case 2: throw ZagContainerGuestPackage.Failure.unsupported(text("encrypted", "This app is encrypted (App Store DRM). Import a decrypted IPA."))
						case 3: throw ZagContainerGuestPackage.Failure.unsupported(text("noARM64", "This app has no 64-bit ARM code."))
						default: throw ZagContainerGuestPackage.Failure.unsupported(error as String? ?? text("patchFailed", "The app could not be prepared."))
						}
					},
					seal: seal, sign: sign)
			}
		}.value
		await withCheckedContinuation { continuation in progress.dismiss(animated: true) { continuation.resume() } }
		let cleanup: @Sendable () -> Void = { try? FileManager.default.removeItem(at: work) }
		switch result {
		case .failure(let error):
			cleanup()
			fail(error.localizedDescription)
		case .success(let prepared):
			if direct {
				if ZagContainerHandoff.hasEmbeddedRuntime {
					#if canImport(LiveContainerSwiftUI)
					Task { @MainActor in
						defer { cleanup() }
                            guard ZagContainerHandoff.containerActionsEnabled(preference: ZagContainerHandoff.containersPreference) else {
                                return fail(ZagContainerHandoff.unavailableReason)
                            }
                            do {
							let bundleName = try await ZagRuntimeSignedPackageBridge.install(package: prepared.package)
							UIAlertController.showAlertWithOk(title: "Zag Containers", message: "\(app.name ?? bundleName) is installed and ready in Containers.", isCancel: true)
						} catch { fail(error.localizedDescription) }
					}
					#else
					cleanup()
					fail("The embedded Containers runtime is not linked into this Store build.")
					#endif
				} else {
					do { try ZagContainerHandoff.send(prepared.package, name: app.name ?? "App", done: cleanup) }
					catch { cleanup(); fail(error.localizedDescription) }
				}
			} else {
				hand(prepared.package, from: presenter, done: cleanup)
			}
		}
	}

	/// The fallback transfer: the system share sheet copies the package into
	/// the host's own storage. Choose Zag Containers there.
	private static func hand(_ package: URL, from presenter: UIViewController, done: @escaping () -> Void) {
		let controller = UIActivityViewController(activityItems: [package], applicationActivities: nil)
		controller.title = text("chooseHost", "Choose Zag Containers")
		controller.completionWithItemsHandler = { _, _, _, _ in done() }
		controller.popoverPresentationController?.sourceView = presenter.view
		controller.popoverPresentationController?.sourceRect = CGRect(x: presenter.view.bounds.midX, y: presenter.view.bounds.midY, width: 1, height: 1)
		presenter.present(controller, animated: true)
	}
}

#if ZAG_RUNTIME_LAB_LEGACY_IMPORT && canImport(LiveContainerSwiftUI)
extension ZagContainerInstallAction {
	/// Isolated Runtime Lab only: passes the public certificate that signed this
	/// app's own executable to the runtime so it can accept dev-Store packages
	/// sealed by that same certificate. Never reads or moves a private key.
	static func enableLabLegacyImport() {
		guard let executable = Bundle.main.executableURL,
			  let data = try? Data(contentsOf: executable, options: .mappedIfSafe),
			  let signers = ZagCodeSignatureInspection.signerCertificates(in: data),
			  let signer = signers.first, signers.allSatisfy({ $0 == signer }) else {
			NSLog("[ZagLab] legacy package import disabled: own signer unreadable")
			return
		}
		if !ZagRuntimeLabLegacyImport.enable(hostSignerCertificate: signer) {
			NSLog("[ZagLab] legacy package import disabled: not the isolated Runtime Lab identity")
		}
	}
}
#endif
