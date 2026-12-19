import Testing
@testable import GolemCore

private let owner: UInt32 = 501

private func randomFacts(_ g: inout SeededRandom) -> Facts {
    Facts(
        appleSilicon: Bool.random(using: &g),
        macOSMajor: Int.random(in: 24...29, using: &g),
        daemonUp: Bool.random(using: &g),
        agent: Bool.random(using: &g) ? AgentInfo(uid: owner, inputMonitoringGranted: Bool.random(using: &g)) : nil,
        fileVault: Bool.random(using: &g),
        autoLoginUID: [nil, owner, 502].randomElement(using: &g)!,
        ownerUID: Bool.random(using: &g) ? owner : nil,
        autorestartSupported: Bool.random(using: &g),
        powerAttachStart: Bool.random(using: &g),
        versions: Versions(cli: randomVersion(&g), daemon: randomVersion(&g), agent: randomVersion(&g),
                           homebrew: randomVersion(&g))
    )
}

private func randomVersion(_ g: inout SeededRandom) -> String? { ["1.0.0", "1.0.1", nil].randomElement(using: &g)! }

private func with(_ f: Facts, fileVault: Bool? = nil, autoLoginUID: UInt32?? = nil) -> Facts {
    Facts(appleSilicon: f.appleSilicon, macOSMajor: f.macOSMajor, daemonUp: f.daemonUp, agent: f.agent,
          fileVault: fileVault ?? f.fileVault, autoLoginUID: autoLoginUID ?? f.autoLoginUID, ownerUID: f.ownerUID,
          autorestartSupported: f.autorestartSupported, powerAttachStart: f.powerAttachStart, versions: f.versions)
}

private func with(_ f: Facts, daemonUp: Bool? = nil, agent: AgentInfo?? = nil, versions: Versions) -> Facts {
    Facts(appleSilicon: f.appleSilicon, macOSMajor: f.macOSMajor, daemonUp: daemonUp ?? f.daemonUp,
          agent: agent ?? f.agent, fileVault: f.fileVault, autoLoginUID: f.autoLoginUID, ownerUID: f.ownerUID,
          autorestartSupported: f.autorestartSupported, powerAttachStart: f.powerAttachStart, versions: versions)
}

private let sameVersions = Versions(cli: "1.2.3", daemon: "1.2.3", agent: "1.2.3", homebrew: "1.2.3")

private let ready = Facts(appleSilicon: true, macOSMajor: Readiness.currentMacOSMajor, daemonUp: true,
                          agent: AgentInfo(uid: owner, inputMonitoringGranted: true), fileVault: false,
                          autoLoginUID: owner, ownerUID: owner, autorestartSupported: true, powerAttachStart: false,
                          versions: sameVersions)

