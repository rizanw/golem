import Foundation
import Testing
@testable import HeadlessCore

private let testRounds = 1_000
private let alphabet: [Character] = Array("abcXYZ019 !é") + ["e\u{301}", "🙂", "中"]

private func randomPassword(_ g: inout SeededRandom, maxLength: Int = 20) -> String {
    String((0..<Int.random(in: 0...maxLength, using: &g)).map { _ in alphabet.randomElement(using: &g)! })
}

private func salt(_ g: inout SeededRandom) -> Data {
    Data((0..<16).map { _ in UInt8.random(in: .min ... .max, using: &g) })
}

@Suite("Passwords shorter than 12 characters are never accepted")
struct OwnerPasswordTests {
    @Test(arguments: propertySeeds)
    func validateRefusesExactlyShortPasswords(seed: UInt64) {
        var g = SeededRandom(seed: seed)
        for _ in 0..<propertyIterations {
            let p = randomPassword(&g)
            #expect((OwnerPassword.validate(p) == .passwordTooShort) == (p.count < 12))
            #expect(OwnerPassword.validate(p) == nil || OwnerPassword.validate(p) == .passwordTooShort)
        }
    }

    @Test(arguments: [(String(repeating: "a", count: 11), false), (String(repeating: "a", count: 12), true),
                      ("", false), (String(repeating: "e\u{301}", count: 12), true),
                      (String(repeating: "🙂", count: 11), false)])
    func lengthBoundaries(p: String, accepted: Bool) {
        #expect((OwnerPassword.validate(p) == nil) == accepted)
    }

    @Test(arguments: propertySeeds)
    func verifyAcceptsOnlyTheSamePassword(seed: UInt64) {
        var g = SeededRandom(seed: seed)
        for _ in 0..<20 {
            var p = randomPassword(&g, maxLength: 24)
            while OwnerPassword.validate(p) != nil { p += "x" }
            let r = OwnerPassword.hash(p, salt: salt(&g), rounds: testRounds)
            #expect(OwnerPassword.verify(p, r))
            for _ in 0..<5 {
                let q = randomPassword(&g, maxLength: 24)
                if OwnerPassword.normalise(q) != OwnerPassword.normalise(p) {
                    #expect(!OwnerPassword.verify(q, r))
                }
            }
            #expect(!OwnerPassword.verify(p + "x", r))
            #expect(!OwnerPassword.verify(String(p.dropLast()), r))
        }
    }

    @Test func nfcAndNfdFormsMatch() {
        let composed = "caf\u{E9}-password-1"
        let decomposed = "cafe\u{301}-password-1"
        #expect(composed.unicodeScalars.count != decomposed.unicodeScalars.count)
        let r = OwnerPassword.hash(decomposed, salt: OwnerPassword.newSalt(), rounds: testRounds)
        #expect(OwnerPassword.verify(composed, r))
        #expect(OwnerPassword.verify(decomposed, r))
    }

    @Test func recordShapeAndFreshGeneration() throws {
        let s = OwnerPassword.newSalt()
        let a = OwnerPassword.hash("correct horse battery", salt: s, rounds: testRounds)
        let b = OwnerPassword.hash("correct horse battery", salt: s, rounds: testRounds)
        #expect(a.salt.count == 16)
        #expect(a.derivedKey.count == 32)
        #expect(a.rounds == testRounds)
        #expect(a.derivedKey == b.derivedKey)
        #expect(a.generation != b.generation)
        #expect(!a.generation.isEmpty)
        let back = try JSONDecoder().decode(PasswordRecord.self, from: JSONEncoder().encode(a))
        #expect(back == a)
    }

    @Test func verifyUsesRecordRounds() {
        let s = OwnerPassword.newSalt()
        var r = OwnerPassword.hash("correct horse battery", salt: s, rounds: testRounds)
        #expect(OwnerPassword.verify("correct horse battery", r))
        r.rounds = testRounds + 1
        #expect(!OwnerPassword.verify("correct horse battery", r))
    }

    @Test func knownVector() {
        // RFC 7914 §11 PBKDF2-HMAC-SHA256 test vector: P="passwd", S="salt", c=1, dkLen=64 (first 32 bytes).
        let key = OwnerPassword.derive("passwd", salt: Data("salt".utf8), rounds: 1)
        let hex = key.map { String(format: "%02x", $0) }.joined()
        #expect(hex == "55ac046e56e3089fec1691c22544b605f94185216dde0465e68b9d57c20dacbc")
    }
}
