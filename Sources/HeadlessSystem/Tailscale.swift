import Foundation
import HeadlessCore

/// Reads Tailscale's state and adds or removes our one :443 serve handler.
public protocol TailscaleControlling: Sendable {
    /// Never throws; whatever could not be read is nil.
    func facts() -> TailscaleFacts
    /// `serve --bg --https=443 http://127.0.0.1:{port}`.
    func openServe(toLocalPort port: UInt16) throws
    /// `serve --https=443 off`; called only when serve is `.ours`.
    func closeServe() throws
}

/// A `tailscale` call that failed. The description is the text shown as the reason and logged.
public enum TailscaleError: Error, Equatable, CustomStringConvertible {
    case notInstalled
    case timedOut(command: String)
    case failed(command: String, message: String)

    public var description: String {
        switch self {
        case .notInstalled: return "Tailscale is not installed"
        case .timedOut(let c): return "`tailscale \(c)` did not answer within 5 s"
        case .failed(let c, let m): return m.isEmpty ? "`tailscale \(c)` failed" : "`tailscale \(c)` failed: \(m)"
        }
    }

    /// The short text shown to the owner as the reason; the log keeps `description` with the command.
    public var reason: String {
        switch self {
        case .notInstalled: return "Tailscale is not installed"
        case .timedOut: return "Tailscale did not answer within 5 s"
        case .failed(_, let m):
            let text = m.trimmingCharacters(in: .whitespacesAndNewlines)
            let short = text.hasSuffix(".") ? String(text.dropLast()) : text
            return short.isEmpty ? "Tailscale refused the change" : short
        }
    }
}

/// How a tool run ended.
public enum ToolResult: Equatable, Sendable {
    case exited(status: Int32, stdout: String, stderr: String)
    case timedOut
    /// The binary could not be started.
    case notStarted
}

/// Parsing of `tailscale status --json` and `tailscale serve status --json`.
public enum TailscaleParse {
    /// Backend state and `Self.DNSName` without its trailing dot. Unknown states and an empty name are nil;
    /// text that is not a JSON object gives `(nil, nil)`.
    public static func status(_ text: String) -> (backend: TailscaleFacts.Backend?, dnsName: String?) {
        guard let obj = object(text) else { return (nil, nil) }
        let backend: TailscaleFacts.Backend?
        switch obj["BackendState"] as? String {
        case "Running": backend = .running
        case "NeedsLogin": backend = .needsLogin
        case "Stopped": backend = .stopped
        default: backend = nil
        }
        var name = (obj["Self"] as? [String: Any])?["DNSName"] as? String
        if let n = name, n.hasSuffix(".") { name = String(n.dropLast()) }
        if name?.isEmpty == true { name = nil }
        return (backend, name)
    }

    /// Who owns :443. `.ours` exactly when :443 is plain HTTPS with only the `/` handler proxying to
    /// `http://127.0.0.1:{webPort}` and no Funnel; any other :443 config is `.foreign`; nothing on :443
    /// is `.absent`; text that is not a JSON object is nil. Empty output means no serve config.
    public static func serve(_ text: String, webPort: UInt16) -> TailscaleFacts.Serve? {
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .absent }
        guard let obj = object(text) else { return nil }

        let tcp = (obj["TCP"] as? [String: Any])?["443"]
        let web = (obj["Web"] as? [String: Any] ?? [:]).filter { $0.key.hasSuffix(":443") }
        let funnel = (obj["AllowFunnel"] as? [String: Any] ?? [:])
            .contains { $0.key.hasSuffix(":443") && ($0.value as? Bool) == true }
        if tcp == nil && web.isEmpty { return .absent }

        guard let tcpEntry = tcp as? [String: Any], tcpEntry.count == 1, tcpEntry["HTTPS"] as? Bool == true,
              web.count == 1, !funnel,
              let handlers = (web.first?.value as? [String: Any])?["Handlers"] as? [String: Any],
              handlers.count == 1,
              let root = handlers["/"] as? [String: Any], root.count == 1,
              root["Proxy"] as? String == "http://127.0.0.1:\(webPort)"
        else { return .foreign }
        return .ours
    }

    private static func object(_ text: String) -> [String: Any]? {
        guard let data = text.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}

