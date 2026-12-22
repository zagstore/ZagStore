import Foundation
import Security

/// Returns fixed labels only. Never include matched bytes, filenames or values in reports.
enum CredentialCheck {
    private static let fields: Set<String> = [
        "lccertificatedata", "lccertificatepassword", "lccertificateteampassword",
        "certificatepassword", "p12password", "hostprivatekey", "deviceprivatekey",
        "rootprivatekey", "privatekey", "signingprivatekey", "pendingsigningkey",
        "altpairingfile", "appleidpassword", "appleidtoken", "anisetteprovisioning",
        "adsidtoken", "x-apple-gs-token", "gsidms-token", "x-apple-i-md-m"
    ]

    static func sensitive(_ object: Any, depth: Int = 0) -> Bool {
        guard depth < 64 else { return false }
        if let dict = object as? [String: Any] {
            let session = dict["accountIdentifier"] != nil || dict["dsid"] != nil || dict["appleID"] != nil
            for (name, value) in dict {
                let key = name.lowercased()
                if fields.contains(key) || (session && key == "token") {
                    if let text = value as? String, !text.isEmpty { return true }
                    if let data = value as? Data, !data.isEmpty { return true }
                    if let entry = value as? [String: Any], !entry.isEmpty { return true }
                }
                if sensitive(value, depth: depth + 1) { return true }
            }
        } else if let array = object as? [Any] {
            return array.contains { sensitive($0, depth: depth + 1) }
        } else if let text = object as? String, text.contains("-----BEGIN ") {
            return hasPrivateBlock(Data(text.utf8))
        } else if let data = object as? Data {
            return hasPrivateBlock(data) || derKind(data) != nil
        }
        return false
    }

    // A label such as "PRIVATE KEY" is present in both probe binaries. Require a
    // matching pair of delimiters and actual base64 content, even inside executables.
    private static func hasPrivateBlock(_ data: Data) -> Bool {
        let prefix = Data("-----BEGIN ".utf8)
        var start = data.startIndex
        while let head = data.range(of: prefix, in: start..<data.endIndex) {
            start = head.upperBound
            let window = data[start...].prefix(64)
            guard let end = window.range(of: Data("-----".utf8)) else { continue }
            let label = String(decoding: data[start..<end.lowerBound], as: UTF8.self)
            guard label.hasSuffix("PRIVATE KEY"), !label.contains("\n") else { continue }
            let body = data[end.upperBound...].prefix(1 << 20)
            guard let tail = body.range(of: Data("-----END \(label)-----".utf8)) else { continue }
            let encoded = String(decoding: body[..<tail.lowerBound], as: UTF8.self)
                .split(whereSeparator: \.isNewline).filter { !$0.contains(":") }.joined()
            if let bytes = Data(base64Encoded: encoded, options: .ignoreUnknownCharacters), !bytes.isEmpty { return true }
        }
        return false
    }

    // Recognise common DER containers without importing an identity into the Keychain.
    private static func derKind(_ data: Data) -> String? {
        guard data.count > 24, data.first == 0x30 else { return nil }
        let b = Array(data.prefix(32))
        let n = b[1] < 128 ? 0 : Int(b[1] & 127)
        guard n <= 4 else { return nil }
        let size = n == 0 ? Int(b[1]) : b[2..<(2+n)].reduce(0) { $0 * 256 + Int($1) }
        guard size == data.count - 2 - n else { return nil }
        let body = b.dropFirst(2+n)
        if body.starts(with: [2,1,3,48]) && Data(body).range(of: Data([6,9,42,134,72,134,247,13,1,7,1])) != nil {
            return "PKCS#12 archive"
        }
        if body.starts(with: [2,1,0,2]) || body.starts(with: [2,1,0,48]) || body.starts(with: [2,1,1,4]) {
            return "Possible DER private key"
        }
        return nil
    }

