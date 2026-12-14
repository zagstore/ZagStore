import Foundation
import CryptoKit

/// Read-only inspection of the entitlement blob inside a thin, 64-bit Mach-O.
/// This is NOT cryptographic code-signature verification. Unsupported binaries
/// and malformed signatures fail closed.
enum ZagMachOSignatureInspector {
    enum InspectionError: Error {
        case unsupportedFormat
        case malformedSignature
        case missingEntitlements
    }

    static func entitlements(at executable: URL) throws -> [String: Any] {
        let data = try Data(contentsOf: executable, options: .mappedIfSafe)
        func number(_ offset: Int, bigEndian: Bool = false) throws -> UInt32 {
            guard offset >= 0, offset <= data.count - 4 else {
                throw InspectionError.malformedSignature
            }
            let bytes = [UInt8](data[offset..<(offset + 4)])
            if bigEndian {
                return bytes.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
            }
            return bytes.reversed().reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        }

        // MH_MAGIC_64 in little-endian on iOS; fat binaries are deliberately
        // unsupported until slice selection is implemented and tested.
        guard try number(0) == 0xfeedfacf else {
            throw InspectionError.unsupportedFormat
        }
        let commandCount = Int(try number(16))
        let commandBytes = Int(try number(20))
        guard commandCount <= 4096, commandBytes <= data.count - 32 else {
            throw InspectionError.malformedSignature
        }
        let commandsEnd = 32 + commandBytes
        var cursor = 32
        var signatureOffset: Int?
        var signatureLength: Int?
        for _ in 0..<commandCount {
            guard cursor <= commandsEnd - 8 else {
                throw InspectionError.malformedSignature
            }
            let command = try number(cursor)
            let length = Int(try number(cursor + 4))
            guard length >= 8, length <= commandsEnd - cursor else {
                throw InspectionError.malformedSignature
            }
            if command == 0x1d { // LC_CODE_SIGNATURE
                guard length >= 16, signatureOffset == nil else {
                    throw InspectionError.malformedSignature
                }
                signatureOffset = Int(try number(cursor + 8))
                signatureLength = Int(try number(cursor + 12))
            }
            cursor += length
        }
        guard let offset = signatureOffset, let length = signatureLength,
              offset >= 0, length >= 12, offset <= data.count - length else {
            throw InspectionError.malformedSignature
        }

        // Embedded signature SuperBlob, CSMAGIC_EMBEDDED_SIGNATURE.
        guard try number(offset, bigEndian: true) == 0xfade0cc0,
              Int(try number(offset + 4, bigEndian: true)) <= length else {
            throw InspectionError.malformedSignature
        }
        let totalLength = Int(try number(offset + 4, bigEndian: true))
        let count = Int(try number(offset + 8, bigEndian: true))
        guard count <= 1024, count <= (totalLength - 12) / 8 else {
            throw InspectionError.malformedSignature
        }
        var result: [String: Any]?
        for index in 0..<count {
            let entry = offset + 12 + index * 8
            let type = try number(entry, bigEndian: true)
            let relativeOffset = Int(try number(entry + 4, bigEndian: true))
            guard relativeOffset >= 12, relativeOffset <= totalLength - 8 else {
                throw InspectionError.malformedSignature
            }
            let blob = offset + relativeOffset
            let blobLength = Int(try number(blob + 4, bigEndian: true))
            guard blobLength >= 8, blobLength <= totalLength - relativeOffset else {
                throw InspectionError.malformedSignature
            }
            if type == 5 { // CSSLOT_ENTITLEMENTS (XML)
                guard result == nil, try number(blob, bigEndian: true) == 0xfade7171 else {
                    throw InspectionError.malformedSignature
                }
                let payload = data.subdata(in: (blob + 8)..<(blob + blobLength))
                guard let plist = try PropertyListSerialization.propertyList(
                    from: payload, options: [], format: nil
                ) as? [String: Any] else {
                    throw InspectionError.malformedSignature
                }
                result = plist
            }
        }
        guard let result else { throw InspectionError.missingEntitlements }
        return result
    }