/// The real adapter. Each call runs as root first; on an access error it is retried as the
/// owner through `launchctl asuser {uid}`. Both attempts share one time limit.
public final class Tailscale: TailscaleControlling, @unchecked Sendable {
    public typealias Runner = @Sendable (_ path: String, _ args: [String], _ deadline: Date) -> ToolResult

    /// App build first, then the CLI build (Homebrew on Apple silicon, then Intel).
    public static let binaries = [
        "/Applications/Tailscale.app/Contents/MacOS/Tailscale",
        "/opt/homebrew/bin/tailscale",
        "/usr/local/bin/tailscale",
    ]

    private let ownerUID: UInt32?
    private let webPort: UInt16
    private let timeLimit: TimeInterval
    private let candidates: [String]
    private let isExecutable: @Sendable (String) -> Bool
    private let run: Runner
    private let now: @Sendable () -> Date

    public init(ownerUID: UInt32?, webPort: UInt16, timeLimit: TimeInterval = 5,
                binaries: [String] = Tailscale.binaries,
                isExecutable: @escaping @Sendable (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) },
                run: @escaping Runner = Tailscale.runTool,
                now: @escaping @Sendable () -> Date = Date.init) {
        self.ownerUID = ownerUID
        self.webPort = webPort
        self.timeLimit = timeLimit
        self.candidates = binaries
        self.isExecutable = isExecutable
        self.run = run
        self.now = now
    }

    /// The first build found, or nil when Tailscale is not installed.
    public func binary() -> String? { candidates.first(where: isExecutable) }

    public func facts() -> TailscaleFacts {
        guard let bin = binary() else {
            return TailscaleFacts(installed: false, backend: nil, dnsName: nil, serve: nil)
        }
        var failure: String?
        func read(_ args: [String]) -> String? {
            do { return try call(bin, args) } catch {
                if failure == nil { failure = String(describing: error) }
                return nil
            }
        }
        let status = read(["status", "--json"]).map(TailscaleParse.status)
        let serve = read(["serve", "status", "--json"]).flatMap { TailscaleParse.serve($0, webPort: webPort) }
        return TailscaleFacts(installed: true, backend: status?.backend, dnsName: status?.dnsName, serve: serve,
                              readFailure: failure)
    }

    public func openServe(toLocalPort port: UInt16) throws {
        guard let bin = binary() else { throw TailscaleError.notInstalled }
        try call(bin, ["serve", "--bg", "--https=443", "http://127.0.0.1:\(port)"])
    }

    public func closeServe() throws {
        guard let bin = binary() else { throw TailscaleError.notInstalled }
        try call(bin, ["serve", "--https=443", "off"])
    }

    /// Runs one command, as root then (on an access error) as the owner, within one time limit; its stdout.
    @discardableResult
    func call(_ bin: String, _ args: [String]) throws -> String {
        let command = args.joined(separator: " ")
        let deadline = now().addingTimeInterval(timeLimit)
        var result = run(bin, args, deadline)
        if case .exited(let status, _, let err) = result, status != 0, Self.isAccessError(err), let uid = ownerUID {
            result = run("/bin/launchctl", ["asuser", String(uid), bin] + args, deadline)
        }
        switch result {
        case .exited(0, let out, _):
            return out
        case .exited(_, let out, let err):
            let message = (err.isEmpty ? out : err).trimmingCharacters(in: .whitespacesAndNewlines)
            throw TailscaleError.failed(command: command, message: String(message.prefix(300)))
        case .timedOut:
            throw TailscaleError.timedOut(command: command)
        case .notStarted:
            throw TailscaleError.failed(command: command, message: "could not be started")
        }
    }

    /// True when the CLI could not reach or was refused by the Tailscale service, which is what root sees
    /// when the service belongs to the owner's session.
    static func isAccessError(_ stderr: String) -> Bool {
        let t = stderr.lowercased()
        return ["access denied", "permission denied", "operation not permitted", "failed to connect",
                "is tailscale running", "not running"].contains { t.contains($0) }
    }

    /// Without a shell-like environment the app build's binary starts as the GUI app and never answers;
    /// this makes it act as the CLI, also under `launchctl asuser`.
    static let cliEnvironment = ["TAILSCALE_BE_CLI=1"]

    /// Runs a tool with stdout and stderr captured, killing it at `deadline`.
    public static let runTool: Runner = { path, args, deadline in
        ToolRunner.run(path, args, deadline: deadline, env: cliEnvironment)
    }
}

