import Foundation

/// One operation per key, with bounded concurrency and cancellable subscribers.
/// An abandoned operation keeps its slot until it actually exits.
actor ZagGamesRequests<Key: Hashable & Sendable, Value: Sendable> {
    private struct Job {
        let operation: @Sendable () async -> Value
        var waiters: [UUID: CheckedContinuation<Value?, Never>]
        var task: Task<Void, Never>?
    }

    private let limit: Int
    private var jobs: [Key: Job] = [:]
    private var order: [Key] = []
    private var running = 0
    init(limit: Int) {
        self.limit = limit
    }

    func run(_ key: Key, operation: @escaping @Sendable () async -> Value) async -> Value? {
        let subscriber = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else { continuation.resume(returning: nil); return }
                if jobs[key] != nil {
                    jobs[key]?.waiters[subscriber] = continuation
                } else {
                    jobs[key] = Job(operation: operation, waiters: [subscriber: continuation])
                    order.append(key)
                    startAvailable()
                }
            }
        } onCancel: {
            Task { await self.cancel(key, subscriber: subscriber) }
        }
    }

    private func startAvailable() {
        while running < limit, !order.isEmpty {
            let key = order.removeFirst()
            guard let job = jobs[key], !job.waiters.isEmpty else { continue }
            running += 1
            jobs[key]?.task = Task {
                let value = await job.operation()
                finish(key, value: value)
            }
        }
    }

    private func cancel(_ key: Key, subscriber: UUID) {
        guard let waiter = jobs[key]?.waiters.removeValue(forKey: subscriber) else { return }
        waiter.resume(returning: nil)
        guard jobs[key]?.waiters.isEmpty == true else { return }
        if let task = jobs[key]?.task {
            task.cancel()
        } else {
            jobs[key] = nil
            order.removeAll { $0 == key }
        }
    }

    private func finish(_ key: Key, value: Value) {
        running -= 1
        if Task.isCancelled, jobs[key]?.waiters.isEmpty == false {
            // A new subscriber joined while the cancelled operation unwound.
            jobs[key]?.task = nil
            order.append(key)
            startAvailable()
            return
        }
        let job = jobs.removeValue(forKey: key)
        if let job {
            for waiter in job.waiters.values { waiter.resume(returning: value) }
        }
        startAvailable()
    }
}