    /// Inspection for an input that is about to be re-signed, not proof of
    /// a valid existing signature. Do not use for installed-code verification.
    enum InputInspectionError: String, LocalizedError {
        case unsupportedBinary = "Unsupported Mach-O format"
        case malformedBinary = "Malformed Mach-O header or slice table"
        case malformedSignature = "Malformed embedded code signature"
        case unsupportedEntitlements = "DER-only entitlements cannot be inspected"
        case inconsistentSlices = "Executable slices request different entitlements"
        var errorDescription: String? { rawValue }
    }

    static func preSigningEntitlements(at executable: URL) throws -> [String: Any] {
        try preSigningEntitlements(Data(contentsOf: executable, options: .mappedIfSafe))
    }

    static func preSigningEntitlements(_ data: Data) throws -> [String: Any] {
        typealias Failure = InputInspectionError
        func number(_ offset: Int, _ width: Int, big: Bool, within range: Range<Int>) throws -> UInt64 {
            guard offset >= range.lowerBound, offset <= range.upperBound - width else { throw Failure.malformedBinary }
            var value: UInt64 = 0
            for i in 0..<width {
                let index = big ? offset + i : offset + width - 1 - i
                value = (value << 8) | UInt64(data[data.startIndex + index])
            }
            return value
        }
        let whole = 0..<data.count
        let magic = try number(0, 4, big: true, within: whole)
        var slices: [Range<Int>] = []
        switch magic {
        case 0xcafebabe, 0xbebafeca, 0xcafebabf, 0xbfbafeca:
            let big = magic == 0xcafebabe || magic == 0xcafebabf
            let fat64 = magic == 0xcafebabf || magic == 0xbfbafeca
            let stride = fat64 ? 32 : 20
            let count = Int(try number(4, 4, big: big, within: whole))
            guard count > 0, count <= 64, count <= (data.count - 8) / stride else { throw Failure.malformedBinary }
            let tableEnd = 8 + count * stride
            for i in 0..<count {
                let entry = 8 + i * stride
                let cpu = try number(entry, 4, big: big, within: whole)
                let subtype = try number(entry + 4, 4, big: big, within: whole)
                let rawOffset = try number(entry + 8, fat64 ? 8 : 4, big: big, within: whole)
                let rawSize = try number(entry + (fat64 ? 16 : 12), fat64 ? 8 : 4, big: big, within: whole)
                guard let offset = Int(exactly: rawOffset), let size = Int(exactly: rawSize),
                      offset >= tableEnd, size >= 32, offset <= data.count, size <= data.count - offset else { throw Failure.malformedBinary }
                let slice = offset..<(offset + size)
                guard !slices.contains(where: { $0.overlaps(slice) }),
                      try number(offset + 4, 4, big: false, within: slice) == cpu,
                      try number(offset + 8, 4, big: false, within: slice) == subtype else { throw Failure.malformedBinary }
                slices.append(slice)
            }
        case 0xcffaedfe:
            slices = [whole]
        default:
            throw Failure.unsupportedBinary
        }

        func inspect(_ slice: Range<Int>) throws -> [String: Any] {
            let base = slice.lowerBound
            guard slice.count >= 32, try number(base, 4, big: false, within: slice) == 0xfeedfacf else { throw Failure.unsupportedBinary }
            func le(_ p: Int) throws -> Int { Int(try number(p, 4, big: false, within: slice)) }
            func be(_ p: Int) throws -> Int { Int(try number(p, 4, big: true, within: slice)) }
            let count = try le(base + 16), bytes = try le(base + 20)
            guard count <= 4096, bytes <= slice.count - 32, count <= bytes / 8 else { throw Failure.malformedBinary }
            let end = base + 32 + bytes
            var cursor = base + 32
            var signature: (Int, Int)?
            for _ in 0..<count {
                guard cursor <= end - 8 else { throw Failure.malformedBinary }
                let cmd = try le(cursor), size = try le(cursor + 4)
                guard size >= 8, size % 8 == 0, size <= end - cursor else { throw Failure.malformedBinary }
                if cmd == 0x1d {
                    guard size == 16, signature == nil else { throw Failure.malformedSignature }
                    signature = (try le(cursor + 8), try le(cursor + 12))
                }
                cursor += size
            }
            guard cursor == end else { throw Failure.malformedBinary }
            // A structurally valid unsigned input requests no old entitlements.
            // The certificate policy still supplies only profile-authorised ones.
            guard let (relative, length) = signature else { return [:] }
            guard relative >= end - base, length >= 12,
                  relative <= slice.count, length <= slice.count - relative else { throw Failure.malformedSignature }
            let start = base + relative
            guard try be(start) == 0xfade0cc0 else { throw Failure.malformedSignature }
            let total = try be(start + 4), slots = try be(start + 8)
            guard total >= 12, total <= length, slots <= 1024, slots <= (total - 12) / 8 else { throw Failure.malformedSignature }
            let tableEnd = 12 + slots * 8
            var seen = Set<Int>()
            var ranges: [Range<Int>] = []
            var xml: [String: Any]?
            var hasDER = false
            for i in 0..<slots {
                let entry = start + 12 + i * 8
                let type = try be(entry), rel = try be(entry + 4)
                guard seen.insert(type).inserted, rel >= tableEnd, rel <= total - 8 else { throw Failure.malformedSignature }
                let blob = start + rel, size = try be(blob + 4)
                guard size >= 8, size <= total - rel else { throw Failure.malformedSignature }
                let range = blob..<(blob + size)
                guard !ranges.contains(where: { $0.overlaps(range) }) else { throw Failure.malformedSignature }
                ranges.append(range)
                if type == 7 {
                    guard try be(blob) == 0xfade7172, size > 8 else { throw Failure.malformedSignature }
                    hasDER = true
                }
                if type == 5 {
                    guard try be(blob) == 0xfade7171, size > 8 else { throw Failure.malformedSignature }
                    let payload = data.subdata(in: (data.startIndex + blob + 8)..<(data.startIndex + blob + size))
                    guard let value = (try? PropertyListSerialization.propertyList(from: payload, options: [], format: nil)) as? [String: Any] else { throw Failure.malformedSignature }
                    xml = value
                }
            }
            if hasDER && xml == nil { throw Failure.unsupportedEntitlements }
            return xml ?? [:]
        }
        var requested: [String: Any]?
        for slice in slices {
            let result = try inspect(slice)
            if let previous = requested {
                guard NSDictionary(dictionary: previous).isEqual(to: result) else { throw Failure.inconsistentSlices }
            } else { requested = result }
        }
        guard let requested else { throw Failure.malformedBinary }
        return requested
    }

