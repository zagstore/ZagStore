//
//  ZagCertificateImportValidation.swift
//  Zag Store
//
//  Validate imported signing files without persisting or exposing secrets.
//

import Foundation
import ZsignSwift

/// Files that passed validation, exactly as read: these bytes are what is
/// stored, so a file cannot change between being checked and being saved.
struct ZagValidatedCertificate: Sendable {
    let p12: Data
    let profile: Data
    let password: String
    /// The archive's signing certificate (DER), already verified.
    let certificate: Data
    let profileUUID: String
}

enum ZagCertificateImportValidation {
    struct Result: Sendable {
        let isValid: Bool
        let message: String
        var validated: ZagValidatedCertificate? = nil

        static func accept(_ validated: ZagValidatedCertificate) -> Self {
            .init(isValid: true, message: "Signing identity and profile match.", validated: validated)
        }
        static func reject(_ reason: String) -> Self {
            .init(isValid: false, message: reason)
        }
    }

    static let fileLimit = 16 * 1024 * 1024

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
        guard let p12Bytes = _readLimited(p12, limit: fileLimit) else {
            return .reject("The P12 file is missing, unreadable or larger than 16 MB.")
        }
        guard let provisionBytes = _readLimited(provision, limit: fileLimit) else {
            return .reject("The provisioning file is missing, unreadable or larger than 16 MB.")
        }
        return validate(p12: p12Bytes, profile: provisionBytes, password: password, existingUUIDs: existingUUIDs)
    }

    /// `inspection` is the archive's inspection when the caller already made
    /// it with this password, so the archive is not decrypted twice.
    static func validate(
        p12 p12Bytes: Data, profile provisionBytes: Data, password: String, existingUUIDs: Set<String>,
        inspection: Zsign.PKCS12Inspection? = nil
    ) -> Result {
        guard let profile = try? Certificate.decode(profileData: provisionBytes) else {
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

        let decoded = inspection ?? ZagCertificateArchive.inspect(p12Bytes, password: password)
        guard let der = decoded.certificate else { return .reject(ZagCertificateArchive.message(for: decoded.failure)) }
        guard authorized.contains(der) else {
            return .reject("The P12 signing certificate does not match the provisioning profile.")
        }

        return .accept(ZagValidatedCertificate(p12: p12Bytes, profile: provisionBytes, password: password,
                                               certificate: der, profileUUID: profile.UUID.lowercased()))
    }

    private static func _readLimited(_ url: URL, limit: Int) -> Data? {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true,
              let size = values.fileSize,
              size > 0, size <= limit else { return nil }
        return try? Data(contentsOf: url)
    }
}
