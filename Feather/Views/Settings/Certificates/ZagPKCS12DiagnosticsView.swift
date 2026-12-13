//
//  ZagPKCS12DiagnosticsView.swift
//  Zag Store
//
//  Physical-device check of the PKCS#12 acceptance policy: runs the Zsign
//  fixture matrix (test/zag/pkcs12) through ZagCertificateArchive.inspect,
//  the path every import takes, on the device's own OpenSSL and hardware.
//  Built only with -DZAG_PKCS12_DIAGNOSTICS (scripts/zag-build-pkcs12-device-harness.sh),
//  never in a release; it reads a folder of synthetic fixtures the tester
//  copies to Files and stores nothing.
//

#if ZAG_PKCS12_DIAGNOSTICS
import SwiftUI
import UniformTypeIdentifiers

struct ZagPKCS12DiagnosticsView: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	private struct Outcome: Identifiable {
		let id = UUID()
		let fixture, token, expected, got: String
		let milliseconds: Double
		var passed: Bool { expected == got }
	}

	@State private var _picking = false
	@State private var _running = false
	@State private var _outcomes: [Outcome] = []
	@State private var _summary = ""

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		List {
			Section {
				Button(ZagAppLanguage.localized("Choose Fixture Folder…")) { _picking = true }
					.disabled(_running)
				if _running { ProgressView() }
				if !_summary.isEmpty {
					Text(_summary).font(.headline)
					ShareLink(item: report()) { Label(ZagAppLanguage.localized("Share Report"), systemImage: "square.and.arrow.up") }
				}
			} footer: {
				Text(verbatim: ZagAppLanguage.localized("Synthetic fixtures only: the folder made by generate-fixtures.sh, with expected.tsv copied into it."))
			}
			Section {
				ForEach(_outcomes.filter { !$0.passed } + _outcomes.filter(\.passed)) { outcome in
					VStack(alignment: .leading) {
						Text("\(outcome.passed ? "PASS" : "FAIL") \(outcome.fixture)").font(.footnote.monospaced())
						Text("\(outcome.token): \(outcome.got) (expected \(outcome.expected)), \(String(format: "%.0f", outcome.milliseconds)) ms")
							.font(.caption.monospaced()).foregroundStyle(outcome.passed ? Color.secondary : Color.red)
					}
				}
			}
		}
		.navigationTitle(ZagAppLanguage.localized("PKCS#12 Diagnostics"))
		.fileImporter(isPresented: $_picking, allowedContentTypes: [.folder]) { result in
			guard case let .success(folder) = result else { return }
			_running = true
			Task.detached(priority: .userInitiated) {
				let (outcomes, summary) = Self.run(folder)
				await MainActor.run {
					_outcomes = outcomes
					_summary = summary
					_running = false
				}
			}
		}
	}

	private func report() -> String {
		let device = "\(UIDevice.current.model) iOS \(UIDevice.current.systemVersion)"
		return ([_summary, device] + _outcomes.map {
			"\($0.passed ? "PASS" : "FAIL")\t\($0.fixture)\t\($0.token)\t\($0.expected)\t\($0.got)\t\(String(format: "%.1f", $0.milliseconds))"
		}).joined(separator: "\n")
	}

	/// The tokens of expected.tsv (pkcs12-matrix.cpp), as the exact strings a user would type.
	nonisolated private static func password(_ token: String) -> String? {
		let nfc = "P\u{E4}ss-\u{442}\u{435}\u{441}\u{442}-\u{5BC6}\u{78BC}"
		switch token {
		case "test-only": return "test-only"
		case "empty": return ""
		case "nfc": return nfc
		case "nfd": return "Pa\u{308}ss-\u{442}\u{435}\u{441}\u{442}-\u{5BC6}\u{78BC}"
		case "special": return " lead&trail \"q\" \\back$`!%; "
		case "emoji": return "key-\u{1F511}"
		case "long300": return String(repeating: "x", count: 300)
		case "wrong": return "wrong"
		case "test-only+LF": return "test-only\n"
		case "test-only+CR": return "test-only\r"
		case "test-only+SP": return "test-only "
		case "SP+test-only": return " test-only"
		case "test-only+NUL": return "test-\0only"
		case "latin1": return String(String.UnicodeScalarView(nfc.utf8.map { Unicode.Scalar($0) }))
		default: return nil
		}
	}

	nonisolated private static func run(_ folder: URL) -> ([Outcome], String) {
		let scoped = folder.startAccessingSecurityScopedResource()
		defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
		func read(_ name: String) -> Data? { try? Data(contentsOf: folder.appendingPathComponent(name)) }
		guard let table = read("expected.tsv").flatMap({ String(data: $0, encoding: .utf8) }),
			  let leaf1 = read("leaf1.der") else {
			return ([], "The folder needs expected.tsv and the generated fixtures.")
		}
		let ec = read("ecleaf.der")
		let cases = table.split(separator: "\n").filter { !$0.hasPrefix("#") }.map { $0.split(separator: "\t").map(String.init) }
			.filter { $0.count == 3 }
		func outcome(_ fields: [String]) -> Outcome {
			guard let password = password(fields[1]), let archive = read(fields[0]) else {
				return Outcome(fixture: fields[0], token: fields[1], expected: fields[2], got: "missing", milliseconds: 0)
			}
			let start = DispatchTime.now()
			let inspection = ZagCertificateArchive.inspect(archive, password: password)
			let milliseconds = Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1e6
			let got = inspection.certificate.map { $0 == leaf1 ? "ok:leaf1" : $0 == ec ? "ok:ec" : "ok:other" } ?? inspection.failure ?? "rejected"
			return Outcome(fixture: fields[0], token: fields[1], expected: fields[2], got: got, milliseconds: milliseconds)
		}
		let outcomes = cases.map(outcome)
		// The same matrix again from 8 threads at once: answers must not change.
		let lock = NSLock()
		var disagreements = 0
		DispatchQueue.concurrentPerform(iterations: 8) { worker in
			for (index, fields) in cases.enumerated() where index % 8 == worker {
				if outcome(fields).got != outcomes[index].got { lock.lock(); disagreements += 1; lock.unlock() }
			}
		}
		let failed = outcomes.filter { !$0.passed }.count
		let slowest = outcomes.map(\.milliseconds).max() ?? 0
		return (outcomes, "\(outcomes.count) cases, \(failed) failed, \(disagreements) concurrent disagreements, slowest \(String(format: "%.0f", slowest)) ms")
	}
}
#endif
