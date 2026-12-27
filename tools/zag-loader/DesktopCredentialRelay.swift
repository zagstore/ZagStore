import Darwin
import Foundation

/// Zag Loader's only path to saved credentials on macOS.
///
/// The app starts the frozen credential broker with one end of a private
/// socket pair on the broker's fd 0. The broker identifies this process by its
/// kernel audit token and serves it only when it is this bundle's
/// release-signed, hardened main executable. desktop.py's credential requests
/// arrive over the app's private pipe and are relayed unchanged; they are never
/// displayed, logged or kept. Nothing else, including the bundled Python
/// runtime started by another program, can reach the broker.
final class DesktopCredentialRelay: @unchecked Sendable {
    static let requestLimit = 3 * 1024 * 1024
    private let broker: URL
    private var socket: Int32 = -1
    private var pid: pid_t = 0
    private let lock = NSLock()

    init?(bundled: Bool) {
        guard bundled, let url = Bundle.main.resourceURL?
            .appendingPathComponent("DesktopEngine/helpers/zag-credential-broker"),
              FileManager.default.isExecutableFile(atPath: url.path) else { return nil }
        broker = url
    }

    deinit { stop() }

    private func start() -> Bool {
        var pair: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else { return false }
        _ = fcntl(pair[0], F_SETFD, FD_CLOEXEC)
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_adddup2(&actions, pair[1], 0)
        posix_spawn_file_actions_addopen(&actions, 1, "/dev/null", O_WRONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT))
        let path = broker.path
        let argv: [UnsafeMutablePointer<CChar>?] = [strdup(path), strdup("serve"), nil]
        defer { argv.forEach { free($0) } }
        let environment = ["HOME=" + NSHomeDirectory(), "PATH=/usr/bin:/bin"]
        let envp: [UnsafeMutablePointer<CChar>?] = environment.map { strdup($0) } + [nil]
        defer { envp.forEach { free($0) } }
        var child: pid_t = 0
        let spawned = posix_spawn(&child, path, &actions, &attributes, argv, envp)
        close(pair[1])
        guard spawned == 0 else { close(pair[0]); return false }
        socket = pair[0]
        pid = child
        return true
    }

    func stop() {
        lock.lock(); defer { lock.unlock() }
        if socket >= 0 { close(socket); socket = -1 }
        if pid > 0 { var status: Int32 = 0; waitpid(pid, &status, 0); pid = 0 }
    }

    private func readLine() -> Data? {
        var line = Data()
        var buffer = [UInt8](repeating: 0, count: 65536)
        while line.count <= Self.requestLimit {
            if let newline = line.firstIndex(of: 10) {
                guard newline == line.count - 1 else { return nil }   // one reply per request
                return line.prefix(upTo: newline)
            }
            let count = read(socket, &buffer, buffer.count)
            guard count > 0 else { return nil }
            line.append(buffer, count: count)
        }
        return nil
    }

    /// One broker request (a JSON object); returns the broker's JSON reply.
    func relay(_ request: [String: Any]) -> Data {
        lock.lock(); defer { lock.unlock() }
        let failed = Data(#"{"status":1}"#.utf8)
        guard let operation = request["op"] as? String,
              ["get", "put", "delete", "exists", "recover-key"].contains(operation),
              var wire = try? JSONSerialization.data(withJSONObject: request), wire.count < Self.requestLimit else { return failed }
        if socket < 0 && !start() { return failed }
        wire.append(10)
        let written = wire.withUnsafeBytes { bytes -> Bool in
            var offset = 0
            while offset < bytes.count {
                let count = write(socket, bytes.baseAddress! + offset, bytes.count - offset)
                if count <= 0 { return false }
                offset += count
            }
            return true
        }
        guard written, let reply = readLine(),
              (try? JSONSerialization.jsonObject(with: reply)) as? [String: Any] != nil else {
            close(socket); socket = -1
            return failed
        }
        return reply
    }

    /// `{"credential": <reply>}` + newline, for desktop.py's private pipe.
    func answer(_ request: [String: Any]) -> Data {
        Data(#"{"credential":"#.utf8) + relay(request) + Data("}\n".utf8)
    }
}
