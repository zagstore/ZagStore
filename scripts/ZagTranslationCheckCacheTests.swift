import Foundation
@main struct Tests {
    static func main() {
        var cache = ZagTranslationCheckCache()
        func check(_ label: String, _ actual: Bool) { precondition(actual, label); print("PASS: \(label)") }
        check("Cold start immediately checks", cache.begin("bg", force: false, uptime: 100))
        check("Immediate Settings visit uses cache", !cache.begin("bg", force: false, uptime: 100))
        check("Five-minute window retained", !cache.begin("bg", force: false, uptime: 399.99))
        check("Five-minute boundary rechecks", cache.begin("bg", force: false, uptime: 400))
        check("Other languages independently checked", cache.begin("de", force: false, uptime: 400))
        check("Manual check bypasses cache", cache.begin("bg", force: true, uptime: 401))
        cache.cancel("bg")
        check("Cancelled check can retry", cache.begin("bg", force: false, uptime: 402))
        check("Uptime reset cannot suppress checks", cache.begin("bg", force: false, uptime: 1))
        var restarted = ZagTranslationCheckCache()
        check("New process does not inherit cache", restarted.begin("bg", force: false, uptime: 403))
    }
}
