import Foundation
import Combine

/// An event bridge to the existing RPPairing engine, not a pairing implementation.
@MainActor protocol ZagLaunchPairingService: AnyObject {
    var hasPairingRecord: Bool { get }
    var isBusy: Bool { get }
    var verificationEvents: AnyPublisher<ZagOnboardingPolicy.Verification, Never> { get }
    var setupSuccesses: AnyPublisher<Void, Never> { get }
    /// The saved record was removed (or its local cleanup began) while running.
    var recordRemovals: AnyPublisher<Void, Never> { get }
    func verify()
}

@MainActor final class ZagPairingLaunchCoordinator: ObservableObject {
    @Published private(set) var policy = ZagOnboardingPolicy()
    private let service: any ZagLaunchPairingService
    private let timeoutNanoseconds: UInt64
    private var verification: AnyCancellable?
    private var setup: AnyCancellable?
    private var removal: AnyCancellable?
    private var worker: Task<Void, Never>?
    private var deadline: Task<Void, Never>?
    private var lastServiceReachable = false
    private var sceneActive = true
    private var activeScenes = Set<UUID>()
    private var pendingSetupSuccess = false

    init(service: any ZagLaunchPairingService, timeoutNanoseconds: UInt64 = 15_000_000_000) {
        self.service = service
        self.timeoutNanoseconds = timeoutNanoseconds
        setup = service.setupSuccesses.sink { [weak self] in
            guard let self, !self.policy.isPairingVerified else { return }
            // A new authenticated native setup completion, never a replayed file/status.
            // Also repairs a rejected pairing from inside the main interface.
            self.stopWaiting()
            self.pendingSetupSuccess = true
            self.applySetupSuccessIfActive()
        }
        removal = service.recordRemovals.sink { [weak self] in
            guard let self, !self.service.hasPairingRecord else { return }
            self.stopWaiting()
            self.pendingSetupSuccess = false
            self.policy.pairingRemoved()
        }
    }

    /// Never replace the welcome/navigation hierarchy while iOS Settings is
    /// foregrounded. The native worker has already persisted the pairing.
    func setSceneActive(_ active: Bool) {
        sceneActive = active
        applySetupSuccessIfActive()
    }

    /// With several windows, the app counts as foreground while any of them is.
    func setScene(_ scene: UUID, active: Bool) {
        if active { activeScenes.insert(scene) } else { activeScenes.remove(scene) }
        setSceneActive(!activeScenes.isEmpty)
    }

    private func applySetupSuccessIfActive() {
        guard sceneActive, pendingSetupSuccess else { return }
        pendingSetupSuccess = false
        guard service.hasPairingRecord else { return }
        policy.setupSucceeded()
    }

    func startIfNeeded() {
        guard !policy.started else { return }
        let token = policy.beginIfNeeded(hasRecord: service.hasPairingRecord)
        if let token { check(token) }
    }

    func retry() {
        guard !pendingSetupSuccess, policy.status != .checking else { return }
        stopWaiting()
        if let token = policy.retry(hasRecord: service.hasPairingRecord) { check(token) }
    }

    /// Persist the edge across SwiftUI subscriptions. A refused connection
    /// is not availability, and replaying the same reachable state must not
    /// restart a failed check on every body update.
    func serviceReachabilityChanged(_ reachable: Bool) {
        guard reachable != lastServiceReachable else { return }
        lastServiceReachable = reachable
        guard reachable, policy.started, policy.isConnectionUnavailable else { return }
        retry()
    }

    func connectionAvailable() { serviceReachabilityChanged(true) }

    func skip() { pendingSetupSuccess = false; policy.skip(); stopWaiting() }
    func finishSplash() { policy.finishSplash() }
    func enqueue(_ url: URL) { policy.enqueue(url) }
    func takeURLs() -> [URL] { policy.takeURLs() }

    private func check(_ token: Int) {
        deadline = Task { [weak self, timeoutNanoseconds] in
            do { try await Task.sleep(nanoseconds: timeoutNanoseconds) } catch { return }
            self?.finish(.timedOut, token: token)
        }
        worker = Task { [weak self] in
            guard let self else { return }
            // Never overlap a native worker or adopt a previous check's late result.
            // The deadline covers waiting for transport as well as verification.
            while self.service.isBusy {
                do { try await Task.sleep(nanoseconds: 100_000_000) } catch { return }
            }
            guard !Task.isCancelled, self.policy.generation == token else { return }
            guard self.service.hasPairingRecord else {
                self.stopWaiting()
                self.policy.pairingRemoved()
                return
            }
            self.verification = self.service.verificationEvents.sink { [weak self] result in
                self?.finish(result, token: token)
            }
            self.service.verify()
        }
    }

    private func finish(_ result: ZagOnboardingPolicy.Verification, token: Int) {
        guard policy.generation == token, policy.status == .checking else { return }
        policy.receive(result, generation: token)
        stopWaiting()
    }

    private func stopWaiting() {
        verification = nil
        worker?.cancel()
        worker = nil
        deadline?.cancel()
        deadline = nil
    }
}
