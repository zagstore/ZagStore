//
//  CertificatesAddView.swift
//  Feather
//
//  Created by samara on 15.04.2025.
//

import SwiftUI
import NimbleViews
import UniformTypeIdentifiers

// MARK: - View
struct CertificatesAddView: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

    @Environment(\.zagTranslationRevision)
    private var zagRuntimeTranslationRevision
    private let onImported: () -> Void

    init(onImported: @escaping () -> Void = {}) {
        self.onImported = onImported
    }
	@Environment(\.dismiss) private var dismiss
	
	@State private var _p12URL: URL? = nil
	@State private var _provisionURL: URL? = nil
	@State private var _p12Password: String = ""
	@State private var _certificateName: String = ""
    @State private var _isValidating = false
    @State private var _isSaving = false
    @State private var _validationMessage: String?
    @State private var _validationError: String?
    @State private var _importError: String?
    @State private var _filesValidated = false
    @State private var _validationGeneration = 0
    @State private var _validated: ZagValidatedCertificate?

    @FetchRequest(
        entity: CertificatePair.entity(),
        sortDescriptors: [NSSortDescriptor(keyPath: \CertificatePair.date, ascending: false)]
    ) private var _existingCertificates: FetchedResults<CertificatePair>

	
	@State private var _isImportingP12Presenting = false
	@State private var _isImportingMobileProvisionPresenting = false
	
	var saveButtonDisabled: Bool {
		!_filesValidated || _isValidating || _isSaving
	}
	
    // MARK: Body
    var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

        let _ = zagRuntimeTranslationRevision
        NBNavigationView(ZagAppLanguage.localized("New Certificate"), displayMode: .inline) {
            Form {
                Section {
                    _importButton("Import Certificate File", replacementTitle: "Change Certificate File", file: _p12URL) {
                        _isImportingP12Presenting = true
                    }
                    if let file = _p12URL {
                        LabeledContent(ZagAppLanguage.localized("P12"), value: file.lastPathComponent)
                            .font(.subheadline)
                    }
                    _importButton("Import Provisioning File", replacementTitle: "Change Provisioning File", file: _provisionURL) {
                        _isImportingMobileProvisionPresenting = true
                    }
                    if let file = _provisionURL {
                        LabeledContent(ZagAppLanguage.localized("Provisioning"), value: file.lastPathComponent)
                            .font(.subheadline)
                    }
                } header: {
                    Text(verbatim: ZagAppLanguage.localized("Files"))
                } footer: {
                    Text(verbatim: ZagAppLanguage.localized("Both files must belong to the same signing identity."))
                }

                Section {
                    SecureField(ZagAppLanguage.localized("Enter Password"), text: $_p12Password)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .disabled(_isSaving)
                } header: {
                    Text(verbatim: ZagAppLanguage.localized("Password"))
                } footer: {
                    Text(verbatim: ZagAppLanguage.localized("Enter the P12 password. Leave blank only if the archive has no password."))
                }

                Section {
                    TextField(ZagAppLanguage.localized("Nickname (Optional)"), text: $_certificateName)
                        .disabled(_isSaving)
                } header: {
                    Text(verbatim: ZagAppLanguage.localized("Identity"))
                }

                if _validationError != nil && !_isSaving && !_isValidating {
                    Section {
                        Button(ZagAppLanguage.localized("Retry Validation")) { _scheduleValidation() }
                    }
                }
                if _isValidating || _validationMessage != nil || _validationError != nil {
                    Section {
                        if _isValidating {
                            HStack(spacing: 10) {
                                ProgressView()
                                Text(verbatim: ZagAppLanguage.localized("Validating signing files…"))
                            }
                        }
                        if let _validationMessage {
                            Label(_validationMessage, systemImage: "checkmark.circle")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        if let _validationError {
                            Label(_validationError, systemImage: "exclamationmark.circle")
                                .font(.subheadline)
                                .foregroundStyle(Color.orange)
                        }
                    } header: {
                        Text(verbatim: ZagAppLanguage.localized("Import Validation"))
                    }
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        _saveCertificate()
                    } label: {
                        Image(systemName: "checkmark")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(_filesValidated ? Color.accentColor : Color.secondary)
                    }
                    .disabled(saveButtonDisabled)
                    .accessibilityLabel(ZagAppLanguage.localized("Import Certificate"))
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel(ZagAppLanguage.localized("Close New Certificate"))
                }
            }
            .onChange(of: _p12URL) { _ in _scheduleValidation() }
            .onChange(of: _provisionURL) { _ in _scheduleValidation() }
            .onChange(of: _p12Password) { _ in _scheduleValidation() }
            .alert(ZagAppLanguage.localized("Certificate Import"), isPresented: Binding(
                get: { _importError != nil },
                set: { if !$0 { _importError = nil } }
            )) {
                Button(ZagAppLanguage.localized("OK"), role: .cancel) { _importError = nil }
            } message: {
                Text(_importError ?? "")
            }
            .sheet(isPresented: $_isImportingP12Presenting) {
                FileImporterRepresentableView(
                    allowedContentTypes: UTType.pkcs12Archives,
                    onDocumentsPicked: { urls in
                        guard let selectedFileURL = urls.first else { return }
                        if _p12URL == selectedFileURL { _scheduleValidation() }
                        else { _p12URL = selectedFileURL }
                    }
                )
                .ignoresSafeArea()
            }
            .sheet(isPresented: $_isImportingMobileProvisionPresenting) {
                FileImporterRepresentableView(
                    allowedContentTypes: [.mobileProvision],
                    onDocumentsPicked: { urls in
                        guard let selectedFileURL = urls.first else { return }
                        if _provisionURL == selectedFileURL { _scheduleValidation() }
                        else { _provisionURL = selectedFileURL }
                    }
                )
                .ignoresSafeArea()
            }
        }
    }
}

