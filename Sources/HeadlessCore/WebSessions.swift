import CryptoKit
import Foundation

/// Signed-in web console sessions, in memory only.
/// The table holds only the SHA-256 of each token; a daemon restart signs the owner out.
public struct WebSessions: Sendable {
    public static let idleLimit: TimeInterval = 7 * 24 * 3600

    struct Session: Equatable, Sendable {
        var generation: String
        var lastActive: Date
    }

    /// Keyed by SHA-256 of the raw token bytes.
    private(set) var table: [Data: Session] = [:]

    public init() {}

    /// Number of live entries (expired ones are removed lazily by `touch`).
    public var count: Int { table.count }

    /// Stores a session for `token` (32 random bytes from the caller) and returns it base64url-encoded.
    public mutating func create(generation: String, now: Date, token: Data) -> String {
        table[Self.digest(token)] = Session(generation: generation, lastActive: now)
        return Self.base64url(token)
    }

    /// True when `token` is known, was last active less than `idleLimit` ago and was made under
    /// `generation`; then moves its last activity to `now`. An idle-expired session is removed.
    public mutating func touch(_ token: String, generation: String, now: Date) -> Bool {
        guard let raw = Self.decode(token) else { return false }
        let key = Self.digest(raw)
        guard var s = table[key] else { return false }
        guard now.timeIntervalSince(s.lastActive) < Self.idleLimit else {
            table[key] = nil
            return false
        }
        guard s.generation == generation else { return false }
        s.lastActive = now
        table[key] = s
        return true
    }

    /// Ends one session (sign-out).
    public mutating func end(_ token: String) {
        guard let raw = Self.decode(token) else { return }
        table[Self.digest(raw)] = nil
    }

    /// Ends every session (password change).
    public mutating func endAll() { table.removeAll() }

    /// 32 bytes from the system CSPRNG, for `create`.
    public static func newToken() -> Data {
        var g = SystemRandomNumberGenerator()
        return Data((0..<32).map { _ in UInt8.random(in: .min ... .max, using: &g) })
    }

    static func digest(_ raw: Data) -> Data { Data(SHA256.hash(data: raw)) }

    static func base64url(_ d: Data) -> String {
        d.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func decode(_ s: String) -> Data? {
        guard !s.isEmpty, s.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else {
            return nil
        }
        var b = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b.count % 4 != 0 { b += "=" }
        return Data(base64Encoded: b)
    }
}
