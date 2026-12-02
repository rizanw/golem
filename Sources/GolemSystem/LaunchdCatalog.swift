import Darwin
import Foundation

/// Which process number belongs to which registered launchd service.
public protocol LaunchdCataloging: AnyObject, Sendable {
    /// Running services' labels by process number, from the system domain and the `gui` and
    /// `user` domains of each login user (uid 501 or above) in `uids`. Empty when nothing could ever be read.
    func labels(forUsers uids: Set<UInt32>) -> [Int32: String]
}

/// Parsing of `launchctl print <domain>` output. Not a stable format, so anything odd is skipped.
public enum LaunchdText {
    /// Running services in the `services = { … }` block: `<pid> <status> <label>` lines.
    ///
    /// A line that does not parse, a service that is not running (pid 0 or `-`) and a label
    /// starting `application.` (an app, not a service) are skipped.
    public static func runningServices(_ text: String) -> [Int32: String] {
        var out: [Int32: String] = [:]
        var inServices = false
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if !inServices {
                // Only the domain's own block, one tab in; nested `services` blocks are not it.
                if line == "services = {" && raw.hasPrefix("\t") && !raw.hasPrefix("\t\t") { inServices = true }
                continue
            }
            if line == "}" { break }
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count == 3, let pid = Int32(parts[0]), pid > 0,
                  parts[1] == "-" || Int32(parts[1]) != nil else { continue }
            let label = String(parts[2])
            if label.hasPrefix("application.") { continue }
            if out[pid] == nil { out[pid] = label }
        }
        return out
    }
}

/// The real catalogue: runs `/bin/launchctl print` per domain, at most every `rereadAfter`.
public final class LaunchdCatalog: LaunchdCataloging, @unchecked Sendable {
    public static let rereadAfter: TimeInterval = 5
    /// Seconds allowed for one whole read, all domains together.
    public static let timeLimit: TimeInterval = 0.5
    /// Login users; `_role` accounts and `nobody` (uid -2) are covered by the system domain.
    public static let loginUsers: ClosedRange<UInt32> = 501...UInt32(Int32.max)

    /// Runs `launchctl` with these arguments; `nil` when it fails or runs out of time.
    public typealias Runner = @Sendable (_ args: [String], _ timeLimit: TimeInterval) -> String?

    private let lock = NSLock()
    private let run: Runner
    private let now: @Sendable () -> Date
    private var lastRead: Date?
    private var lastUsers: Set<UInt32> = []
    /// The last good labels per domain, kept when a later read fails.
    private var byDomain: [String: [Int32: String]] = [:]
    private var merged: [Int32: String] = [:]

    public init(run: @escaping Runner = LaunchdCatalog.launchctl, now: @escaping @Sendable () -> Date = Date.init) {
        self.run = run
        self.now = now
    }

    public func labels(forUsers uids: Set<UInt32>) -> [Int32: String] {
        lock.lock()
        defer { lock.unlock() }
        let t = now()
        let users = uids.filter { Self.loginUsers.contains($0) }
        if let last = lastRead, t.timeIntervalSince(last) <= Self.rereadAfter, users.isSubset(of: lastUsers) {
            return merged
        }
        let domains = ["system"] + users.sorted().flatMap { ["gui/\($0)", "user/\($0)"] }
        // One budget for the whole read; a domain not read in time keeps its last labels.
        let deadline = t.addingTimeInterval(Self.timeLimit)
        for d in domains {
            let left = deadline.timeIntervalSince(now())
            guard left > 0 else { break }
            if let text = run(["print", d], left) {
                byDomain[d] = LaunchdText.runningServices(text)
            }
        }
        // Domains of users with no processes left are dropped. Merging in reverse order lets the
        // system domain win when a pid appears in more than one domain.
        merged = [:]
        for d in domains.reversed() {
            for (pid, label) in byDomain[d] ?? [:] { merged[pid] = label }
        }
        lastRead = t
        lastUsers = users
        return merged
    }

    /// Runs `/bin/launchctl`, stopping it after `timeLimit`; `nil` on failure or timeout.
    public static let launchctl: Runner = { args, limit in run("/bin/launchctl", args, limit: limit) }

    /// Runs a tool, stopping it after `limit`; its stdout, or `nil` on failure or timeout.
    ///
    /// Spawned with `POSIX_SPAWN_CLOEXEC_DEFAULT`, so the child inherits no descriptor but its
    /// stdout pipe: a web console connection it inherited would otherwise stay open after the
    /// daemon closed it.
    static func run(_ path: String, _ args: [String], limit: TimeInterval) -> String? {
        let deadline = Date().addingTimeInterval(limit)
        var fds: [Int32] = [-1, -1]
        guard pipe(&fds) == 0 else { return nil }
        let (r, w) = (fds[0], fds[1])
        let pid = ChildProcess.spawn(path, args, stdout: w)
        close(w)
        guard let pid else { close(r); return nil }

        var data = Data()
        var buf = [UInt8](repeating: 0, count: 65536)
        var timedOut = false
        while true {
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 { timedOut = true; break }
            var pfd = pollfd(fd: r, events: Int16(POLLIN), revents: 0)
            let ready = poll(&pfd, 1, Int32(max(1, (remaining * 1000).rounded(.up))))
            if ready < 0 { if errno == EINTR { continue }; timedOut = true; break }
            if ready == 0 { timedOut = true; break }
            let n = read(r, &buf, buf.count)
            if n > 0 { data.append(contentsOf: buf[0..<n]); continue }
            if n < 0 && errno == EINTR { continue }
            break  // EOF or a read error
        }
        close(r)
        // The output is complete; the child still has to exit within the limit.
        var status: Int32 = 0
        while !timedOut {
            let got = waitpid(pid, &status, WNOHANG)
            if got == pid { break }
            if got < 0 && errno != EINTR { return nil }
            if Date() >= deadline { timedOut = true; break }
            usleep(1_000)
        }
        if timedOut {
            kill(pid, SIGKILL)
            while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
            return nil
        }
        guard status == 0 else { return nil }  // exited normally with 0
        return String(decoding: data, as: UTF8.self)
    }
}

/// `posix_spawn` with no inherited descriptors: stdin, stdout and stderr are `/dev/null` unless given.
enum ChildProcess {
    /// The child's process number, or `nil` when it could not be started.
    static func spawn(_ path: String, _ args: [String], stdin: Int32? = nil, stdout: Int32? = nil,
                      stderr: Int32? = nil, env extra: [String] = []) -> pid_t? {
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        if let stdin {
            posix_spawn_file_actions_adddup2(&actions, stdin, 0)
        } else {
            posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        }
        if let stdout {
            posix_spawn_file_actions_adddup2(&actions, stdout, 1)
        } else {
            posix_spawn_file_actions_addopen(&actions, 1, "/dev/null", O_WRONLY, 0)
        }
        if let stderr {
            posix_spawn_file_actions_adddup2(&actions, stderr, 2)
        } else {
            posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)
        }
        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT))

        let argv: [UnsafeMutablePointer<CChar>?] = ([path] + args).map { strdup($0) } + [nil]
        // A fixed environment: nothing of the daemon's leaks, and the output is not localised.
        let env: [UnsafeMutablePointer<CChar>?] = ([String](["PATH=/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL=C"] + extra)).map { strdup($0) } + [nil]
        defer { (argv + env).forEach { free($0) } }
        var pid: pid_t = 0
        let rc = posix_spawn(&pid, path, &actions, &attr, argv, env)
        return rc == 0 ? pid : nil
    }
}
