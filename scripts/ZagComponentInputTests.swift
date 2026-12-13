import Foundation

@main struct ZagComponentInputTests {
    static func main() throws {
        func bytes(_ n: UInt64, _ width: Int = 4, big: Bool = false) -> Data {
            Data((0..<width).map { i in UInt8(truncatingIfNeeded: n >> (8 * (big ? width - 1 - i : i))) })
        }
        func thin(_ requested: [String: Any]?, subtype: UInt64 = 0, derOnly: Bool = false) throws -> Data {
            let header = [UInt64(0xfeedfacf), 0x0100000c, subtype, 2, requested == nil && !derOnly ? 0 : 1, requested == nil && !derOnly ? 0 : 16, 0, 0].reduce(into: Data()) { $0.append(bytes($1)) }
            if requested == nil && !derOnly { return header }
            let content = derOnly ? Data([0x31, 0]) : try PropertyListSerialization.data(fromPropertyList: requested!, format: .xml, options: 0)
            let blob = bytes(derOnly ? 0xfade7172 : 0xfade7171, big: true) + bytes(UInt64(content.count + 8), big: true) + content
            let superblob = [UInt64(0xfade0cc0), UInt64(blob.count + 20), 1, derOnly ? 7 : 5, 20].reduce(into: Data()) { $0.append(bytes($1, big: true)) } + blob
            return header + [UInt64(0x1d), 16, 48, UInt64(superblob.count)].reduce(into: Data()) { $0.append(bytes($1)) } + superblob
        }
        func fat(_ slices: [Data], wide: Bool = false, big: Bool = true) -> Data {
            let stride = wide ? 32 : 20
            var result = bytes(wide ? 0xcafebabf : 0xcafebabe, big: big) + bytes(UInt64(slices.count), big: big)
            var offset = 8 + stride * slices.count
            for slice in slices {
                result.append(bytes(0x0100000c, big: big))
                let subtype = slice[8..<12].enumerated().reduce(UInt64(0)) { $0 | UInt64($1.element) << (8 * $1.offset) }
                result.append(bytes(subtype, big: big))
                result.append(bytes(UInt64(offset), wide ? 8 : 4, big: big))
                result.append(bytes(UInt64(slice.count), wide ? 8 : 4, big: big))
                result.append(bytes(0, big: big))
                if wide { result.append(bytes(0, big: big)) }
                offset += slice.count
            }
            for slice in slices { result.append(slice) }
            return result
        }
        func check(_ label: String, _ data: Data, _ expected: [String: Any]) throws {
            let actual = try ZagMachOSignatureInspector.preSigningEntitlements(data)
            precondition(NSDictionary(dictionary: actual).isEqual(to: expected), label)
            print("PASS: " + label)
        }
        func reject(_ label: String, _ data: Data, _ expected: ZagMachOSignatureInspector.InputInspectionError) throws {
            do { _ = try ZagMachOSignatureInspector.preSigningEntitlements(data); fatalError("Accepted " + label) }
            catch let error as ZagMachOSignatureInspector.InputInspectionError { precondition(error == expected, "\(label): \(error)"); print("PASS: " + label) }
        }
        let ent: [String: Any] = ["application-identifier": "OLDTEAM.example.app", "keychain-access-groups": ["OLDTEAM.example.app"]]
        let a = try thin(ent), b = try thin(ent, subtype: 2)
        try check("Thin signed input", a, ent)
        try check("Structurally valid unsigned input", thin(nil), [:])
        try check("Fat32 arm64 and arm64e", fat([a,b]), ent)
        try check("Fat64 arm64 and arm64e", fat([a,b], wide: true), ent)
        try check("Swapped FAT32", fat([a,b], big: false), ent)
        try check("Swapped FAT64", fat([a,b], wide: true, big: false), ent)
        try reject("Different slice entitlements rejected", fat([a,try thin(["get-task-allow": true], subtype: 2)]), .inconsistentSlices)
        try reject("DER-only input rejected", thin(nil, derOnly: true), .unsupportedEntitlements)
        try reject("Truncated slice rejected", Data(fat([a,b]).dropLast()), .malformedBinary)
        var broken = a; broken.replaceSubrange(40..<44, with: bytes(0xffffffff))
        try reject("Out of range signature rejected", broken, .malformedSignature)
        var overlap = fat([a,b]); overlap.replaceSubrange(36..<40, with: bytes(48, big: true))
        try reject("Overlapping slices rejected", overlap, .malformedBinary)
        try reject("Unknown format rejected", Data([1,2,3,4]), .unsupportedBinary)
        // The original strict inspector must continue to reject unsigned inputs.
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try thin(nil).write(to: url)
        do { _ = try ZagMachOSignatureInspector.entitlements(at: url); fatalError("Strict inspector accepted unsigned input") }
        catch ZagMachOSignatureInspector.InspectionError.malformedSignature { print("PASS: Strict verification unchanged") }
    }
}
