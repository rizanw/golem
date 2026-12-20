import Foundation

/// Where Golem lives on the Mac. Shared by the daemon, which reads these files, and the `golem`
/// CLI, whose `install` writes them.
public enum InstallPaths {
    public static let directory = "/Library/Application Support/Golem"
    public static let ownerFile = directory + "/owner.json"
    public static let link = "/usr/local/bin/golem"
    public static let daemonLabel = "xyz.rzndwb.golem.daemon"
    public static let agentLabel = "xyz.rzndwb.golem.agent"
    public static let daemonPlist = "/Library/LaunchDaemons/\(daemonLabel).plist"
    public static let agentPlist = "/Library/LaunchAgents/\(agentLabel).plist"
    public static let agentApp = "GolemAgent.app"
    public static let logFile = "/var/log/golemd.log"
    /// The program files install copies; uninstall always removes them.
    public static let programs = ["golemd", "golem", agentApp].map { directory + "/" + $0 }
    /// The owner's configuration, logs and web console data; uninstall keeps them unless asked to purge.
    public static let ownerData = ["owner.json", "state.json", "state.json.corrupt", "ledger.json",
                                   "web-password.json", "heartbeat.json"].map { directory + "/" + $0 } + [logFile]
}

/// `owner.json`: the owner's user id, written by install and read by the daemon and `golem check`.
public struct OwnerFile: Codable, Equatable, Sendable {
    public let ownerUID: UInt32

    public init(ownerUID: UInt32) {
        self.ownerUID = ownerUID
    }

    /// nil when the file is missing or unreadable.
    public static func read(_ url: URL) -> UInt32? {
        guard let data = try? Data(contentsOf: url),
              let o = try? JSONDecoder().decode(OwnerFile.self, from: data) else { return nil }
        return o.ownerUID
    }

    public static func write(uid: UInt32, to url: URL) throws {
        try AtomicFile.write(try JSONEncoder().encode(OwnerFile(ownerUID: uid)), to: url)
    }
}

public enum AtomicFile {
    /// Writes `data` to a temp file in the same directory, fsyncs it, renames it over `url`,
    /// then fsyncs the directory so the rename itself is durable. Mode 0644 unless `mode` says otherwise
    /// (the temp file is created with `mode`, so a 0600 file is never readable by others).
    public static func write(_ data: Data, to url: URL, mode: mode_t = 0o644) throws {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let tmp = dir.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")

        let fd = open(tmp.path, O_WRONLY | O_CREAT | O_EXCL, mode)
        guard fd >= 0 else { throw posixError("open", tmp) }
        var ok = false
        defer {
            if !ok { unlink(tmp.path) }
        }
        do {
            defer { close(fd) }
            try data.withUnsafeBytes { buf in
                var off = 0
                while off < buf.count {
                    let n = Foundation.write(fd, buf.baseAddress! + off, buf.count - off)
                    if n < 0 {
                        if errno == EINTR { continue }
                        throw posixError("write", tmp)
                    }
                    off += n
                }
            }
            guard fchmod(fd, mode) == 0 else { throw posixError("fchmod", tmp) }
            // On macOS a plain fsync does not flush the drive's write cache; `F_FULLFSYNC` does.
            // Fall back to fsync on file systems that do not support it.
            if fcntl(fd, F_FULLFSYNC) != 0, fsync(fd) != 0 { throw posixError("fsync", tmp) }
        }
        guard rename(tmp.path, url.path) == 0 else { throw posixError("rename", url) }
        ok = true
        let dfd = open(dir.path, O_RDONLY)
        if dfd >= 0 {
            _ = fsync(dfd)
            close(dfd)
        }
    }

    public static func posixError(_ op: String, _ url: URL) -> Error {
        let code = errno
        return NSError(domain: NSPOSIXErrorDomain, code: Int(code),
                       userInfo: [NSLocalizedDescriptionKey: "\(op) \(url.path): \(String(cString: strerror(code)))"])
    }
}
