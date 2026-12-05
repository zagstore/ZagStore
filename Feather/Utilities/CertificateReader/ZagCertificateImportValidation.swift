//
//  ZagCertificateImportValidation.swift
//  Zag Store
//
//  Validate imported signing files without persisting or exposing secrets.
//

import Foundation
import ZsignSwift

enum ZagCertificateImportValidation {
    struct Result: Sendable {
        let isValid: Bool
        let message: String

        static func accept() -> Self {
            .init(isValid: true, message: "Signing identity and profile match.")
        }
        static func reject(_ reason: String) -> Self {
            .init(isValid: false, message: reason)
        }
    }

    static func validate(
        p12: URL, provision: URL, password: String, existingUUIDs: Set<String>
    ) -> Result {
        let p12Access = p12.startAccessingSecurityScopedResource()
        let provisionAccess = provision.startAccessingSecurityScopedResource()
        defer {
            if p12Access { p12.stopAccessingSecurityScopedResource() }
            if provisionAccess { provision.stopAccessingSecurityScopedResource() }
        }

        // Keep malformed or unexpectedly large imports out of the signing library.
        guard let p12Bytes = _readLimited(p12, limit: 16 * 1024 * 1024) else {
            return .reject("The P12 file is missing, unreadable or larger than 16 MB.")
        }
        guard _readLimited(provision, limit: 16 * 1024 * 1024) != nil else {
            return .reject("The provisioning file is missing, unreadable or larger than 16 MB.")
        }
        guard let profile = CertificateReader(provision).decoded else {
            return .reject("The provisioning profile could not be decoded.")
        }
        guard profile.CreationDate <= Date(), profile.ExpirationDate > Date() else {
            return .reject("The provisioning profile is not currently valid.")
        }
        guard !existingUUIDs.contains(profile.UUID.lowercased()) else {
            return .reject("This provisioning profile is already in your Certificate Library.")
        }
        guard let authorized = profile.DeveloperCertificates, !authorized.isEmpty else {
            return .reject("The provisioning profile has no embedded developer certificates.")
        }

        let decoded = inspect(p12Bytes, password: password)
        guard let der = decoded.certificate else { return .reject(decoded.message) }
        guard authorized.contains(der) else {
            return .reject("The P12 signing certificate does not match the provisioning profile.")
        }

        return .accept()
    }

    /// Shared by manual import and automatic handoff. The signer itself uses
    /// OpenSSL; validate the original archive with that same parser instead
    /// of requiring an Apple Security-framework SecIdentity.
    static func inspect(_ archive: Data, password: String) -> (certificate: Data?, message: String) {
        let result = Zsign.inspectPKCS12(archive, password: password)
        if let certificate = result.certificate { return (certificate, "") }
        let message: String
        switch result.failure {
        case "malformed": message = "The P12 archive is damaged, unreadable or not a PKCS#12 file."
        case "no-integrity": message = "The P12 archive has no integrity protection. Export it again with a password."
        case "integrity-failed": message = "The P12 integrity check failed. Check the password or archive format."
        case "password-encoding": message = "The P12 password contains an unsupported character."
        case "no-identity": message = "The P12 does not contain both a signing certificate and private key."
        case "key-mismatch": message = "The P12 private key does not match its signing certificate."
        default: message = "The P12 could not be decoded. Its encryption or archive format may not be supported."
        }
        return (nil, message)
    }

    private static func _readLimited(_ url: URL, limit: Int) -> Data? {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true,
              let size = values.fileSize,
              size > 0, size <= limit else { return nil }
        return try? Data(contentsOf: url)
    }
}
