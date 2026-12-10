import Foundation
@main struct ZagTrollStorePreferenceTests {
    static func main() {
        var count = 0
        for enabled in [false, true] {
            for signed in [false, true] {
                for knownInstalled in [false, true] {
                    precondition(ZagTrollStorePreference.allowsHandoff(enabled: enabled, signed: signed, knownInstalled: knownInstalled) == (enabled && !signed && !knownInstalled))
                    count += 1
                }
            }
        }
        print("PASS: \(count)/8 explicit handoff policy combinations")
    }
}
