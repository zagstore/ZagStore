// zag-credential-broker: the only Zag Loader process that uses the macOS Keychain.
//
// Built once per release key and then shipped byte-for-byte unchanged (never
// re-signed): macOS identifies an ad-hoc binary by its content, so the Keychain
// item it creates (one random 256-bit vault master key) stays readable by it,
// without any dialog, across relaunches, bundle moves, app re-signing and
// upgrades. Every credential lives in an AES-256-GCM vault file whose records
// are bound to their scope and whose record set is HMAC-authenticated.
//
// Callers (strict): `serve` reads requests from a socket on fd 0 whose peer,
// identified by kernel audit token (immune to PID reuse and exec), must be the
// main executable of the app bundle that contains this broker, running with the
// hardened runtime, matching the bundle's strictly valid on-disk signature, and
// carrying a Zag release signature over its code hashes. The bundled Python
// runtime can never reach the broker directly: desktop.py receives credentials
// only through the Swift app's private pipe.
//
// Never interactive: Keychain UI is disabled in-process, so a request macOS
// would answer with a dialog becomes a refusal. Legacy items (saved by earlier
// Zag Loader versions) are only read, never changed; an inaccessible one is
// reported as such and left untouched.
//
// Exit / status codes: 0 ok, 1 failed, 2 usage, 3 missing, 4 would prompt,
// 5 locked, 7 vault integrity failure, 10 caller refused, 11 successor refused,
// 12 legacy item present but inaccessible without a macOS dialog.
import CryptoKit
import Darwin
import Foundation
import Security

#if ZAG_TEST_SUCCESSOR
let brokerVersion = "zag-credential-broker 2 (test successor)"
#else
let brokerVersion = "zag-credential-broker 1"
#endif

enum Outcome: Int32 { case ok = 0, failed = 1, usage = 2, missing = 3, permission = 4, locked = 5, tamper = 7,
                      caller = 10, successor = 11, legacyInaccessible = 12 }

struct BrokerError: Error { let outcome: Outcome; let message: String
    init(_ outcome: Outcome, _ message: String = "") { self.outcome = outcome; self.message = message } }

func finish(_ outcome: Outcome, _ message: String? = nil) -> Never {
    if let message, !message.isEmpty { FileHandle.standardError.write(Data((message + "\n").utf8)) }
    exit(outcome.rawValue)
}

let service = "app.zagstore.credential-broker.v1"
let generationPrefix = "vault-master-key.g"
let legacyServices = ["item": "app.zagstore.desktop-installer.v1", "session": "app.zagstore.desktop-installer.session.v1"]
let maximumRecord = 1024 * 1024
let callerSignaturePath = "Resources/ZagRelease.lproj/locversion.plist"   // omitted from the resource seal by codesign

// MARK: process identity

func executablePath(_ pid: pid_t) -> String? {
    var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
    guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
    return URL(fileURLWithPath: String(cString: buffer)).resolvingSymlinksInPath().path
}

/// ".../Name.app/Contents/" of a path, or nil when it is not inside an app bundle.
func bundleContents(_ path: String) -> String? {
    guard let range = path.range(of: ".app/Contents/", options: .backwards) else { return nil }
    return String(path[..<range.upperBound])
}

func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }

/// Architectures in a Mach-O file (thin or universal): "arm64", "x86_64".
func machArchitectures(_ path: String) -> [String] {
    guard let handle = FileHandle(forReadingAtPath: path) else { return [] }
    defer { try? handle.close() }
    let header = handle.readData(ofLength: 4096)
    guard header.count >= 8 else { return [] }
    func word(_ offset: Int, big: Bool) -> UInt32 {
        guard offset + 4 <= header.count else { return 0 }
        let value = header.subdata(in: offset..<offset + 4).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
        return big ? UInt32(bigEndian: value) : UInt32(littleEndian: value)
    }
    func name(_ type: UInt32) -> String? { type == 0x0100000c ? "arm64" : type == 0x01000007 ? "x86_64" : nil }
    switch word(0, big: true) {
    case 0xcafebabe:
        let count = Int(word(4, big: true))
        guard count <= 8 else { return [] }
        return (0..<count).compactMap { name(word(8 + 20 * $0, big: true)) }
    case 0xcffaedfe:
        return name(word(4, big: false)).map { [$0] } ?? []
    default:
        return []
    }
}

