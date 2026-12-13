#if os(iOS) && !targetEnvironment(macCatalyst)
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Explicit local-file route, independent of the existing signing preference.
/// No native signing, profile renewal or installed-inventory mutation occurs.
@MainActor
struct ZagTrollStoreLocalInstallView: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

    @Environment(\.zagTranslationRevision)
    private var zagRuntimeTranslationRevision
    @State private var picking = false
    @State private var preparing = false
    @State private var staged: ZagTrollStoreArchive?
    @State private var message: String?

    private static var types: [UTType] {
        [UTType(filenameExtension: "ipa") ?? UTType(importedAs: "com.apple.itunes.ipa", conformingTo: .data),
         UTType(filenameExtension: "tipa") ?? UTType(importedAs: "com.opa334.trollstore.tipa", conformingTo: .data)]
    }

    var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

        let _ = zagRuntimeTranslationRevision
        Form {
            Section {
                Label(ZagAppLanguage.localized("TrollStore and TrollStore Lite"), systemImage: "app.badge.checkmark")
                Text(verbatim: ZagAppLanguage.localized("Choose an IPA or TIPA you trust. Zag Store prepares a local copy and opens the system importer chooser. Select TrollStore or TrollStore Lite to complete the installation."))
                    .font(.footnote).foregroundStyle(.secondary)
                Button {
                    picking = true
                } label: {
                    Label(ZagAppLanguage.localized("Choose App Archive"), systemImage: "folder")
                }
                .disabled(preparing)
                if preparing {
                    ProgressView(ZagAppLanguage.localized("Preparing archive…"))
                }
                if let staged {
                    LabeledContent(ZagAppLanguage.localized("Archive"), value: staged.url.lastPathComponent)
                    Button {
                        open(staged)
                    } label: {
                        Label(ZagAppLanguage.localized("Open in TrollStore"), systemImage: "arrow.up.forward.app")
                    }
                    .disabled(preparing)
                }
            } footer: {
                Text(verbatim: ZagAppLanguage.localized("TrollStore must already be installed. TrollStore Lite also requires an active compatible jailbreak. No Apple ID or certificate is used by this route."))
            }
            Section {
                Text(verbatim: ZagAppLanguage.localized("Opening an archive is not confirmation that it installed. Check the result in TrollStore. This experimental route does not add apps to Zag Store’s signed-app inventory or change your default signing method."))
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .navigationTitle(ZagAppLanguage.localized("TrollStore"))
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear {
            if let staged { ZagTrollStoreArchive.release(staged.url.deletingLastPathComponent()) }
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: Self.types, allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls):
                if let source = urls.first { prepare(source) }
            case .failure(let error):
                if (error as NSError).code != NSUserCancelledError { message = error.localizedDescription }
            }
        }
        .alert(ZagAppLanguage.localized("TrollStore"), isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button(ZagAppLanguage.localized("OK"), role: .cancel) { message = nil }
        } message: {
            Text(message ?? "")
        }
    }

    private func prepare(_ source: URL) {
        guard !preparing else { return }
        preparing = true
        // The previous copy may have just been sent: release it, don't delete it.
        if let previous = staged { ZagTrollStoreArchive.release(previous.url.deletingLastPathComponent()) }
        staged = nil
        let held = ZagTrollStoreHandoff.shared.heldFolder.map { [$0] } ?? []
        Task { @MainActor in
            defer { preparing = false }
            do {
                staged = try await Task.detached(priority: .userInitiated) {
                    let access = source.startAccessingSecurityScopedResource()
                    defer { if access { source.stopAccessingSecurityScopedResource() } }
                    let root = FileManager.default.temporaryDirectory.appendingPathComponent("ZagTrollStoreHandoffs", isDirectory: true)
                    // Use the same structural ZIP safety check as the native IPA route.
                    let archive = try ZagTrollStoreLocalArchive.stage(source, under: root, keep: held)
                    do {
                        try ZagIPAArchiveSafety.validate(archive.url)
                        return archive
                    } catch {
                        try? FileManager.default.removeItem(at: archive.url.deletingLastPathComponent())
                        throw error
                    }
                }.value
            } catch {
                message = error.localizedDescription
            }
        }
    }

    private func open(_ archive: ZagTrollStoreArchive) {
        guard let presenter = UIApplication.topViewController(), let view = presenter.viewIfLoaded else {
            message = ZagTrollStoreHandoff.Failure.presenterUnavailable.localizedDescription
            return
        }
        do {
            // Check availability again: iOS may reclaim temporary files.
            let checked = try ZagTrollStoreArchive(url: archive.url)
            // Kept if the chooser is dismissed, so it can be opened again; removed once sent.
            try ZagTrollStoreHandoff.shared.present(checked, from: view, folder: checked.url.deletingLastPathComponent(), keepIfUnsent: true)
        } catch {
            message = error.localizedDescription
        }
    }
}
#endif
