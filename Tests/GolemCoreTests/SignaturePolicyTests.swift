import Testing
@testable import GolemCore

private let release = String(repeating: "ab", count: 32)
private let other = String(repeating: "cd", count: 32)

private func randomFacts(_ g: inout SeededRandom) -> [SignatureFacts] {
    // Usually all three programs, sometimes one dropped or a stray extra, with mostly good signatures.
    var names = signedPrograms
    if Int.random(in: 0..<6, using: &g) == 0 { names.remove(at: Int.random(in: 0..<names.count, using: &g)) }
    if Int.random(in: 0..<8, using: &g) == 0 { names.append("extra") }
    let shared = [release, other].randomElement(using: &g)!
    return names.map { name in
        SignatureFacts(path: "/tmp/dist/\(name)",
                       valid: Int.random(in: 0..<10, using: &g) != 0,
                       adHoc: Int.random(in: 0..<10, using: &g) == 0,
                       leafSHA256: [shared, shared, shared, shared, release, other, nil].randomElement(using: &g)!)
    }
}

private func isRefuse(_ v: SignatureVerdict) -> Bool {
    if case .refuse = v { return true }
    return false
}

@Suite("Install never copies a mixed or ad-hoc set")
struct SignaturePolicyTests {
    /// The verdict matches the rule for any list of facts.
    @Test(arguments: propertySeeds)
    func matchesTheRule(seed: UInt64) {
        var g = SeededRandom(seed: seed)
        for _ in 0..<propertyIterations {
            let facts = randomFacts(&g)
            let names = Set(facts.map { $0.path.split(separator: "/").last.map(String.init)! })
            let complete = signedPrograms.allSatisfy(names.contains)
            let allGood = facts.allSatisfy { $0.valid && !$0.adHoc && $0.leafSHA256 != nil }
            let certs = Set(facts.compactMap(\.leafSHA256))
            let verdict = signatureVerdict(facts, release: release)
            if !complete || !allGood || certs.count != 1 {
                #expect(isRefuse(verdict), "\(facts)")
            } else if certs == [release] {
                #expect(verdict == .install, "\(facts)")
            } else {
                guard case .installWithWarning(let text) = verdict else {
                    Issue.record("expected a warning for \(facts)")
                    continue
                }
                #expect(text.contains("Input Monitoring"))
            }
        }
    }

    /// Reordering the programs never changes the verdict.
    @Test(arguments: propertySeeds)
    func orderDoesNotMatter(seed: UInt64) {
        var g = SeededRandom(seed: seed)
        for _ in 0..<propertyIterations {
            let facts = randomFacts(&g)
            let a = signatureVerdict(facts, release: release)
            let b = signatureVerdict(facts.shuffled(using: &g), release: release)
            #expect(isRefuse(a) == isRefuse(b) && (a == .install) == (b == .install), "\(facts)")
        }
    }

    @Test func releaseSignedSetInstalls() {
        let facts = signedPrograms.map { SignatureFacts(path: "/d/\($0)", valid: true, adHoc: false, leafSHA256: release) }
        #expect(signatureVerdict(facts, release: release) == .install)
    }

    @Test func refusalNamesTheProgram() {
        var facts = signedPrograms.map { SignatureFacts(path: "/d/\($0)", valid: true, adHoc: false, leafSHA256: release) }
        facts[2] = SignatureFacts(path: "/d/GolemAgent.app", valid: true, adHoc: true, leafSHA256: nil)
        #expect(signatureVerdict(facts, release: release) == .refuse("GolemAgent.app is ad-hoc signed, with no certificate behind it"))
    }

    /// With no release certificate yet, even a consistent set only installs with the warning.
    @Test func emptyReleaseFingerprintAlwaysWarns() {
        let facts = signedPrograms.map { SignatureFacts(path: "/d/\($0)", valid: true, adHoc: false, leafSHA256: "") }
        #expect(!isRefuse(signatureVerdict(facts, release: "")))
        #expect(signatureVerdict(facts, release: "") != .install)
    }

    @Test func fingerprintFormat() {
        let s = ReleaseCertificate.sha256
        #expect(s.isEmpty || (s.count == 64 && s.allSatisfy { "0123456789abcdef".contains($0) }))
    }
}