/// "arm64:<cdhash>;x86_64:<cdhash>" for a strictly valid, universal,
/// hardened-runtime binary or bundle (every architecture checked), or nil.
func architectureHashes(_ path: String, resources: Bool = false, universal: Bool = true) -> String? {
    var parts: [String] = []
    var executable = path
    if path.hasSuffix(".app"), let info = NSDictionary(contentsOfFile: path + "/Contents/Info.plist"),
       let name = info["CFBundleExecutable"] as? String, !name.contains("/") { executable = path + "/Contents/MacOS/" + name }
    let present = machArchitectures(executable)
    guard !present.isEmpty, !universal || Set(present) == ["arm64", "x86_64"] else { return nil }
    for arch in ["arm64", "x86_64"] where present.contains(arch) {
        var code: SecStaticCode?
        let attributes = [kSecCodeAttributeArchitecture as String: arch] as CFDictionary
        var flags = kSecCSCheckAllArchitectures | kSecCSStrictValidate
        if resources { flags |= kSecCSCheckNestedCode } else { flags |= kSecCSDoNotValidateResources }
        guard SecStaticCodeCreateWithPathAndAttributes(URL(fileURLWithPath: path) as CFURL, [], attributes, &code) == errSecSuccess,
              let code, SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: flags), nil) == errSecSuccess else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let details = info as? [String: Any], let unique = details[kSecCodeInfoUnique as String] as? Data,
              let codeFlags = details[kSecCodeInfoFlags as String] as? UInt32, codeFlags & 0x10000 != 0   // hardened runtime
        else { return nil }
        parts.append(arch + ":" + hex(unique))
    }
    return parts.joined(separator: ";")
}

func releaseSigned(_ signature: Data?, _ context: String, _ hashes: String) -> Bool {
    guard let signature, let key = try? Curve25519.Signing.PublicKey(rawRepresentation: releasePublicKey) else { return false }
    return key.isValidSignature(signature, for: Data("\(context)|\(hashes)".utf8))
}

/// The SecCode of the peer of socket fd, by audit token, checked dynamically.
func peerCode(_ descriptor: Int32) -> (SecCode, String, String)? {
    var token = audit_token_t()
    var length = socklen_t(MemoryLayout<audit_token_t>.size)
    guard getsockopt(descriptor, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &length) == 0 else { return nil }
    let tokenData = withUnsafeBytes(of: &token) { Data($0) }
    var code: SecCode?
    guard SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributeAudit as String: tokenData] as CFDictionary, [], &code) == errSecSuccess,
          let code, SecCodeCheckValidity(code, [], nil) == errSecSuccess else { return nil }
    var staticCode: SecStaticCode?
    var url: CFURL?
    var dynamic: CFDictionary?
    guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
          SecCodeCopyPath(staticCode, [], &url) == errSecSuccess, let path = (url as URL?)?.resolvingSymlinksInPath().path,
          SecCodeCopySigningInformation(unsafeBitCast(code, to: SecStaticCode.self), SecCSFlags(rawValue: kSecCSDynamicInformation),
                                        &dynamic) == errSecSuccess,
          let details = dynamic as? [String: Any], let running = details[kSecCodeInfoUnique as String] as? Data else { return nil }
    // For an app, the code path is the bundle; report its main executable instead.
    let main = (details[kSecCodeInfoMainExecutable as String] as? URL)?.resolvingSymlinksInPath().path ?? path
    return (code, main, hex(running))
}