    /// Diagnostic integrity check for thin arm64 CodeDirectory SHA-256 code pages.
    /// This does NOT authenticate the CodeDirectory, CMS, certificates, special
    /// slots, nested code or resource seal, and never authorizes installation.
    static func inspectCodePageHashes(at executable: URL) throws -> String {
        var stage = "Mach-O header"
        do {
        let data = try Data(contentsOf: executable, options: .mappedIfSafe)
        func le32(_ p: Int) throws -> Int {
            guard p >= 0, p <= data.count - 4 else { throw InspectionError.malformedSignature }
            return Int(data[p]) | (Int(data[p+1]) << 8) |
                (Int(data[p+2]) << 16) | (Int(data[p+3]) << 24)
        }
        func be32(_ p: Int) throws -> Int {
            guard p >= 0, p <= data.count - 4 else { throw InspectionError.malformedSignature }
            return (Int(data[p]) << 24) | (Int(data[p+1]) << 16) |
                (Int(data[p+2]) << 8) | Int(data[p+3])
        }
        guard try le32(0) == 0xfeedfacf else { throw InspectionError.unsupportedFormat }
        stage = "Mach-O load commands"
        let ncmds = try le32(16), sizeofcmds = try le32(20)
        guard ncmds <= 4096, sizeofcmds <= data.count - 32 else {
            throw InspectionError.malformedSignature
        }
        let end = 32 + sizeofcmds
        var cursor = 32
        var signature: (Int, Int)?
        for _ in 0..<ncmds {
            guard cursor <= end - 8 else { throw InspectionError.malformedSignature }
            let cmd = try le32(cursor), size = try le32(cursor + 4)
            guard size >= 8, size <= end - cursor else { throw InspectionError.malformedSignature }
            if cmd == 0x1d {
                guard size >= 16, signature == nil else { throw InspectionError.malformedSignature }
                signature = (try le32(cursor + 8), try le32(cursor + 12))
            }
            cursor += size
        }
        stage = "embedded signature SuperBlob"
        guard let (offset, length) = signature, length >= 12,
              offset >= 0, offset <= data.count - length,
              try be32(offset) == 0xfade0cc0 else {
            throw InspectionError.malformedSignature
        }
        let total = try be32(offset + 4), count = try be32(offset + 8)
        guard total >= 12, total <= length, count <= 1024,
              count <= (total - 12) / 8 else { throw InspectionError.malformedSignature }
        stage = "CodeDirectory lookup"
        var cd: (Int, Int)?
        for i in 0..<count {
            let entry = offset + 12 + i * 8
            let type = try be32(entry), relative = try be32(entry + 4)
            guard relative >= 12, relative <= total - 8 else {
                throw InspectionError.malformedSignature
            }
            let blob = offset + relative, blobLength = try be32(blob + 4)
            guard blobLength >= 8, blobLength <= total - relative else {
                throw InspectionError.malformedSignature
            }
            if type == 0 {
                guard cd == nil, try be32(blob) == 0xfade0c02 else {
                    throw InspectionError.malformedSignature
                }
                cd = (blob, blobLength)
            }
        }
        guard let (base, size) = cd, size >= 44 else {
            throw InspectionError.malformedSignature
        }
        stage = "CodeDirectory fields"
        let hashOffset = try be32(base + 16)
        let specialSlots = try be32(base + 24)
        let codeSlots = try be32(base + 28)
        let codeLimit = try be32(base + 32)
        let hashSize = Int(data[base + 36])
        let hashType = data[base + 37]
        let pageExponent = Int(data[base + 39])
        guard pageExponent >= 0, pageExponent <= 30 else {
            return "UNVERIFIED — CodeDirectory page exponent: \(pageExponent)"
        }
        let pageSize = 1 << pageExponent
        let fieldSummary = "hashType=\(hashType), hashSize=\(hashSize), pageExponent=\(pageExponent), codeSlots=\(codeSlots), specialSlots=\(specialSlots), codeLimit=\(codeLimit), signatureOffset=\(offset), hashOffset=\(hashOffset), directorySize=\(size)"
        guard ((hashType == 1 && hashSize == 20) || (hashType == 2 && hashSize == 32)),
              (pageExponent == 12 || pageExponent == 14),
              codeSlots > 0, codeSlots <= 100000,
              specialSlots <= 1024,
              hashOffset >= specialSlots * hashSize,
              hashOffset <= size,
              codeSlots <= (size - hashOffset) / hashSize,
              codeLimit <= offset,
              (codeLimit + pageSize - 1) / pageSize == codeSlots else {
            return ZagAppLanguage.localized("UNVERIFIED — CodeDirectory fields: ") + fieldSummary
        }
        stage = "code-page hash comparison"
        for i in 0..<codeSlots {
            let start = i * pageSize
            let finish = min(start + pageSize, codeLimit)
            let page = data[start..<finish]
            let digest: Data = hashType == 1 ? Data(Insecure.SHA1.hash(data: page)) : Data(SHA256.hash(data: page))
            let slot = base + hashOffset + i * hashSize
            guard digest == data.subdata(in: slot..<(slot + hashSize)) else {
                return "FAIL — code page \(i) hash mismatch"
            }
        }
        return "PASS — \(codeSlots) \(hashType == 1 ? "SHA-1" : "SHA-256") code pages (integrity only; unauthenticated; NOT installation authorization)"
        } catch InspectionError.unsupportedFormat {
            return ZagAppLanguage.localized("UNVERIFIED — unsupported format at ") + stage
        } catch InspectionError.malformedSignature {
            return ZagAppLanguage.localized("UNVERIFIED — malformed signature at ") + stage
        } catch {
            return "UNVERIFIED — " + stage + ": " + error.localizedDescription
        }
    }


