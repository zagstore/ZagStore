import ExtensionFoundation
import ExtensionKit
import SwiftUI

final class Boundary: NSObject, LabBoundary {
    func check(_ path: String, reply: @escaping (Int32, Bool, Bool, Bool) -> Void) {
        guard path.hasSuffix("/lab-control"), path.hasPrefix("/"), path.count < 512,
              Bundle.main.bundleIdentifier == Fixture.parent + ".Runner"
        else { reply(getpid(), false, false, false); return }
        let fd = open(path, O_RDONLY)
        let blocked = fd == -1 && (errno == EPERM || errno == EACCES)
        if fd >= 0 { close(fd) }
        reply(getpid(), blocked, Fixture.denied(Fixture.password), Fixture.denied(Fixture.key))
    }
}

@main struct Runner: AppExtension {
    var configuration: AppExtensionSceneConfiguration {
        AppExtensionSceneConfiguration(PrimitiveAppExtensionScene(id: "Guest") {
            Guest()
        } onConnection: { connection in
            connection.exportedInterface = NSXPCInterface(with: LabBoundary.self)
            connection.exportedObject = Boundary()
            connection.resume()
            return true
        })
    }
}

struct Guest: UIViewControllerRepresentable {
    // Never load an IPC-supplied path or unload an image with live Swift types.
    static let image = dlopen(Bundle.main.bundleURL.deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Frameworks/ZagGuestProbe.dylib").path,
        RTLD_NOW | RTLD_LOCAL)
    func makeUIViewController(context: Context) -> UIViewController {
        guard let image = Self.image, let entry = dlsym(image, "ZagProbeScene") else {
            let vc = UIViewController()
            let label = UILabel()
            label.text = Self.image == nil ? "Guest load failed" : "Guest entry missing"
            vc.view = label
            return vc
        }
        let launch = unsafeBitCast(entry, to: (@convention(c) () -> UnsafeMutableRawPointer).self)
        return Unmanaged<UIViewController>.fromOpaque(launch()).takeRetainedValue()
    }
    func updateUIViewController(_ vc: UIViewController, context: Context) {}
}