/// The peer must be this bundle's own main executable, as verified on disk
/// (whole bundle seal, nested code) and signed by the Zag release key.
func authenticateApplication(_ descriptor: Int32) throws {
    guard let me = executablePath(getpid()), let contents = bundleContents(me) else {
        throw BrokerError(.caller, "The broker is not inside an app bundle")
    }
    let bundle = String(contents.dropLast("/Contents/".count))
    guard let info = NSDictionary(contentsOfFile: contents + "Info.plist"),
          let name = info["CFBundleExecutable"] as? String, !name.contains("/"),
          let (_, path, running) = peerCode(descriptor), path == contents + "MacOS/" + name else {
        throw BrokerError(.caller, "Caller is not this Zag Loader application")
    }
    guard let hashes = architectureHashes(bundle, resources: true, universal: false), hashes.contains(running) else {
        throw BrokerError(.caller, "Zag Loader's signature or contents are not intact")
    }
    let signature = FileManager.default.contents(atPath: contents + callerSignaturePath).flatMap {
        Data(base64Encoded: String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) }
    guard releaseSigned(signature, "zag-caller-v1", hashes) else {
        throw BrokerError(.caller, "Zag Loader is not a release-signed build")
    }
}

// MARK: keychain (explicit login keychain only, never interactive)

func home() -> String {
    if let value = ProcessInfo.processInfo.environment["HOME"], value.hasPrefix("/") { return value }
    guard let entry = getpwuid(getuid()), let directory = entry.pointee.pw_dir else { finish(.failed, "No home directory") }
    return String(cString: directory)
}

func openKeychain() throws -> SecKeychain {
    guard SecKeychainSetUserInteractionAllowed(false) == errSecSuccess else { throw BrokerError(.failed, "Cannot disable Keychain UI") }
    let path = home() + "/Library/Keychains/login.keychain-db"
    var info = stat()
    guard lstat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { throw BrokerError(.failed, "Login keychain not found") }
    var keychain: SecKeychain?
    guard SecKeychainOpen(path, &keychain) == errSecSuccess, let keychain else { throw BrokerError(.failed, "Cannot open login keychain") }
    var status: SecKeychainStatus = 0
    guard SecKeychainGetStatus(keychain, &status) == errSecSuccess else { throw BrokerError(.failed, "Login keychain unavailable") }
    // macOS shows its unlock dialog even to a non-interactive process: stop first.
    if status & SecKeychainStatus(kSecUnlockStateStatus) == 0 { throw BrokerError(.locked, "Login keychain is locked") }
    return keychain
}

func refusal(_ status: OSStatus) -> Outcome {
    switch status {
    case errSecInteractionNotAllowed, errSecInteractionRequired, errSecAuthFailed, errSecNoAccessForItem,
         errSecInvalidOwnerEdit, errSecUserCanceled: return .permission
    case errSecItemNotFound: return .missing
    default: return .failed
    }
}

func generations(_ keychain: SecKeychain) throws -> [Int] {
    let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecMatchSearchList as String: [keychain], kSecMatchLimit as String: kSecMatchLimitAll,
                                kSecReturnAttributes as String: true]
    var result: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &result)
    if status == errSecItemNotFound { return [] }
    guard status == errSecSuccess, let rows = result as? [[String: Any]] else { throw BrokerError(refusal(status), "Cannot list vault keys (\(status))") }
    return rows.compactMap { ($0[kSecAttrAccount as String] as? String).flatMap { account in
        account.hasPrefix(generationPrefix) ? Int(account.dropFirst(generationPrefix.count)) : nil } }.sorted(by: >)
}

/// The newest accessible generation, or nil when none is accessible.
func trustedKey(_ keychain: SecKeychain) throws -> (generation: Int, key: SymmetricKey)? {
    for generation in try generations(keychain) {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: generationPrefix + String(generation),
                                    kSecMatchSearchList as String: [keychain], kSecReturnData as String: true,
                                    kSecMatchLimit as String: kSecMatchLimitOne]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecSuccess, let data = result as? Data, data.count == 32 { return (generation, SymmetricKey(data: data)) }
        guard refusal(status) == .permission else { throw BrokerError(refusal(status), "Cannot read vault key (\(status))") }
    }
    return nil
}