    /// Extracts exact signature bytes. Does not itself authenticate them.
    static func extractDetachedCMSInputs(
        at executable: URL
    ) throws -> (cms: Data, codeDirectory: Data) {
        let data = try Data(contentsOf: executable, options: .mappedIfSafe)

        func read32(_ offset: Int, bigEndian: Bool = false) throws -> Int {
            guard offset >= 0, offset <= data.count - 4 else {
                throw InspectionError.malformedSignature
            }
            let bytes = data[offset..<(offset + 4)]
            return bytes.reduce(0) { value, byte in
                bigEndian
                    ? (value << 8) | Int(byte)
                    : value
            }
        }

        func little32(_ offset: Int) throws -> Int {
            guard offset >= 0, offset <= data.count - 4 else {
                throw InspectionError.malformedSignature
            }
            return Int(data[offset])
                | (Int(data[offset + 1]) << 8)
                | (Int(data[offset + 2]) << 16)
                | (Int(data[offset + 3]) << 24)
        }

        guard try little32(0) == 0xfeedfacf else {
            throw InspectionError.unsupportedFormat
        }

        let commandCount = try little32(16)
        let commandSize = try little32(20)
        guard commandCount <= 4096,
              commandSize <= data.count - 32 else {
            throw InspectionError.malformedSignature
        }

        let commandEnd = 32 + commandSize
        var cursor = 32
        var signature: (Int, Int)?

        for _ in 0..<commandCount {
            guard cursor <= commandEnd - 8 else {
                throw InspectionError.malformedSignature
            }

            let command = try little32(cursor)
            let size = try little32(cursor + 4)

            guard size >= 8, size <= commandEnd - cursor else {
                throw InspectionError.malformedSignature
            }

            if command == 0x1d {
                guard size >= 16, signature == nil else {
                    throw InspectionError.malformedSignature
                }
                signature = (
                    try little32(cursor + 8),
                    try little32(cursor + 12)
                )
            }
            cursor += size
        }

        guard let (offset, length) = signature,
              offset >= 0, length >= 12,
              offset <= data.count - length,
              try read32(offset, bigEndian: true) == 0xfade0cc0 else {
            throw InspectionError.malformedSignature
        }

        let total = try read32(offset + 4, bigEndian: true)
        let count = try read32(offset + 8, bigEndian: true)

        guard total >= 12, total <= length,
              count <= 1024,
              count <= (total - 12) / 8 else {
            throw InspectionError.malformedSignature
        }

        var codeDirectory: Data?
        var cms: Data?

        for index in 0..<count {
            let entry = offset + 12 + index * 8
            let type = try read32(entry, bigEndian: true)
            let relative = try read32(entry + 4, bigEndian: true)

            guard relative >= 12, relative <= total - 8 else {
                throw InspectionError.malformedSignature
            }

            let blob = offset + relative
            let blobLength = try read32(blob + 4, bigEndian: true)

            guard blobLength >= 8,
                  blobLength <= total - relative else {
                throw InspectionError.malformedSignature
            }

            if type == 0 {
                guard codeDirectory == nil,
                      try read32(blob, bigEndian: true) == 0xfade0c02 else {
                    throw InspectionError.malformedSignature
                }
                codeDirectory = data.subdata(
                    in: blob..<(blob + blobLength)
                )
            }

            if type == 0x10000 {
                guard cms == nil,
                      blobLength > 8,
                      try read32(blob, bigEndian: true) == 0xfade0b01 else {
                    throw InspectionError.malformedSignature
                }
                cms = data.subdata(
                    in: (blob + 8)..<(blob + blobLength)
                )
            }
        }

        guard let cms, let codeDirectory else {
            throw InspectionError.malformedSignature
        }

        return (cms, codeDirectory)
    }

}
