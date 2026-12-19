import Foundation
import Testing
@testable import GolemSystem

private struct Seeded: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

private let seeds: [UInt64] = [1, 42, 0xDEAD_BEEF]
private let iterations = 500

private func randomVersion(_ g: inout Seeded) -> String {
    let core = (0..<3).map { _ in String(Int.random(in: 0...120, using: &g)) }.joined(separator: ".")
    switch Int.random(in: 0..<4, using: &g) {
    case 0: return core + "-rc." + String(Int.random(in: 1...9, using: &g))
    case 1: return core + "-dev"
    default: return core
    }
}

private func randomPrefix(_ g: inout Seeded) -> String {
    ["../", "/opt/homebrew/", "/usr/local/", ""].randomElement(using: &g)!
}

@Suite("Homebrew keg version parse")
struct HomebrewTests {
    /// A keg path `Cellar/golem/<version>`, with or without a Homebrew revision suffix like `_2`,
    /// gives back the version.
    @Test(arguments: seeds)
    func kegTargetParsesToVersion(seed: UInt64) {
        var g = Seeded(state: seed)
        for _ in 0..<iterations {
            let v = randomVersion(&g)
            let prefix = randomPrefix(&g)
            #expect(Homebrew.version(fromLinkTarget: "\(prefix)Cellar/golem/\(v)") == v)
            let n = Int.random(in: 1...30, using: &g)
            #expect(Homebrew.version(fromLinkTarget: "\(prefix)Cellar/golem/\(v)_\(n)") == v)
        }
    }

    /// Anything else (another formula, the wrong folder, a path inside the keg, a different case)
    /// is not a golem keg and gives nil.
    @Test(arguments: seeds)
    func otherTargetsGiveNil(seed: UInt64) {
        var g = Seeded(state: seed)
        for _ in 0..<iterations {
            let v = randomVersion(&g)
            let prefix = randomPrefix(&g)
            let other = [
                "\(prefix)Cellar/othertool/\(v)", "\(prefix)Kegs/golem/\(v)", "\(prefix)Cellar/golem",
                "\(prefix)Cellar/golem/\(v)/bin", "\(prefix)golem/\(v)", "\(prefix)Cellar/Golem/\(v)",
            ].randomElement(using: &g)!
            #expect(Homebrew.version(fromLinkTarget: other) == nil, "\(other)")
        }
    }

    /// Edge cases: only a trailing slash after a real version still parses; the rest give nil.
    @Test(arguments: ["", "Cellar/golem/", "Cellar/golem/_1", "Cellar/golem/..", "Cellar/golem/latest",
                      "Cellar/golem/1.2.3 x", "../Cellar/golem/1.2.3/"])
    func malformedTargets(target: String) {
        let expected: String? = target == "../Cellar/golem/1.2.3/" ? "1.2.3" : nil
        #expect(Homebrew.version(fromLinkTarget: target) == expected)
    }

    @Test func readsTheOptLink() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(Homebrew.installedVersion(prefix: root.path) == nil)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("opt"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent("opt/golem").path,
                                                   withDestinationPath: "../Cellar/golem/1.4.0_2")
        #expect(Homebrew.installedVersion(prefix: root.path) == "1.4.0")
    }
}
