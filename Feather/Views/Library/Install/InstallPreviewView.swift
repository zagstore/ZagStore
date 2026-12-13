//
//  InstallPreview.swift
//  Feather
//
//  Created by samara on 22.04.2025.
//

import SwiftUI
import NimbleViews
import IDeviceSwift
import OSLog

// MARK: - View
struct InstallPreviewView: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.dismiss) var dismiss

	@AppStorage("Feather.useShareSheetForArchiving") private var _useShareSheet: Bool = false
	@State private var _didReportInstallSuccess = false
	
	var app: AppInfoPresentable
	@StateObject var viewModel: InstallerStatusViewModel
	
	@State var isSharing: Bool
	let onInstallCompleted: (() -> Void)?
	
	init(
		app: AppInfoPresentable,
		isSharing: Bool = false,
		onInstallCompleted: (() -> Void)? = nil
	) {
		self.app = app
		self.isSharing = isSharing
		self.onInstallCompleted = onInstallCompleted
		let viewModel = InstallerStatusViewModel(isIdevice: false)
		self._viewModel = StateObject(wrappedValue: viewModel)
	}
	
	// MARK: Body
	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let cornerRadius = {
			if #available(iOS 26.0, *) {
				28.0
			} else {
				10.5
			}
		}()
		
		ZStack {
			InstallProgressView(app: app, progress: viewModel.overallProgress, completed: viewModel.isCompleted)
			_status()
			_button()
		}
		.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
		.background(Color(UIColor.secondarySystemBackground))
		.cornerRadius(cornerRadius)
		.padding()
		.onReceive(viewModel.$status) { newStatus in
			if case .completed(.success(())) = newStatus {
				_reportInstallSuccessIfNeeded()
			}
		}
		.onAppear(perform: _install)
		
		#if !targetEnvironment(macCatalyst)
		.onAppear {
			BackgroundAudioManager.shared.start()
		}
		#endif
		
		.onDisappear {
			#if !targetEnvironment(macCatalyst)
			BackgroundAudioManager.shared.stop()
			#endif
		}
	}
	
	private func _reportInstallSuccessIfNeeded() {
		guard !_didReportInstallSuccess else { return }
		_didReportInstallSuccess = true
		onInstallCompleted?()
	}

	@ViewBuilder
	private func _status() -> some View {
		Label(viewModel.statusLabel, systemImage: viewModel.statusImage)
			.padding()
			.labelStyle(.titleAndIcon)
			.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
			.animation(.smooth, value: viewModel.statusImage)
	}
	
	@ViewBuilder
	private func _button() -> some View {
		ZStack {
			if viewModel.isCompleted {
				Button {
					UIApplication.openApp(with: app.identifier ?? "")
				} label: {
					NBButton(ZagAppLanguage.localized("Open"), systemImage: "", style: .text)
				}
				.padding()
				.compatTransition()
			}
		}
		.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
		.animation(.easeInOut(duration: 0.3), value: viewModel.isCompleted)
	}
	
	private func _install() {
		guard isSharing || app.identifier != Bundle.main.bundleIdentifier! else {
			UIAlertController.showAlertWithOk(
				title: ZagAppLanguage.localized("Install"),
				message: ZagAppLanguage.template("You cannot update ‘{0}’ with itself, please use an alternative tool to update it.", arguments: [Bundle.main.name])
			)
			return
		}
				
		Task.detached {
			do {
				let handler = await ArchiveHandler(app: app, viewModel: viewModel)
				try await handler.move()
				
				let packageUrl = try await handler.archive()
				
				if await !isSharing {
					do {
						await MainActor.run {
							viewModel.status = .installing
						}

						// The device operation coordinator wraps the existing installer.
						// Installing Zag Store itself (self-update) holds a Zag VPN lease
						// only: iOS ends this process while it installs.
						let installWithInstaller: () async throws -> Void = {
							try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
								Task { @MainActor in
									do {
										try ZagRPPairingCore.shared.installGate4IPA(
										at: packageUrl,
										deviceIP: ZagDeviceLink.peerAddress,
										retryTransientFailures: true,
										progress: { percent in
											viewModel.installProgress = Double(percent) / 100.0
										}
									) { result in
										switch result {
										case .success:
											viewModel.installProgress = 1.0
											viewModel.status = .completed(.success(()))
											continuation.resume()
										case .failure(let error):
											viewModel.status = .broken(error)
											continuation.resume(throwing: error)
										}
										}
									} catch {
										viewModel.status = .broken(error)
										continuation.resume(throwing: error)
									}
								}
							}
						}
						let (isSelfInstall, jobID) = await MainActor.run { (app.identifier == Bundle.main.bundleIdentifier, app.uuid ?? UUID().uuidString) }
						if isSelfInstall {
							try await ZagVPNController.shared.withDeviceAccess("Zag Store update") { try await installWithInstaller() }
						} else {
							do {
								try await ZagDeviceOperationCoordinator.shared.install(jobID: jobID) { try await installWithInstaller() }
							} catch let reason as ZagDeviceOperationError {
								// The installer never started, so show why here.
								await MainActor.run { viewModel.status = .broken(reason) }
								throw reason
							}
						}
					}
				} else {
					let package = try await handler.moveToArchive(packageUrl, shouldOpen: !_useShareSheet)
					
					if await !_useShareSheet {
						await MainActor.run {
							dismiss()
						}
					} else {
						if let package {
							await MainActor.run {
								dismiss()
								UIActivityViewController.show(activityItems: [package])
							}
						}
					}
				}
			} catch {
				
				await MainActor.run {
					if !isSharing {
						ZagAppOperationRecorder.recordApp(.failed, app,
							method: (app as? Signed)?.certificate != nil ? .certificate : nil, failure: error,
							phase: String("Installation"))
					}
					UIAlertController.showAlertWithOk(
						title: ZagAppLanguage.localized("Install"),
						message: String(describing: error),
						action: {
							HeartbeatManager.shared.start(true)
							dismiss()
						}
					)
				}
			}
		}
	}
	
}