@Suite("Readiness warnings never become unmet items")
struct ReadinessTests {
    @Test(arguments: propertySeeds)
    func unmetItemsHaveActionAndWarningsNeverChangeItems(seed: UInt64) {
        var g = SeededRandom(seed: seed)
        for _ in 0..<propertyIterations {
            let f = randomFacts(&g)
            let r = readiness(f)
            for item in r.items {
                if case .unmet(let action, _) = item.state { #expect(!action.isEmpty) }
            }
            // FileVault on/off changes only warnings.
            #expect(readiness(with(f, fileVault: !f.fileVault)).items == r.items)
            // Automatic login off vs on for the owner changes only warnings.
            if f.ownerUID != nil && (f.autoLoginUID == nil || f.autoLoginUID == f.ownerUID) {
                let toggled: UInt32? = f.autoLoginUID == nil ? f.ownerUID : nil
                #expect(readiness(with(f, autoLoginUID: .some(toggled))).items == r.items)
            }
        }
    }

    @Test func allMetGivesExitZeroAndOnlyDiskWarning() {
        let r = readiness(ready)
        #expect(r.items.allSatisfy { $0.state == .met })
        #expect(r.items.map(\.name) == ["Daemon running", "Agent running", "Input Monitoring granted",
                                        "Supported platform", "Automatic login user is the owner", "Versions match"])
        #expect(r.warnings == [Readiness.diskReadableWarning])
        #expect(readinessExitCode(r.items) == 0)
    }

    @Test func inputMonitoringNeedsScreenAndDaemonNeedsRemoteLogin() {
        let f = Facts(appleSilicon: true, macOSMajor: Readiness.currentMacOSMajor, daemonUp: false,
                      agent: AgentInfo(uid: owner, inputMonitoringGranted: false), fileVault: true,
                      autoLoginUID: owner, ownerUID: owner, autorestartSupported: true, powerAttachStart: true,
                      versions: sameVersions)
        let r = readiness(f)
        #expect(r.items[0].state == .unmet(action: r.items[0].state.action!, needs: .remoteLogin))
        #expect(r.items[2].state == .unmet(action: r.items[2].state.action!, needs: .screen))
        #expect(readinessExitCode(r.items) == 1)
        #expect(r.warnings == [Readiness.cannotRecoverWarning])
    }

    @Test(arguments: [(false, Readiness.currentMacOSMajor), (true, Readiness.currentMacOSMajor - 2),
                      (true, Readiness.currentMacOSMajor + 1)])
    func unsupportedPlatformCannotBeMetAndKeepsExitZero(appleSilicon: Bool, major: Int) {
        let f = Facts(appleSilicon: appleSilicon, macOSMajor: major, daemonUp: true, agent: ready.agent,
                      fileVault: false, autoLoginUID: owner, ownerUID: owner, autorestartSupported: true,
                      powerAttachStart: false, versions: sameVersions)
        let r = readiness(f)
        guard case .cannotBeMet(let reason) = r.items[3].state else { Issue.record("expected cannotBeMet"); return }
        #expect(reason.contains("behaviour not guaranteed"))
        #expect(readinessExitCode(r.items) == 0)
    }

    @Test func previousMacOSIsSupported() {
        let f = with(ready)
        let prev = Facts(appleSilicon: true, macOSMajor: Readiness.currentMacOSMajor - 1, daemonUp: f.daemonUp,
                         agent: f.agent, fileVault: f.fileVault, autoLoginUID: f.autoLoginUID, ownerUID: f.ownerUID,
                         autorestartSupported: true, powerAttachStart: false)
        #expect(readiness(prev).items[3].state == .met)
    }

    @Test func autoLoginOffWarnsAndOtherUserIsUnmet() {
        let off = readiness(with(ready, autoLoginUID: .some(nil)))
        #expect(off.items[4].state == .met)
        #expect(off.warnings.contains(Readiness.cannotRecoverWarning))
        let other = readiness(with(ready, autoLoginUID: .some(502)))
        #expect(other.items[4].state.action != nil)
    }

    @Test func noAutoStartWarnsManualPowerOn() {
        let f = Facts(appleSilicon: true, macOSMajor: Readiness.currentMacOSMajor, daemonUp: true, agent: ready.agent,
                      fileVault: false, autoLoginUID: owner, ownerUID: owner, autorestartSupported: false,
                      powerAttachStart: false)
        #expect(readiness(f).warnings.contains(Readiness.manualPowerOnWarning))
    }

    /// The "Versions match" item is unmet exactly when `versionSkew` says so.
    @Test(arguments: propertySeeds)
    func versionsItemFollowsSkew(seed: UInt64) {
        var g = SeededRandom(seed: seed)
        for _ in 0..<propertyIterations {
            let f = randomFacts(&g)
            let item = readiness(f).items.first { $0.name == "Versions match" }!
            let skew = versionSkew(f.versions, daemonUp: f.daemonUp, agentUp: f.agent != nil)
            #expect((item.state == .met) == !skew)
            if skew { #expect(readinessExitCode(readiness(f).items) == 1) }
        }
    }

    @Test func skewIsUnmetWithReinstallActionAndListsVersions() {
        let f = with(ready, agent: .some(nil),
                     versions: Versions(cli: "1.2.3", daemon: "1.2.3", agent: "1.2.3", homebrew: "1.2.4"))
        let item = readiness(f).items.first { $0.name == "Versions match" }!
        guard case .unmet(let action, let needs) = item.state else { Issue.record("expected unmet"); return }
        #expect(needs == .remoteLogin)
        #expect(action.contains(Readiness.reinstallAction))
        // The stopped agent shows unknown even though a version was passed for it.
        #expect(action.contains("cli 1.2.3, daemon 1.2.3, agent unknown, homebrew 1.2.4"))
    }

    @Test func noSkewWithStoppedPartsIsMet() {
        let f = with(ready, daemonUp: false, agent: .some(nil), versions: Versions(cli: "9.9.9", homebrew: "1.2.3"))
        #expect(readiness(f).items.first { $0.name == "Versions match" }!.state == .met)
    }

    /// The boot preference text says nothing about a lid, so it reads right on a desktop Mac.
    @Test func manualPowerOnWarningHasNoLidWording() {
        let text = Readiness.manualPowerOnWarning.lowercased()
        for word in ["lid", "clamshell"] { #expect(!text.contains(word)) }
    }
}

extension ItemState {
    var action: String? { if case .unmet(let a, _) = self { a } else { nil } }
}