/// Adds one generation, readable only by this binary (the creator).
func addGeneration(_ keychain: SecKeychain, _ generation: Int, _ key: SymmetricKey) -> OSStatus {
    var me: SecTrustedApplication?
    guard SecTrustedApplicationCreateFromPath(nil, &me) == errSecSuccess, let me else { return errSecParam }
    var access: SecAccess?
    guard SecAccessCreate("Zag Loader credentials" as CFString, [me] as CFArray, &access) == errSecSuccess,
          let access else { return errSecParam }
    let data = key.withUnsafeBytes { Data($0) }
    let attributes: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                     kSecAttrAccount as String: generationPrefix + String(generation),
                                     kSecAttrLabel as String: "Zag Loader credentials", kSecUseKeychain as String: keychain,
                                     kSecAttrAccess as String: access, kSecValueData as String: data]
    return SecItemAdd(attributes as CFDictionary, nil)
}

// MARK: legacy items (read-only, never changed except an explicit session removal)

func legacyQuery(_ keychain: SecKeychain, _ kind: String, _ scope: String) -> [String: Any] {
    [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: legacyServices[kind]!,
     kSecAttrAccount as String: scope, kSecMatchSearchList as String: [keychain], kSecMatchLimit as String: kSecMatchLimitOne]
}

/// Whether a legacy item exists; only its public attributes are queried.
func legacyExists(_ keychain: SecKeychain, _ kind: String, _ scope: String) throws -> Bool {
    var query = legacyQuery(keychain, kind, scope)
    query[kSecReturnAttributes as String] = true
    var result: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &result)
    if status == errSecItemNotFound { return false }
    if status == errSecSuccess { return true }
    throw BrokerError(refusal(status), "Cannot check an earlier credential (\(status))")
}

/// The legacy secret when this broker may read it silently; nil when absent;
/// throws legacyInaccessible when it exists but macOS would ask.
func legacyRead(_ keychain: SecKeychain, _ kind: String, _ scope: String) throws -> Data? {
    guard try legacyExists(keychain, kind, scope) else { return nil }
    var query = legacyQuery(keychain, kind, scope)
    query[kSecReturnData as String] = true
    var result: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &result)
    if status == errSecSuccess, let data = result as? Data, data.count <= maximumRecord { return data }
    if refusal(status) == .permission { throw BrokerError(.legacyInaccessible, "An earlier credential is protected by macOS") }
    throw BrokerError(refusal(status), "Cannot read an earlier credential (\(status))")
}

/// The exact certificate's RSA private key from the login keychain, silently.
func recoverKey(_ keychain: SecKeychain, _ expected: Data) throws -> Data {
    guard !expected.isEmpty, expected.count <= 32768, SecCertificateCreateWithData(nil, expected as CFData) != nil else {
        throw BrokerError(.usage, "Invalid recovery certificate")
    }
    let query: [String: Any] = [kSecClass as String: kSecClassIdentity, kSecReturnRef as String: true,
                                kSecMatchSearchList as String: [keychain], kSecMatchLimit as String: kSecMatchLimitAll]
    var result: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &result)
    if status == errSecItemNotFound { throw BrokerError(.missing) }
    guard status == errSecSuccess, let identities = result as? [SecIdentity] else { throw BrokerError(refusal(status), "Cannot query signing identities") }
    var blocked = false
    for identity in identities {
        var certificate: SecCertificate?
        guard SecIdentityCopyCertificate(identity, &certificate) == errSecSuccess, let certificate,
              SecCertificateCopyData(certificate) as Data == expected else { continue }
        var privateKey: SecKey?
        guard SecIdentityCopyPrivateKey(identity, &privateKey) == errSecSuccess, let privateKey,
              let attributes = SecKeyCopyAttributes(privateKey) as? [String: Any],
              attributes[kSecAttrKeyType as String] as? String == (kSecAttrKeyTypeRSA as String) else { continue }
        var failure: Unmanaged<CFError>?
        if let bytes = SecKeyCopyExternalRepresentation(privateKey, &failure) as Data?, !bytes.isEmpty, bytes.count <= 32768 { return bytes }
        failure?.release()
        blocked = true
    }
    throw BrokerError(blocked ? .legacyInaccessible : .missing)
}

