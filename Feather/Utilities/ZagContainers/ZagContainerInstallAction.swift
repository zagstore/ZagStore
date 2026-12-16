//
//  ZagContainerInstallAction.swift
//  Zag Store — Zag Containers (experimental)
//
//  "Install in Container": prepares an imported app as a guest on this device
//  and hands the package to the Zag Containers host. Signing happens here,
//  with the selected certificate; the host receives only the signed guest and
//  its manifest, never the certificate, key, profile or any session.
//
//  The host must be signed with the same certificate, and the certificate's
//  profile must be the host's (its app ID is the host's bundle identifier),
//  because iOS validates code the host loads against the host's profile.
//

import UIKit
import ZsignSwift

@MainActor
enum ZagContainerInstallAction {
	static let hostIdentifierOverrideKey = "ZagContainers.hostBundleIdentifier"

	nonisolated private static func text(_ key: String, _ english: String) -> String {
		ZagAppLanguage.localized("ZagContainers." + key, fallback: english)
	}

	/// The container host's bundle identifier: the app ID of the
	/// certificate's profile, unless one was set explicitly.
	static func hostIdentifier(for profile: Certificate) -> String? {
		if let override = UserDefaults.standard.string(forKey: hostIdentifierOverrideKey), !override.isEmpty { return override }
		guard let appID = profile.Entitlements?["application-identifier"]?.value as? String,
			  let team = profile.TeamIdentifier.first, appID.hasPrefix(team + ".") else { return nil }
		let id = String(appID.dropFirst(team.count + 1))
		return id.isEmpty || id.contains("*") ? nil : id
	}

	static func start(_ app: AppInfoPresentable) {
		func fail(_ message: String) {
			UIAlertController.showAlertWithOk(title: text("failedTitle", "Couldn’t Install in Container"), message: message, isCancel: true)
		}
		guard let source = Storage.shared.getAppDirectory(for: app) else {
			return fail(text("noApp", "The imported app could not be found."))
		}
		guard let certificate = ZagCertificateSelection.activeCertificate(),
			  let p12 = Storage.shared.getFile(.certificate, from: certificate),
			  let provision = Storage.shared.getFile(.provision, from: certificate),
			  let profile = Storage.shared.getProvisionFileDecoded(for: certificate) else {
			return fail(text("noCertificate", "Select the certificate that signed your Zag Containers host in Settings."))
		}
		guard let host = hostIdentifier(for: profile), let profileTeam = profile.TeamIdentifier.first else {
			return fail(text("wildcard", "The selected certificate’s profile does not name a container host. Use the profile of your Zag Containers host."))
		}
		guard let presenter = UIApplication.topViewController() else { return }
		let password = certificate.password ?? ""
		let progress = UIAlertController(title: text("title", "Install in Container"), message: text("preparing", "Preparing…"), preferredStyle: .alert)
		presenter.present(progress, animated: true)

		let root = FileManager.default.temporaryDirectory.appendingPathComponent("ZagContainers", isDirectory: true)
		try? FileManager.default.removeItem(at: root)        // no other preparation can be running: this one is modal
		let work = root.appendingPathComponent(UUID().uuidString, isDirectory: true)

		Task.detached(priority: .userInitiated) {
			let result = Result {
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
					sign: { files in
						let signed = Zsign.signMachOFiles(files.map(\.path), provisionPath: provision.path, p12Path: p12.path,
														   p12Password: password, identifier: host)
						if let error = signed.error { throw ZagContainerGuestPackage.Failure.unsupported(error) }
						guard let team = signed.team, team == profileTeam else {
							throw ZagContainerGuestPackage.Failure.unsupported(text("team", "The certificate and its profile belong to different teams."))
						}
						return team
					})
			}
			await MainActor.run {
				progress.dismiss(animated: true) {
					switch result {
					case .failure(let error):
						try? FileManager.default.removeItem(at: work)
						fail(error.localizedDescription)
					case .success(let prepared):
						hand(prepared.package, from: presenter) { try? FileManager.default.removeItem(at: work) }
					}
				}
			}
		}
	}

	/// The transfer: the system share sheet copies the package into the
	/// host's own storage. Choose the Zag Containers host there.
	private static func hand(_ package: URL, from presenter: UIViewController, done: @escaping () -> Void) {
		let controller = UIActivityViewController(activityItems: [package], applicationActivities: nil)
		controller.title = text("chooseHost", "Choose Zag Containers")
		controller.completionWithItemsHandler = { _, _, _, _ in done() }
		controller.popoverPresentationController?.sourceView = presenter.view
		controller.popoverPresentationController?.sourceRect = CGRect(x: presenter.view.bounds.midX, y: presenter.view.bounds.midY, width: 1, height: 1)
		presenter.present(controller, animated: true)
	}
}
