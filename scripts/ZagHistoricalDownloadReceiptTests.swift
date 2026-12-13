import Foundation

@main
struct Tests {
    static func main() throws {
        let url = URL(
            string: "https://example.test/old.ipa?token=private"
        )!

        func selection(version: String, build: String?)
            -> ZagHistoricalDownloadSelection {
            ZagHistoricalDownloadSelection(
                repositoryName: "Test Repository",
                repositoryIdentity: "test.repo",
                identifier: "test.app",
                version: version,
                build: build,
                url: url
            )
        }

        let older = selection(version: "1.0", build: "4")
        let newer = selection(version: "1.0", build: "5")

        precondition(older.downloadID != newer.downloadID)
        precondition(
            older.downloadID.hasPrefix(
                "FeatherManualDownload_Historical_"
            )
        )

        print("PASS: Historical builds use separate manual download IDs")

        let matching = ZagHistoricalDownloadReceipt(
            selection: older,
            importedIdentifier: "test.app",
            importedVersion: "1.0",
            importedBuild: "4"
        )

        precondition(matching.matchesDeclaredVersion == true)
        print("PASS: Declared and actual release match")

        let mismatching = ZagHistoricalDownloadReceipt(
            selection: older,
            importedIdentifier: "test.app",
            importedVersion: "1.0",
            importedBuild: "5"
        )

        precondition(mismatching.matchesDeclaredVersion == false)
        print("PASS: Same marketing version, different build detected")

        let unknown = ZagHistoricalDownloadReceipt(
            selection: older,
            importedIdentifier: "test.app",
            importedVersion: "1.0",
            importedBuild: nil
        )

        precondition(unknown.matchesDeclaredVersion == nil)
        print("PASS: Missing build metadata is not treated as a match")

        let data = try JSONEncoder().encode(matching)
        let json = String(decoding: data, as: UTF8.self)

        precondition(!json.contains("token=private"))
        precondition(older.requestURLSHA256.count == 64)
        print("PASS: Download URL fingerprinted without exposing query")

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)

        let imported = root.appendingPathComponent("Imported")
        let signed = root.appendingPathComponent("Signed")

        defer {
            try? FileManager.default.removeItem(at: root)
        }

        for directory in [imported, signed] {
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true
            )
        }

        try matching.write(in: imported)

        let saved = ZagHistoricalDownloadReceipt.load(from: imported)
        precondition(saved == matching)

        try saved?.write(in: signed)

        precondition(
            ZagHistoricalDownloadReceipt.load(from: signed)
                == matching
        )

        print("PASS: Import and signing provenance persists")

        precondition(matching.matchesImportedPackage(
            identifier: "test.app",
            version: "1.0",
            build: "4"
        ))

        print("PASS: Exact original package accepts provenance")

        precondition(!matching.matchesImportedPackage(
            identifier: "different.app",
            version: "1.0",
            build: "4"
        ))

        print("PASS: Unrelated bundle cannot inherit provenance")

        precondition(!matching.matchesImportedPackage(
            identifier: "test.app",
            version: "2.0",
            build: "4"
        ))

        print("PASS: Replacement version cannot inherit provenance")

        precondition(!matching.matchesImportedPackage(
            identifier: "test.app",
            version: "1.0",
            build: "5"
        ))

        print("PASS: Replacement build cannot inherit provenance")

        precondition(!matching.matchesImportedPackage(
            identifier: "test.app",
            version: "1.0",
            build: nil
        ))

        print("PASS: Missing package identity fails provenance check")

        precondition(mismatching.matchesImportedPackage(
            identifier: "test.app",
            version: "1.0",
            build: "5"
        ))

        print("PASS: Actual package metadata takes precedence over declaration")

        print("SUCCESS: Historical and native provenance tests passed")
    }
}
