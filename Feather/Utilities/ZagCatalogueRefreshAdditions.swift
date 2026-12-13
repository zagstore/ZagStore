import Foundation

/// Presentation-only history of newly discovered catalogue identities.
struct ZagCatalogueRefreshAdditions: Codable, Equatable, Sendable {
    var sources: Set<String>
    var known: Set<String>
    var latestStartedAt: Date
    var latestAddedCount: Int?
    var lastPositiveCount: Int?

    var displayCount: Int? {
        lastPositiveCount ?? latestAddedCount
    }

    var isPreviousPositiveResult: Bool {
        latestAddedCount == 0 && lastPositiveCount != nil
    }

    static func next(
        previous: Self?,
        sources: Set<String>,
        identities: [Set<String>],
        startedAt: Date
    ) -> Self {
        let current = identities.reduce(into: Set<String>()) {
            $0.formUnion($1)
        }

        guard var state = previous else {
            return Self(
                sources: sources,
                known: current,
                latestStartedAt: startedAt,
                latestAddedCount: nil,
                lastPositiveCount: nil
            )
        }

        // An older refresh must never replace a newer snapshot.
        guard startedAt > state.latestStartedAt else {
            return state
        }

        if state.sources != sources {
            // Adding a repository establishes a baseline. Its entire
            // existing catalogue is not a batch of newly published apps.
            state.latestAddedCount = nil
            state.lastPositiveCount = nil
        } else {
            let added = current.subtracting(state.known).count

            state.latestAddedCount = added

            if added > 0 {
                state.lastPositiveCount = added
            }
        }

        state.known.formUnion(current)
        state.sources = sources
        state.latestStartedAt = startedAt

        return state
    }

    private struct LegacyBaseline: Decodable {
        let sources: Set<String>
        let known: Set<String>
    }

    private static func storageRoot() -> URL? {
        guard let directory = try? FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        ) else { return nil }

        return directory.appendingPathComponent(
            "ZagStore",
            isDirectory: true
        )
    }

    static func load(directory: URL? = nil) -> Self? {
        guard let root = directory ?? storageRoot() else {
            return nil
        }

        let current = root.appendingPathComponent(
            "catalogue-refresh-additions-v2.json"
        )

        if FileManager.default.fileExists(atPath: current.path) {
            guard let data = try? Data(contentsOf: current) else {
                return nil
            }
            return try? JSONDecoder().decode(Self.self, from: data)
        }

        // Preserve the old known identities, but do not pretend that
        // a historical daily total was one particular refresh.
        let legacy = root.appendingPathComponent(
            "catalogue-additions-v1.json"
        )

        guard let data = try? Data(contentsOf: legacy),
              let old = try? JSONDecoder().decode(
                  LegacyBaseline.self,
                  from: data
              ) else { return nil }

        return Self(
            sources: old.sources,
            known: old.known,
            latestStartedAt: .distantPast,
            latestAddedCount: nil,
            lastPositiveCount: nil
        )
    }

    static func observe(
        sources: Set<String>,
        identities: [Set<String>],
        startedAt: Date,
        directory: URL? = nil
    ) -> Self? {
        guard !Task.isCancelled,
              let root = directory ?? storageRoot() else {
            return nil
        }

        do {
            let state = next(
                previous: load(directory: root),
                sources: sources,
                identities: identities,
                startedAt: startedAt
            )

            try FileManager.default.createDirectory(
                at: root,
                withIntermediateDirectories: true
            )

            guard !Task.isCancelled else { return nil }

            try JSONEncoder().encode(state).write(
                to: root.appendingPathComponent(
                    "catalogue-refresh-additions-v2.json"
                ),
                options: .atomic
            )

            return state
        } catch {
            return nil
        }
    }
}
