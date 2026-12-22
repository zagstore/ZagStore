import SwiftUI

// Linked only into the real executable alongside its ordinary SwiftUI @main.
// An extension scene already owns its run loop, so use a separate view entry.
@_cdecl("ZagProbeScene")
@MainActor public func probeScene() -> UnsafeMutableRawPointer {
    let controller = UIHostingController(rootView: ProbeView())
    return Unmanaged.passRetained(controller as UIViewController).toOpaque()
}
