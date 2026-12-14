#!/bin/bash
# Host platform wording: Mac, PC or neutral computer; never fragments.
set -euo pipefail
cd "$(dirname "$0")/.."
WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT
cat > "$WORK/stub.swift" <<'SWIFT'
enum ZagAppLanguage {
    static func localized(_ key: String) -> String { "L:" + key }
    static func template(_ key: String, arguments: [String]) -> String { "T:" + key + "|" + arguments.joined(separator: ",") }
}
SWIFT
cat > "$WORK/main.swift" <<'SWIFT'
func check(_ ok: Bool, _ label: String) { guard ok else { fatalError("FAIL: " + label) }; print("PASS: " + label) }
check(ZagHostComputer(platform: "macos") == .mac, "macOS Loader keeps Mac wording")
check(ZagHostComputer(platform: "windows") == .pc, "Windows Loader gets PC wording")
check(ZagHostComputer(platform: nil) == .computer, "an older Loader without the field gets neutral wording")
check(ZagHostComputer(platform: "MACOS") == .computer && ZagHostComputer(platform: "linux") == .computer,
      "unknown or altered values never claim a specific platform")
let host = ZagHostComputer.pc
check(host.localized(mac: "Use Pairing from This Mac", pc: "Use Pairing from This PC", computer: "Use Pairing from This Computer")
      == "L:Use Pairing from This PC", "a complete PC sentence is looked up as one catalogue key")
check(ZagHostComputer.computer.template(mac: "M {0}", pc: "P {0}", computer: "C {0}", arguments: ["iPad"]) == "T:C {0}|iPad",
      "templates keep their placeholder and argument")
print("SUCCESS: host computer wording checks passed")
SWIFT
swiftc -o "$WORK/test" "$WORK/stub.swift" Feather/Utilities/ZagHostComputer.swift "$WORK/main.swift"
"$WORK/test"