// MARK: - Extension: View
extension CertificatesAddView {
	@ViewBuilder
    private func _importButton(
        _ title: String,
        replacementTitle: String,
        file: URL?,
        action: @escaping () -> Void
    ) -> some View {
        Button(file == nil ? title : replacementTitle, action: action)
            .foregroundStyle(Color.accentColor)
            .disabled(_isSaving)
    }
}

// MARK: - Import validation
extension CertificatesAddView {
    private func _scheduleValidation() {
        _validationGeneration += 1
        let generation = _validationGeneration
        _filesValidated = false
        _validated = nil
        _validationMessage = nil
        _validationError = nil
        _importError = nil
        _isValidating = false

        guard let p12 = _p12URL, let provision = _provisionURL else { return }

        let password = _p12Password
        let existingUUIDs = Set(_existingCertificates.compactMap {
            Storage.shared.getProvisionFileDecoded(for: $0)?.UUID.lowercased()
        })

        _isValidating = true
        Task {
            // Allow password edits to settle before expensive PKCS#12 decoding.
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard generation == _validationGeneration else { return }

            let result = await Task.detached(priority: .userInitiated) {
                ZagCertificateImportValidation.validate(
                    p12: p12, provision: provision,
                    password: password, existingUUIDs: existingUUIDs
                )
            }.value

            guard generation == _validationGeneration else { return }
            _isValidating = false
            _filesValidated = result.validated != nil
            _validated = result.validated
            _validationMessage = result.isValid
                ? "Signing identity and provisioning profile match."
                : nil
            _validationError = result.isValid ? nil : result.message
            // Don't interrupt typing with alerts. A failed validation remains
            // disabled; tapping Save only becomes possible after a valid match.
        }
    }

    private func _saveCertificate() {
        guard _filesValidated, !_isValidating, !_isSaving,
              let validated = _validated else { return }

        _isSaving = true
        _filesValidated = false
        _validationMessage = "Saving signing identity…"
        _importError = nil

        let name = _certificateName
        // Exactly the bytes that were validated, with the password as typed.
        FR.handleCertificateFiles(validated, certificateName: name) { error in
            _isSaving = false
            if let error {
                _validationMessage = nil
                _scheduleValidation()
                _importError = "Could not save the certificate: \(error.localizedDescription)"
            } else {
                dismiss()
                onImported()
            }
        }
    }
}