// MARK: vault file (AES-256-GCM per record, HMAC over the whole record set)

let vaultDirectory = home() + "/Library/Application Support/Zag Loader/Credentials"
let vaultPath = vaultDirectory + "/vault.v1"

func subkeys(_ master: SymmetricKey) -> (encryption: SymmetricKey, integrity: SymmetricKey) {
    (HKDF<SHA256>.deriveKey(inputKeyMaterial: master, info: Data("zag-vault-v1 encryption".utf8), outputByteCount: 32),
     HKDF<SHA256>.deriveKey(inputKeyMaterial: master, info: Data("zag-vault-v1 integrity".utf8), outputByteCount: 32))
}

func canonical(_ records: [String: Data]) -> Data {
    var data = Data("zag-vault-v1\n".utf8)
    for scope in records.keys.sorted() { data += Data("\(scope):\(records[scope]!.base64EncodedString())\n".utf8) }
    return data
}

func secureDirectory() throws {
    var info = stat()
    if lstat(vaultDirectory, &info) != 0 {
        do { try FileManager.default.createDirectory(atPath: vaultDirectory, withIntermediateDirectories: true,
                                                     attributes: [.posixPermissions: 0o700]) }
        catch { throw BrokerError(.failed, "Cannot create the credential directory") }
        guard lstat(vaultDirectory, &info) == 0 else { throw BrokerError(.failed, "Credential directory missing") }
    }
    guard (info.st_mode & S_IFMT) == S_IFDIR, info.st_uid == getuid(), info.st_mode & 0o077 == 0 else {
        throw BrokerError(.tamper, "Credential directory has unsafe ownership or permissions")
    }
}

