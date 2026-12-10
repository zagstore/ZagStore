import Foundation

/// Whether Zag Store is signing, installing, updating, downloading or using
/// the device connection. Storage cleanup waits for all of these to finish,
/// so files an operation is using are never removed.
@MainActor
enum ZagActiveOperations {
	static var any: Bool {
		!ZagUpdateTransactionManager.shared.stages.isEmpty
			|| !ZagInstallJobs.shared.jobs.isEmpty
			|| !DownloadManager.shared.downloads.isEmpty
			|| ZagRPPairingCore.shared.isTransportBusy
	}
}
