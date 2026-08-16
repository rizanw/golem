import Testing
@testable import HeadlessCore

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
        powerAttachStart: Bool.random(using: &g)
    )
}

private func with(_ f: Facts, fileVault: Bool? = nil, autoLoginUID: UInt32?? = nil) -> Facts {
    Facts(appleSilicon: f.appleSilicon, macOSMajor: f.macOSMajor, daemonUp: f.daemonUp, agent: f.agent,
          fileVault: fileVault ?? f.fileVault, autoLoginUID: autoLoginUID ?? f.autoLoginUID, ownerUID: f.ownerUID,
          autorestartSupported: f.autorestartSupported, powerAttachStart: f.powerAttachStart)
}

private let ready = Facts(appleSilicon: true, macOSMajor: Readiness.currentMacOSMajor, daemonUp: true,
                          agent: AgentInfo(uid: owner, inputMonitoringGranted: true), fileVault: false,
                          autoLoginUID: owner, ownerUID: owner, autorestartSupported: true, powerAttachStart: false)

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
            // Automatic login off vs on for the Owner changes only warnings.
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
                                        "Supported platform", "Automatic login user is the Owner"])
        #expect(r.warnings == [Readiness.diskReadableWarning])
        #expect(readinessExitCode(r.items) == 0)
    }

    @Test func inputMonitoringNeedsScreenAndDaemonNeedsRemoteLogin() {
        let f = Facts(appleSilicon: true, macOSMajor: Readiness.currentMacOSMajor, daemonUp: false,
                      agent: AgentInfo(uid: owner, inputMonitoringGranted: false), fileVault: true,
                      autoLoginUID: owner, ownerUID: owner, autorestartSupported: true, powerAttachStart: true)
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
                      powerAttachStart: false)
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

    /// The boot preference text says nothing about a lid, so it reads right on a desktop Mac.
    @Test func manualPowerOnWarningHasNoLidWording() {
        let text = Readiness.manualPowerOnWarning.lowercased()
        for word in ["lid", "clamshell"] { #expect(!text.contains(word)) }
    }
}

extension ItemState {
    var action: String? { if case .unmet(let a, _) = self { a } else { nil } }
}