/// Exclusive for writers, shared for readers; held for one request.
func lockVault(exclusive: Bool) throws -> Int32 {
    let descriptor = open(vaultDirectory + "/vault.lock", O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard descriptor >= 0, flock(descriptor, exclusive ? LOCK_EX : LOCK_SH) == 0 else { throw BrokerError(.failed, "Cannot lock the vault") }
    return descriptor
}

func vaultExists() -> Bool { var info = stat(); return lstat(vaultPath, &info) == 0 }

func decodeVault() throws -> (records: [String: Data], tag: Data)? {
    var info = stat()
    guard lstat(vaultPath, &info) == 0 else { return nil }
    guard (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == getuid(), info.st_mode & 0o077 == 0,
          let data = FileManager.default.contents(atPath: vaultPath),
          let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], object["v"] as? Int == 1,
          let encoded = object["records"] as? [String: String], let tag = (object["mac"] as? String).flatMap({ Data(base64Encoded: $0) })
    else { throw BrokerError(.tamper, "Vault file is malformed or unsafe") }
    var records: [String: Data] = [:]
    for (scope, value) in encoded {
        guard let sealed = Data(base64Encoded: value) else { throw BrokerError(.tamper, "Vault record is malformed") }
        records[scope] = sealed
    }
    return (records, tag)
}

func loadVault(_ integrity: SymmetricKey?) throws -> [String: Data] {
    guard let (records, tag) = try decodeVault() else { return [:] }
    guard let integrity else { throw BrokerError(.tamper, "Vault exists but its key does not") }
    guard HMAC<SHA256>.isValidAuthenticationCode(tag, authenticating: canonical(records), using: integrity) else {
        throw BrokerError(.tamper, "Vault integrity check failed")
    }
    return records
}

func vaultMatches(_ integrity: SymmetricKey) -> Bool {
    let decoded: (records: [String: Data], tag: Data)?
    do { decoded = try decodeVault() } catch { return false }
    guard let (records, tag) = decoded else { return true }
    return HMAC<SHA256>.isValidAuthenticationCode(tag, authenticating: canonical(records), using: integrity)
}

func saveVault(_ records: [String: Data], _ integrity: SymmetricKey) throws {
    let tag = Data(HMAC<SHA256>.authenticationCode(for: canonical(records), using: integrity))
    let object: [String: Any] = ["v": 1, "records": records.mapValues { $0.base64EncodedString() }, "mac": tag.base64EncodedString()]
    guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { throw BrokerError(.failed, "Cannot encode vault") }
    let pending = vaultPath + ".pending-\(getpid())"
    unlink(pending)
    let descriptor = open(pending, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard descriptor >= 0 else { throw BrokerError(.failed, "Cannot write vault") }
    let written = data.withUnsafeBytes { write(descriptor, $0.baseAddress, data.count) }
    guard written == data.count, fsync(descriptor) == 0, close(descriptor) == 0, rename(pending, vaultPath) == 0 else {
        unlink(pending); throw BrokerError(.failed, "Cannot write vault")
    }
    let directory = open(vaultDirectory, O_RDONLY | O_CLOEXEC)
    if directory >= 0 { fsync(directory); close(directory) }
}

/// Records of each kind are bound to their kind and scope.
func associated(_ kind: String, _ scope: String) -> Data { Data("zag-vault-v1|\(kind)|\(scope)".utf8) }
func recordName(_ kind: String, _ scope: String) -> String { kind == "item" ? scope : kind + ":" + scope }

// MARK: successor handover

/// Previous-broker side: fd 0 is a socket whose peer must be a running, valid,
/// hardened successor whose per-architecture cdhashes the release key signed.
func serveSuccessor() -> Never {
    var hello: UInt8 = 0
    guard read(0, &hello, 1) == 1, hello == 0x5a, let (_, path, running) = peerCode(0),
          let hashes = architectureHashes(path), hashes.contains(running),
          releaseSigned(FileManager.default.contents(atPath: path + ".successor-signature"), "zag-broker-successor-v2", hashes)
    else { finish(.successor, "Successor is not signed by the Zag release key") }
    do {
        let keychain = try openKeychain()
        guard let key = try trustedKey(keychain) else { finish(.missing, "No vault key to hand over") }
        var message = withUnsafeBytes(of: UInt32(key.generation).bigEndian) { Data($0) }
        message += key.key.withUnsafeBytes { Data($0) }
        guard message.withUnsafeBytes({ write(0, $0.baseAddress, message.count) }) == message.count else { finish(.failed, "Transfer failed") }
        finish(.ok)
    } catch let error as BrokerError { finish(error.outcome, error.message) } catch { finish(.failed) }
}

/// Successor side: obtain the key from the previous frozen broker shipped in
/// this bundle and store it as a generation this binary creates (no dialog).
func adopt(_ keychain: SecKeychain) throws -> (Int, SymmetricKey)? {
    guard let me = executablePath(getpid()) else { return nil }
    let previous = (me as NSString).deletingLastPathComponent + "/zag-credential-broker-previous"
    guard FileManager.default.isExecutableFile(atPath: previous) else { return nil }
    var sockets: [Int32] = [0, 0]
    guard socketpair(AF_UNIX, SOCK_STREAM, 0, &sockets) == 0 else { return nil }
    var actions: posix_spawn_file_actions_t?
    posix_spawn_file_actions_init(&actions)
    defer { posix_spawn_file_actions_destroy(&actions) }
    posix_spawn_file_actions_adddup2(&actions, sockets[1], 0)
    posix_spawn_file_actions_addclose(&actions, sockets[0])
    var pid: pid_t = 0
    let argv: [UnsafeMutablePointer<CChar>?] = [strdup(previous), strdup("serve-successor"), nil]
    defer { argv.forEach { free($0) } }
    guard posix_spawn(&pid, previous, &actions, nil, argv, environ) == 0 else { close(sockets[0]); close(sockets[1]); return nil }
    close(sockets[1])
    var hello: UInt8 = 0x5a
    _ = write(sockets[0], &hello, 1)
    var message = Data()
    var buffer = [UInt8](repeating: 0, count: 64)
    while message.count <= 64 { let n = read(sockets[0], &buffer, buffer.count); if n <= 0 { break }; message.append(buffer, count: n) }
    close(sockets[0])
    var status: Int32 = 0
    waitpid(pid, &status, 0)
    guard message.count == 36 else { return nil }
    let generation = Int(message.prefix(4).reduce(0) { $0 << 8 | UInt32($1) })
    let key = SymmetricKey(data: message.suffix(32))
    guard vaultMatches(subkeys(key).integrity) else { throw BrokerError(.tamper, "Handed-over key does not match the vault") }
    let newest = max(generation, try generations(keychain).first ?? 0) + 1
    let added = addGeneration(keychain, newest, key)
    guard added == errSecSuccess else { throw BrokerError(refusal(added), "Cannot store the adopted key (\(added))") }
    return (newest, key)
}

// MARK: requests

final class Session {
    let keychain: SecKeychain
    init(_ keychain: SecKeychain) { self.keychain = keychain }

    /// The vault key; created on first write; adopted from the previous broker after an upgrade.
    func key(create: Bool) throws -> SymmetricKey? {
        if let (_, key) = try trustedKey(keychain) { return key }
        if !(try generations(keychain)).isEmpty {
            if let (_, key) = try adopt(keychain) { return key }
            throw BrokerError(.permission, "No vault key generation trusts this broker")
        }
        guard create else { return nil }
        guard !vaultExists() else { throw BrokerError(.tamper, "Vault exists but its key does not") }
        let key = SymmetricKey(size: .bits256)
        let status = addGeneration(keychain, 1, key)
        guard status == errSecSuccess else { throw BrokerError(refusal(status), "Cannot create the vault key (\(status))") }
        return key
    }

    func open(_ kind: String, _ scope: String, _ records: [String: Data], _ key: SymmetricKey) throws -> Data? {
        guard let sealed = records[recordName(kind, scope)] else { return nil }
        guard let box = try? AES.GCM.SealedBox(combined: sealed),
              let clear = try? AES.GCM.open(box, using: subkeys(key).encryption, authenticating: associated(kind, scope)) else {
            throw BrokerError(.tamper, "Vault record failed authentication")
        }
        return clear
    }

    func store(_ kind: String, _ scope: String, _ value: Data) throws {
        guard let key = try self.key(create: true) else { throw BrokerError(.failed) }
        var records = try loadVault(subkeys(key).integrity)
        guard let sealed = try? AES.GCM.seal(value, using: subkeys(key).encryption, authenticating: associated(kind, scope)).combined
        else { throw BrokerError(.failed, "Cannot encrypt") }
        records[recordName(kind, scope)] = sealed
        try saveVault(records, subkeys(key).integrity)
    }

    func handle(_ request: [String: Any]) throws -> [String: Any] {
        guard let op = request["op"] as? String else { throw BrokerError(.usage, "Missing operation") }
        if op == "version" { return ["status": 0, "version": brokerVersion] }
        if op == "recover-key" {
            guard let encoded = request["data"] as? String, let certificate = Data(base64Encoded: encoded) else { throw BrokerError(.usage) }
            return ["status": 0, "data": try recoverKey(keychain, certificate).base64EncodedString()]
        }
        guard let kind = request["kind"] as? String, legacyServices[kind] != nil,
              let scope = request["scope"] as? String, scope.count == 64,
              scope.allSatisfy({ ("0"..."9").contains($0) || ("a"..."f").contains($0) }) else {
            throw BrokerError(.usage, "Invalid credential request")
        }
        try secureDirectory()
        let writes = ["put", "delete", "get"].contains(op)   // get may migrate an earlier item into the vault
        let lock = try lockVault(exclusive: writes)
        defer { close(lock) }
        switch op {
        case "get", "exists":
            let key = try self.key(create: false)
            let records = try loadVault(key.map { subkeys($0).integrity })
            if let key, let value = try open(kind, scope, records, key) {
                return op == "get" ? ["status": 0, "data": value.base64EncodedString()] : ["status": 0]
            }
            if op == "exists" {
                // A legacy item counts only when it is usable without a dialog (12 otherwise).
                guard try legacyRead(keychain, kind, scope) != nil else { return ["status": Outcome.missing.rawValue] }
                return ["status": Outcome.ok.rawValue, "legacy": true]
            }
            guard let legacy = try legacyRead(keychain, kind, scope) else { return ["status": Outcome.missing.rawValue] }
            // Silent migration with verified read-back; the earlier item is left as it is.
            try store(kind, scope, legacy)
            guard let migratedKey = try self.key(create: false),
                  try open(kind, scope, try loadVault(subkeys(migratedKey).integrity), migratedKey) == legacy else {
                throw BrokerError(.failed, "Migrated credential did not read back")
            }
            return ["status": 0, "data": legacy.base64EncodedString(), "migrated": true]
        case "put":
            guard let encoded = request["data"] as? String, let value = Data(base64Encoded: encoded), value.count <= maximumRecord else {
                throw BrokerError(.usage, "Invalid credential value")
            }
            try store(kind, scope, value)
            return ["status": 0]
        case "delete":
            var result: [String: Any] = ["status": 0]
            if let key = try self.key(create: false) {
                var records = try loadVault(subkeys(key).integrity)
                if records.removeValue(forKey: recordName(kind, scope)) != nil { try saveVault(records, subkeys(key).integrity) }
            }
            // Only a saved session may be removed from the earlier store, and only silently.
            if kind == "session", try legacyExists(keychain, kind, scope) {
                let status = SecItemDelete(legacyQuery(keychain, kind, scope).filter { $0.key != kSecMatchLimit as String } as CFDictionary)
                result["legacy"] = status == errSecSuccess ? "removed" : "inaccessible"
            }
            return result
        default:
            throw BrokerError(.usage, "Unknown operation")
        }
    }
}

func readLine(_ descriptor: Int32, limit: Int) -> Data? {
    var line = Data()
    var byte: UInt8 = 0
    while line.count <= limit {
        let n = read(descriptor, &byte, 1)
        if n <= 0 { return nil }
        if byte == 10 { return line }
        line.append(byte)
    }
    return nil
}

func writeLine(_ descriptor: Int32, _ object: [String: Any]) -> Bool {
    guard var data = try? JSONSerialization.data(withJSONObject: object) else { return false }
    data.append(10)
    var offset = 0
    while offset < data.count {
        let n = data.withUnsafeBytes { write(descriptor, $0.baseAddress! + offset, data.count - offset) }
        if n <= 0 { return false }
        offset += n
    }
    return true
}

func serve() -> Never {
    signal(SIGPIPE, SIG_IGN)
    do { try authenticateApplication(0) } catch let error as BrokerError {
        _ = writeLine(0, ["status": error.outcome.rawValue]); finish(error.outcome, error.message)
    } catch { finish(.failed) }
    let session: Session
    do { session = Session(try openKeychain()) } catch let error as BrokerError {
        // Report (for example) a locked keychain to every request without a dialog.
        while readLine(0, limit: 2 * maximumRecord) != nil { if !writeLine(0, ["status": error.outcome.rawValue]) { break } }
        finish(.ok)
    } catch { finish(.failed) }
    while let line = readLine(0, limit: 2 * maximumRecord) {
        var response: [String: Any]
        var fatal = false
        if let request = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] {
            do { response = try session.handle(request) }
            catch let error as BrokerError { response = ["status": error.outcome.rawValue]; fatal = error.outcome == .tamper
                if !error.message.isEmpty { FileHandle.standardError.write(Data((error.message + "\n").utf8)) } }
            catch { response = ["status": Outcome.failed.rawValue] }
        } else {
            response = ["status": Outcome.usage.rawValue]
        }
        guard writeLine(0, response) else { break }
        if fatal { break }
    }
    finish(.ok)
}

let arguments = CommandLine.arguments
if arguments.count == 2 && arguments[1] == "version" { print(brokerVersion); exit(0) }
if arguments.count == 2 && arguments[1] == "serve" { serve() }
if arguments.count == 2 && arguments[1] == "serve-successor" { serveSuccessor() }
finish(.usage, "usage: zag-credential-broker serve | serve-successor | version (started by Zag Loader)")