/// Runs a tool with stdout and stderr captured and optional stdin, killing it at `deadline`.
public enum ToolRunner {
    public static func run(_ path: String, _ args: [String], deadline: Date,
                           env: [String] = [], input: String? = nil) -> ToolResult {
        var inFds: [Int32] = [-1, -1]
        if input != nil { guard pipe(&inFds) == 0 else { return .notStarted } }
        defer { if input != nil { close(inFds[0]) } }
        var outFds: [Int32] = [-1, -1], errFds: [Int32] = [-1, -1]
        guard pipe(&outFds) == 0 else { if input != nil { close(inFds[1]) }; return .notStarted }
        guard pipe(&errFds) == 0 else {
            close(outFds[0]); close(outFds[1]); if input != nil { close(inFds[1]) }; return .notStarted
        }
        let pid = ChildProcess.spawn(path, args, stdin: input != nil ? inFds[0] : nil,
                                     stdout: outFds[1], stderr: errFds[1], env: env)
        close(outFds[1]); close(errFds[1])
        if let input {
            // Small inputs (pf rules) fit in the pipe buffer, so this write does not block.
            if pid != nil {
                let bytes = Array(input.utf8)
                var off = 0
                while off < bytes.count {
                    let n = bytes[off...].withUnsafeBytes { write(inFds[1], $0.baseAddress, $0.count) }
                    if n < 0 { if errno == EINTR { continue }; break }
                    off += n
                }
            }
            close(inFds[1])
        }
        guard let pid else { close(outFds[0]); close(errFds[0]); return .notStarted }
        var out = Data(), err = Data()
        var open: [Int32] = [outFds[0], errFds[0]]
        var buf = [UInt8](repeating: 0, count: 65536)
        var timedOut = false
        while !open.isEmpty {
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 { timedOut = true; break }
            var pfds = open.map { pollfd(fd: $0, events: Int16(POLLIN), revents: 0) }
            let ready = poll(&pfds, nfds_t(pfds.count), Int32(max(1, (remaining * 1000).rounded(.up))))
            if ready < 0 { if errno == EINTR { continue }; timedOut = true; break }
            if ready == 0 { timedOut = true; break }
            for p in pfds where p.revents != 0 {
                let n = read(p.fd, &buf, buf.count)
                if n > 0 {
                    if p.fd == outFds[0] { out.append(contentsOf: buf[0..<n]) } else { err.append(contentsOf: buf[0..<n]) }
                } else if !(n < 0 && errno == EINTR) {
                    close(p.fd)
                    open.removeAll { $0 == p.fd }
                }
            }
        }
        open.forEach { close($0) }

        var status: Int32 = 0
        while !timedOut {
            let got = waitpid(pid, &status, WNOHANG)
            if got == pid { break }
            if got < 0 && errno != EINTR { return .notStarted }
            if Date() >= deadline { timedOut = true; break }
            usleep(1_000)
        }
        if timedOut {
            kill(pid, SIGKILL)
            while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
            return .timedOut
        }
        // A normal exit keeps its code; a signal reads as a failure.
        let code: Int32 = (status & 0x7f) == 0 ? (status >> 8) & 0xff : 128 + (status & 0x7f)
        return .exited(status: code, stdout: String(decoding: out, as: UTF8.self),
                       stderr: String(decoding: err, as: UTF8.self))
    }
}