    static func classify(_ data: Data, extension ext: String) -> String? {
        if ["p12", "pfx", "mobiledevicepairing", "p8"].contains(ext.lowercased()) { return "Credential file" }
        if hasPrivateBlock(data) { return "Private key block" }
        if let kind = derKind(data) { return kind }
        if data.count <= 8 << 20 {
            let head = data.prefix(128).first { ![9,10,13,32].contains($0) }
            if data.starts(with: Data("bplist".utf8)) || head == 60 {
                if let obj = try? PropertyListSerialization.propertyList(from: data, format: nil), sensitive(obj) {
                    return "Credential field in plist"
                }
            } else if head == 123 || head == 91 {
                if let obj = try? JSONSerialization.jsonObject(with: data), sensitive(obj) { return "Credential field in JSON" }
            }
        }
        if ["pem", "key", "cer", "der"].contains(ext.lowercased()) {
            if SecCertificateCreateWithData(nil, data as CFData) != nil { return nil }
            return certificatesOnly(data) ? nil : "Unclassified key or certificate file"
        }
        return nil
    }

    private static func certificatesOnly(_ data: Data) -> Bool {
        guard let text = String(data: data, encoding: .utf8) else { return false }
        var count = 0
        var block: String?
        var title: String?
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if let pending = title {
                guard line.allSatisfy({ $0 == "=" }), abs(line.count - pending.count) <= 2 else { return false }
                title = nil
            } else if line == "-----BEGIN CERTIFICATE-----", block == nil {
                block = ""
            } else if line == "-----END CERTIFICATE-----", let encoded = block {
                guard let der = Data(base64Encoded: encoded), SecCertificateCreateWithData(nil, der as CFData) != nil else { return false }
                count += 1
                block = nil
            } else if block != nil {
                block?.append(line)
            } else if !line.hasPrefix("#") {
                guard !line.hasPrefix("-----"), line.count < 160 else { return false }
                title = line // curl CA bundle headings have an equals-sign underline.
            }
        }
        return count > 0 && block == nil && title == nil
    }
}

/// Report scan coverage independently from credential findings. The error labels
/// are deliberately coarse. Paths and system error descriptions can contain secrets.
struct CredentialScan {
    var findings = Set<String>()
    var checked = 0
    var gaps = [String: Int]()
    var boundaryChecks = [String: String]()

    static func inspect(_ root: URL) -> Self {
        var report = Self()
        func record(_ url: URL, _ operation: String, _ code: Int) {
            let area = ["Library/Preferences", "Library/Caches", "Library", "Documents/Applications",
                        "Documents/Data", "Documents", "tmp"].first {
                url.path.hasPrefix(root.appendingPathComponent($0).path + "/")
            } ?? "Other"
            report.gaps["\(area) \(operation) \(code)", default: 0] += 1
        }
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil,
            errorHandler: { url, error in record(url, "enumeration", (error as NSError).code); return true })
        else { report.gaps["Host scan unavailable"] = 1; return report }
        for case let url as URL in walker {
            // Check the entry itself, including broken links, before opening it.
            var info = stat()
            guard lstat(url.path, &info) == 0 else { record(url, "metadata", Int(errno)); continue }
            guard (info.st_mode & S_IFMT) == S_IFREG else { continue }
            let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
            guard fd >= 0 else { record(url, "open", Int(errno)); continue }
            let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? file.close() }
            do {
                // Map larger guest executables read-only to bound memory use.
                guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
                    record(url, "changed", 0); continue
                }
                let bytes: Data
                if info.st_size > 8 << 20,
                   let ptr = mmap(nil, Int(info.st_size), PROT_READ, MAP_PRIVATE, fd, 0), ptr != MAP_FAILED {
                    bytes = Data(bytesNoCopy: ptr, count: Int(info.st_size), deallocator: .unmap)
                } else {
                    bytes = try file.readToEnd() ?? Data()
                }
                if let label = CredentialCheck.classify(bytes, extension: url.pathExtension) { report.findings.insert(label) }
                report.checked += 1
            } catch { record(url, "read", (error as NSError).code) }
        }
        return report
    }
}
