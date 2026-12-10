// Zag Bench Payload: a disposable app whose only job is to be installed
// repeatedly by the Transport Lab benchmark. Its resources reproduce the
// size and compressibility mix of Zag Store 1.0.1 (code-like and asset data).

import SwiftUI

struct PayloadView: View {
	@State private var exportURL: URL?
	@State private var error: String?
	var body: some View {
		NavigationStack {
			List {
				Text("Disposable benchmark app. Safe to delete at any time.")
				Button("Export Signed Copy for Transport Lab…") { export() }
				if let error { Text(error).foregroundStyle(.red) }
			}
			.navigationTitle("Bench Payload")
			.sheet(isPresented: Binding(get: { exportURL != nil }, set: { if !$0 { exportURL = nil } })) {
				if let exportURL { ActivitySheet(items: [exportURL]) }
			}
		}
	}

	/// Zips this app's own installed (signed) bundle with the system's
	/// directory archiver and offers it to Save to Files.
	private func export() {
		var coordinatorError: NSError?
		NSFileCoordinator().coordinate(readingItemAt: Bundle.main.bundleURL, options: .forUploading, error: &coordinatorError) { zipURL in
			let target = FileManager.default.temporaryDirectory.appendingPathComponent("ZagBenchPayload-signed.zip")
			try? FileManager.default.removeItem(at: target)
			do { try FileManager.default.copyItem(at: zipURL, to: target); exportURL = target } catch { self.error = error.localizedDescription }
		}
		if let coordinatorError { error = coordinatorError.localizedDescription }
	}
}

struct ActivitySheet: UIViewControllerRepresentable {
	let items: [Any]
	func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: items, applicationActivities: nil) }
	func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

@main
struct BenchPayloadApp: App {
	var body: some Scene { WindowGroup { PayloadView() } }
}
