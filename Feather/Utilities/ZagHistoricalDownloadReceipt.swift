import Foundation
import CryptoKit

struct ZagHistoricalDownloadSelection: Codable, Equatable, Sendable {
    let operationID: UUID
    let repositoryName: String?
    let repositoryIdentity: String?
    let requestedIdentifier: String?
    let requestedVersion: String
    let requestedBuild: String?
    let downloadHost: String?
    let requestURLSHA256: String

    init(
        repositoryName: String?,
        repositoryIdentity: String?,
        identifier: String?,
        version: String,
        build: String?,
        url: URL
    ) {
        operationID = UUID()
        self.repositoryName = repositoryName
        self.repositoryIdentity = repositoryIdentity
        requestedIdentifier = identifier
        requestedVersion = version
        requestedBuild = build
        downloadHost = url.host
        requestURLSHA256 = SHA256.hash(
            data: Data(url.absoluteString.utf8)
        ).map {
            String(format: "%02x", $0)
        }.joined()
    }

    var downloadID: String {
        "FeatherManualDownload_Historical_" + operationID.uuidString
    }
}

struct ZagHistoricalDownloadReceipt: Codable, Equatable, Sendable {
    let selection: ZagHistoricalDownloadSelection
    let importedIdentifier: String?
    let importedVersion: String?
    let importedBuild: String?

    static let fileName = "zag-historical-download.json"

    /// The repository declaration and the package's actual metadata are
    /// separate. This is provenance, not a cryptographic trust decision.
    var matchesDeclaredVersion: Bool? {
        guard let importedVersion else { return nil }

        guard importedVersion == selection.requestedVersion else {
            return false
        }

        if let requestedBuild = selection.requestedBuild {
            guard let importedBuild else { return nil }
            return importedBuild == requestedBuild
        }

        return true
    }

    func matchesImportedPackage(
        identifier: String?,
        version: String?,
        build: String?
    ) -> Bool {
        guard let importedIdentifier,
              let importedVersion,
              let importedBuild,
              !importedIdentifier.isEmpty,
              !importedVersion.isEmpty,
              !importedBuild.isEmpty else {
            return false
        }

        return importedIdentifier == identifier
            && importedVersion == version
            && importedBuild == build
    }

    func write(in directory: URL) throws {
        try JSONEncoder().encode(self).write(
            to: directory.appendingPathComponent(Self.fileName),
            options: .atomic
        )
    }

    static func load(from directory: URL) -> Self? {
        guard let data = try? Data(
            contentsOf: directory.appendingPathComponent(fileName)
        ) else { return nil }

        return try? JSONDecoder().decode(Self.self, from: data)
    }
}
