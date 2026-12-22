import SwiftUI
import ExtensionKit
import ExtensionFoundation

@available(iOS 26, *)
extension AppExtensionPoint {
    @Definition static var runner: AppExtensionPoint {
        Name("GuestRunner")
        Scope(restriction: .application)
        UserInterface(true)
    }
}

@main struct Lab: App {
    var body: some Scene {
        WindowGroup {
            if #available(iOS 26, *) { LabView() }
            else { Text("Embedded execution requires iOS 26. Use the standalone host.") }
        }
    }
}

@available(iOS 26, *)
struct LabView: View {
    @State private var status = "Ready"
    @State private var runner: AppExtensionIdentity?
    @State private var monitor: AppExtensionPoint.Monitor?
    var body: some View {
        VStack {
            Text("Zag Lab · Parent \(getpid())").font(.headline)
            Text(status).font(.caption).accessibilityIdentifier("status")
            if let runner {
                Remote(identity: runner, status: $status)
                Button("Return to lab") { self.runner = nil }
            } else {
                Button("Launch Guest Probe") {
                    Task {
                        do {
                            guard try Fixture.prepare() else { status = "Parent controls failed"; return }
                            status = "Looking for runner"
                            let point = AppExtensionPoint.runner
                            let m = try await AppExtensionPoint.Monitor(appExtensionPoint: point)
                            monitor = m
                            for _ in 0..<30 {
                                if let identity = m.identities.first(where: { $0.bundleIdentifier == Fixture.parent + ".Runner" }) {
                                    runner = identity
                                    status = "Starting runner"
                                    return
                                }
                                try await Task.sleep(for: .milliseconds(100))
                            }
                            status = "Runner unavailable · \(point.id)"
                        } catch { status = "Discovery failed · \((error as NSError).code)" }
                    }
                }.buttonStyle(.borderedProminent)
            }
        }
        .onChange(of: status) { value in
            let report = URL.documentsDirectory.appendingPathComponent("lab-status.txt")
            try? "Parent \(getpid()) · \(value)".write(to: report, atomically: true, encoding: .utf8)
        }
    }
}

@available(iOS 26, *)
struct Remote: UIViewControllerRepresentable {
    let identity: AppExtensionIdentity
    @Binding var status: String
    func makeCoordinator() -> Coordinator { Coordinator($status) }
    func makeUIViewController(context: Context) -> EXHostViewController {
        let vc = EXHostViewController()
        vc.delegate = context.coordinator
        vc.configuration = .init(appExtension: identity, sceneID: "Guest")
        return vc
    }
    func updateUIViewController(_ vc: EXHostViewController, context: Context) {}
    static func dismantleUIViewController(_ vc: EXHostViewController, coordinator: Coordinator) {
        vc.delegate = nil
        coordinator.link?.invalidate()
        vc.configuration = nil
    }
    @MainActor final class Coordinator: NSObject, EXHostViewControllerDelegate {
        var link: NSXPCConnection?
        let status: Binding<String>
        init(_ status: Binding<String>) { self.status = status }
        func hostViewControllerDidActivate(_ vc: EXHostViewController) {
            do {
                let c = try vc.makeXPCConnection()
                link = c
                c.remoteObjectInterface = NSXPCInterface(with: LabBoundary.self)
                c.resume()
                let proxy = c.remoteObjectProxyWithErrorHandler { [weak self] _ in
                    Task { @MainActor in self?.status.wrappedValue = "Boundary check failed" }
                } as? LabBoundary
                proxy?.check(Fixture.file.path) { [weak self] pid, file, password, key in
                    Task { @MainActor in
                        self?.status.wrappedValue = "Child \(pid) · separate \(pid != getpid()) · denied file \(file) password \(password) key \(key)"
                    }
                }
            } catch { status.wrappedValue = "Connection failed" }
        }
        func hostViewControllerWillDeactivate(_ vc: EXHostViewController, error: Error?) {
            status.wrappedValue = error == nil ? "Runner ended" : "Runner stopped · \((error! as NSError).code)"
        }
    }
}
