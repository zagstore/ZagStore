import Foundation

@main
struct Tests {
    static func main() throws {
        typealias History = ZagCatalogueRefreshAdditions

        let sources: Set<String> = ["repo-a", "repo-b"]
        let initialDate = Date(timeIntervalSince1970: 1_800_000_000)

        func date(_ offset: Double) -> Date {
            initialDate.addingTimeInterval(offset)
        }

        let baseline = History.next(
            previous: nil,
            sources: sources,
            identities: [["a", "b"], ["b"]],
            startedAt: date(0)
        )

        precondition(baseline.displayCount == nil)
        print("PASS: Initial catalogue establishes baseline")

        let newApps = Set((1...24).map { "new-\($0)" })

        let added = History.next(
            previous: baseline,
            sources: sources,
            identities: [
                newApps.union(["a", "b"]),
                newApps
            ],
            startedAt: date(1)
        )

        precondition(added.displayCount == 24)
        precondition(!added.isPreviousPositiveResult)

        print("PASS: 24 unique additions across two repositories")

        let unchanged = History.next(
            previous: added,
            sources: sources,
            identities: [
                newApps.union(["a", "b"]),
                newApps
            ],
            startedAt: date(2)
        )

        precondition(unchanged.latestAddedCount == 0)
        precondition(unchanged.displayCount == 24)
        precondition(unchanged.isPreviousPositiveResult)

        print("PASS: Unchanged refresh preserves last meaningful count")

        let tomorrow = History.next(
            previous: unchanged,
            sources: sources,
            identities: [newApps.union(["a", "b"])],
            startedAt: date(86_400)
        )

        precondition(tomorrow.displayCount == 24)
        print("PASS: Count survives midnight")

        let stale = History.next(
            previous: tomorrow,
            sources: sources,
            identities: [["unexpected"]],
            startedAt: date(3)
        )

        precondition(stale == tomorrow)
        print("PASS: Out-of-order result rejected")

        let removed = History.next(
            previous: tomorrow,
            sources: sources,
            identities: [["a"]],
            startedAt: date(86_401)
        )

        precondition(removed.latestAddedCount == 0)
        print("PASS: Removed apps do not affect additions count")

        let restored = History.next(
            previous: removed,
            sources: sources,
            identities: [newApps.union(["a", "b"])],
            startedAt: date(86_402)
        )

        precondition(restored.latestAddedCount == 0)
        print("PASS: Previously known apps are not counted twice")

        let expanded = History.next(
            previous: restored,
            sources: sources.union(["repo-c"]),
            identities: [newApps, ["a", "b", "existing-c"]],
            startedAt: date(86_403)
        )

        precondition(expanded.displayCount == nil)
        print("PASS: Newly added repository establishes baseline")

        let persisted = try JSONDecoder().decode(
            History.self,
            from: JSONEncoder().encode(tomorrow)
        )

        precondition(persisted == tomorrow)
        print("PASS: Refresh history survives encoding and decoding")

        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)

        try FileManager.default.createDirectory(
            at: folder,
            withIntermediateDirectories: true
        )

        defer {
            try? FileManager.default.removeItem(at: folder)
        }

        let legacy: [String: Any] = [
            "sources": ["repo-a"],
            "known": ["a", "b"],
            "today": ["a", "b"]
        ]

        try JSONSerialization.data(
            withJSONObject: legacy
        ).write(
            to: folder.appendingPathComponent(
                "catalogue-additions-v1.json"
            )
        )

        let migrated = History.load(directory: folder)

        precondition(migrated?.known == Set(["a", "b"]))
        precondition(migrated?.displayCount == nil)
        print("PASS: Legacy history migrated without inventing counts")

        let observed = History.observe(
            sources: ["repo-a"],
            identities: [["a", "b", "c"]],
            startedAt: date(1),
            directory: folder
        )

        precondition(observed?.displayCount == 1)
        precondition(History.load(directory: folder) == observed)

        print("PASS: Actual persisted refresh history")
        print("SUCCESS: All catalogue refresh tests passed")
    }
}
