// Zag Loader tvOS install test: a single static screen, no network, no storage.
import SwiftUI

@main
struct ZagTVFixture: App {
    var body: some Scene {
        WindowGroup {
            VStack(spacing: 24) {
                Text("Zag Loader").font(.largeTitle).bold()
                Text("Native tvOS installation test")
            }
        }
    }
}
