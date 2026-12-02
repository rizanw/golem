import Foundation
import GolemCore

/// Loads the Golem pf anchor and keeps pf enabled. `/etc/pf.conf` is never edited:
/// the stock file already evaluates `com.apple/*` anchors.
public protocol PacketFiltering: Sendable {
    /// `pfctl -a com.apple/250.Golem -f -`, the rules on stdin; replaces the anchor's rules.
    func load(_ rules: String) throws
    /// `pfctl -E`: enables pf. The reference token it hands back is not kept, so pf stays enabled.
    func enable() throws
    /// `pfctl -s info`: true when its first line reads `Status: Enabled`.
    func isEnabled() throws -> Bool
}

/// A `pfctl` call that failed; the description is the reason shown and logged.
public enum PacketFilterError: Error, Equatable, CustomStringConvertible {
    case timedOut(command: String)
    case failed(command: String, message: String)

    public var description: String {
        switch self {
        case .timedOut(let c): return "`pfctl \(c)` did not answer within 5 s"
        case .failed(let c, let m): return m.isEmpty ? "`pfctl \(c)` failed" : "`pfctl \(c)` failed: \(m)"
        }
    }
}

public final class PacketFilter: PacketFiltering, @unchecked Sendable {
    public typealias Runner = @Sendable (_ path: String, _ args: [String], _ input: String?, _ deadline: Date) -> ToolResult

    public static let pfctl = "/sbin/pfctl"

    private let timeLimit: TimeInterval
    private let run: Runner
    private let now: @Sendable () -> Date

    public init(timeLimit: TimeInterval = 5,
                run: @escaping Runner = { path, args, input, deadline in
                    ToolRunner.run(path, args, deadline: deadline, input: input)
                },
                now: @escaping @Sendable () -> Date = Date.init) {
        self.timeLimit = timeLimit
        self.run = run
        self.now = now
    }

    public func load(_ rules: String) throws {
        try call(["-a", pfAnchor, "-f", "-"], input: rules)
    }

    public func enable() throws {
        try call(["-E"], input: nil)
    }

    public func isEnabled() throws -> Bool {
        Self.statusEnabled(try call(["-s", "info"], input: nil))
    }

    /// Parses `pfctl -s info`: `Status: Enabled for 0 days …` or `Status: Disabled`.
    static func statusEnabled(_ info: String) -> Bool {
        info.split(separator: "\n").contains { $0.hasPrefix("Status: Enabled") }
    }

    @discardableResult
    private func call(_ args: [String], input: String?) throws -> String {
        let command = args.joined(separator: " ")
        switch run(Self.pfctl, args, input, now().addingTimeInterval(timeLimit)) {
        case .exited(0, let out, _):
            return out
        case .exited(_, let out, let err):
            let message = (err.isEmpty ? out : err).trimmingCharacters(in: .whitespacesAndNewlines)
            throw PacketFilterError.failed(command: command, message: String(message.prefix(300)))
        case .timedOut:
            throw PacketFilterError.timedOut(command: command)
        case .notStarted:
            throw PacketFilterError.failed(command: command, message: "could not be started")
        }
    }
}
