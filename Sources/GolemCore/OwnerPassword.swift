import CommonCrypto
import Foundation

/// The stored form of the owner password: a PBKDF2-HMAC-SHA256 key, never the password.
/// `web-password.json` is this struct as JSON.
public struct PasswordRecord: Codable, Equatable, Sendable {
    /// 16 random bytes.
    public var salt: Data
    /// 32-byte PBKDF2-HMAC-SHA256 output.
    public var derivedKey: Data
    public var rounds: Int
    /// Random, set by every `OwnerPassword.hash`; sessions made under another generation are void.
    public var generation: String

    public init(salt: Data, derivedKey: Data, rounds: Int, generation: String) {
        self.salt = salt
        self.derivedKey = derivedKey
        self.rounds = rounds
        self.generation = generation
    }
}

/// Checks, hashes and verifies the owner password.
/// Every entry point NFC-normalises its input, so the same password typed on a phone or in a terminal matches.
public enum OwnerPassword {
    /// Minimum length, counted in Swift `Character`s (grapheme clusters), not bytes.
    public static let minLength = 12
    public static let defaultRounds = 600_000
    public static let saltLength = 16
    public static let keyLength = 32

    /// `.passwordTooShort` when `p` has fewer than `minLength` characters, else nil.
    public static func validate(_ p: String) -> CommandError? {
        normalise(p).count < minLength ? .passwordTooShort : nil
    }

    /// Derives a new record from `p` and `salt`, with a fresh random generation.
    public static func hash(_ p: String, salt: Data, rounds: Int = defaultRounds) -> PasswordRecord {
        PasswordRecord(
            salt: salt,
            derivedKey: derive(normalise(p), salt: salt, rounds: rounds),
            rounds: rounds,
            generation: randomBytes(16).map { String(format: "%02x", $0) }.joined()
        )
    }

    /// True when `p` matches `r`; compares in constant time and uses `r.rounds`.
    public static func verify(_ p: String, _ r: PasswordRecord) -> Bool {
        let key = derive(normalise(p), salt: r.salt, rounds: r.rounds)
        return constantTimeEqual(key, r.derivedKey)
    }

    public static func newSalt() -> Data { randomBytes(saltLength) }

    static func normalise(_ p: String) -> String { p.precomposedStringWithCanonicalMapping }

    static func derive(_ p: String, salt: Data, rounds: Int) -> Data {
        let password = Array(p.utf8)
        var out = [UInt8](repeating: 0, count: keyLength)
        let status = salt.withUnsafeBytes { saltBuf in
            password.withUnsafeBufferPointer { pw in
                CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2),
                    pw.baseAddress.map { UnsafeRawPointer($0).assumingMemoryBound(to: CChar.self) },
                    pw.count,
                    saltBuf.bindMemory(to: UInt8.self).baseAddress,
                    saltBuf.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                    UInt32(clamping: max(rounds, 1)),
                    &out,
                    out.count
                )
            }
        }
        precondition(status == kCCSuccess, "CCKeyDerivationPBKDF failed: \(status)")
        return Data(out)
    }

    static func constantTimeEqual(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for (x, y) in zip(a, b) { diff |= x ^ y }
        return diff == 0
    }

    static func randomBytes(_ n: Int) -> Data {
        var g = SystemRandomNumberGenerator()
        return Data((0..<n).map { _ in UInt8.random(in: .min ... .max, using: &g) })
    }
}
