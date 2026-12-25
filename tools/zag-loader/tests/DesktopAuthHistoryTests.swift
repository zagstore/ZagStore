import Foundation

@main
enum DesktopAuthHistoryTests {
    static func object(_ json: String) -> [String: Any] {
        try! JSONSerialization.jsonObject(with: Data(json.utf8)) as! [String: Any]
    }

    static func main() {
        // A retry decision and outcome, as desktop.py records them.
        precondition(DesktopAuthHistory.line(object(#"{"type":"auth_timeline","phase":"developer_retry_scheduled","t":812,"operation":"list-teams","status":503,"retry_after":"absent","delay":10}"#))
            == "+812 ms developer_retry_scheduled status=503 operation=list-teams delay=10 retry_after=absent")
        precondition(DesktopAuthHistory.line(object(#"{"type":"auth_timeline","phase":"developer_retry_outcome","t":9000,"operation":"apptokens","outcome":"succeeded"}"#))
            == "+9000 ms developer_retry_outcome operation=apptokens outcome=succeeded")
        precondition(DesktopAuthHistory.line(object(#"{"type":"auth_timeline","phase":"apple_rejected","t":5,"stage":"Apple developer session","trace":"apptokens 200 (text/xml, 9 B) > developer-services 503 (text/html, 0 B)"}"#))
            == "+5 ms apple_rejected trace=apptokens 200 (text/xml, 9 B) > developer-services 503 (text/html, 0 B) stage=\u{201C}Apple developer session\u{201D}")
        precondition(DesktopAuthHistory.line(object(#"{"type":"auth_timeline","phase":"keychain_access","t":7,"operation":"delete-session","keychain":"removed"}"#))
            == "+7 ms keychain_access operation=delete-session keychain=removed")
        precondition(DesktopAuthHistory.line(object(#"{"type":"auth_timeline","phase":"keychain_access","t":7,"keychain":"TOKEN"}"#)) == nil)
        // Unknown fields, secrets and malformed values drop the whole event.
        for bad in [#"{"type":"auth_timeline","phase":"apple_rejected","t":5,"password":"hunter2"}"#,
                    #"{"type":"auth_timeline","phase":"apple_rejected","t":5,"token":"TOKEN"}"#,
                    #"{"type":"auth_timeline","phase":"apple_rejected","t":5,"code":"123456"}"#,
                    #"{"type":"auth_timeline","phase":"apple_status","t":5,"message":"call 1234567890"}"#,
                    #"{"type":"auth_timeline","phase":"apple_status","t":5,"message":"mail jane@example.com"}"#,
                    #"{"type":"auth_timeline","phase":"apple_rejected","t":5,"stage":"Anything else"}"#,
                    #"{"type":"auth_timeline","phase":"apple_rejected","t":5,"trace":"lookup 200\nsecret"}"#,
                    #"{"type":"auth_timeline","phase":"Bad Phase","t":5}"#,
                    #"{"type":"error","phase":"x","t":5}"#,
                    #"{"type":"auth_timeline","phase":"developer_retry_scheduled","t":5,"delay":121}"#,
                    #"{"type":"auth_timeline","phase":"developer_retry_outcome","t":5,"outcome":"retried"}"#] {
            precondition(DesktopAuthHistory.line(object(bad)) == nil, bad)
        }
        // History lines carry their time and run tag; live lines may not.
        let stored = #"{"type":"auth_timeline","phase":"apple_signed_in","t":40,"at":"2026-12-25T00:14:33Z","run":"a086b692"}"#
        precondition(DesktopAuthHistory.line(object(stored)) == nil)
        precondition(DesktopAuthHistory.line(object(stored), history: true) == "2026-12-25T00:14:33Z [a086b692] +40 ms apple_signed_in")
        precondition(DesktopAuthHistory.line(object(#"{"type":"auth_timeline","phase":"apple_signed_in","t":40,"at":"yesterday","run":"a086b692"}"#), history: true) == nil)
        // The history file: damaged lines are skipped, the newest kept, oldest first.
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try! FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("auth-history.jsonl")
        var lines = ["not json", #"{"type":"auth_timeline","phase":"apple_rejected","t":1,"at":"2026-12-25T00:00:00Z","run":"00000000","token":"x"}"#]
        for index in 0..<(DesktopAuthHistory.historyLines + 5) {
            lines.append(#"{"type":"auth_timeline","phase":"apple_signed_in","t":\#(index),"at":"2026-12-25T00:00:00Z","run":"0000abcd"}"#)
        }
        try! lines.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
        let shown = DesktopAuthHistory.historyText(at: file).split(separator: "\n")
        precondition(shown.count == DesktopAuthHistory.historyLines)
        precondition(shown.first == "2026-12-25T00:00:00Z [0000abcd] +5 ms apple_signed_in")
        precondition(!shown.contains(where: { $0.contains("token") }))
        precondition(DesktopAuthHistory.historyText(at: directory.appendingPathComponent("missing.jsonl")) == "")
        print("PASS: authentication diagnostics match Windows")
    }
}
