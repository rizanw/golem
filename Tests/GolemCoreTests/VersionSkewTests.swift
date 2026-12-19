import Testing
@testable import GolemCore

private func randomVersion(_ g: inout SeededRandom) -> String? {
    // A small pool so equal versions turn up often.
    ["1.0.0", "1.0.1", "1.1.0", nil].randomElement(using: &g)!
}

private func randomVersions(_ g: inout SeededRandom) -> Versions {
    Versions(cli: randomVersion(&g), daemon: randomVersion(&g), agent: randomVersion(&g), homebrew: randomVersion(&g))
}

@Suite("Version skew depends only on known versions")
struct VersionSkewTests {
    /// Skew is true exactly when a running part reports no version, or the known versions differ.
    @Test(arguments: propertySeeds)
    func matchesTheRule(seed: UInt64) {
        var g = SeededRandom(seed: seed)
        for _ in 0..<propertyIterations {
            let v = randomVersions(&g)
            let daemonUp = Bool.random(using: &g), agentUp = Bool.random(using: &g)
            let running = [daemonUp ? Optional(v.daemon) : nil, agentUp ? Optional(v.agent) : nil].compactMap { $0 }
            let missing = running.contains(nil)
            let known = Set(running.compactMap { $0 } + [v.homebrew].compactMap { $0 })
            #expect(versionSkew(v, daemonUp: daemonUp, agentUp: agentUp) == (missing || known.count > 1), "\(v) \(daemonUp) \(agentUp)")
        }
    }

    /// Changing `cli` or a stopped part's version never changes the result.
    @Test(arguments: propertySeeds)
    func cliAndStoppedPartsDoNotCount(seed: UInt64) {
        var g = SeededRandom(seed: seed)
        for _ in 0..<propertyIterations {
            let v = randomVersions(&g)
            let daemonUp = Bool.random(using: &g), agentUp = Bool.random(using: &g)
            var w = v
            w.cli = randomVersion(&g)
            if !daemonUp { w.daemon = randomVersion(&g) }
            if !agentUp { w.agent = randomVersion(&g) }
            #expect(versionSkew(v, daemonUp: daemonUp, agentUp: agentUp)
                == versionSkew(w, daemonUp: daemonUp, agentUp: agentUp))
        }
    }

    @Test func examples() {
        let same = Versions(cli: "9.9.9", daemon: "1.2.3", agent: "1.2.3", homebrew: "1.2.3")
        #expect(!versionSkew(same, daemonUp: true, agentUp: true))
        #expect(versionSkew(Versions(daemon: "1.2.3", agent: "1.2.3", homebrew: "1.2.4"), daemonUp: true, agentUp: true))
        #expect(versionSkew(Versions(daemon: "1.2.3", agent: nil), daemonUp: true, agentUp: true))
        #expect(!versionSkew(Versions(daemon: "1.2.3", agent: nil), daemonUp: true, agentUp: false))
        #expect(!versionSkew(Versions(), daemonUp: false, agentUp: false))
        #expect(!versionSkew(Versions(daemon: "1.2.3", agent: "1.2.3"), daemonUp: true, agentUp: true))
    }
}
