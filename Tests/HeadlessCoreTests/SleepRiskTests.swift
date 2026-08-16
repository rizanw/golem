import Testing
@testable import HeadlessCore

private func randomRisk(_ g: inout SeededRandom) -> SleepRiskInput {
    SleepRiskInput(
        lid: [LidState.open, .closed, .none].randomElement(using: &g)!,
        restoredSleepDisabled: Bool.random(using: &g),
        onMains: Bool.random(using: &g),
        externalDisplay: Bool.random(using: &g)
    )
}

@Suite("Confirmation is demanded exactly when the Mac would sleep")
struct SleepRiskTests {
    @Test(arguments: propertySeeds)
    func wouldSleepDefinition(seed: UInt64) {
        var g = SeededRandom(seed: seed)
        for _ in 0..<propertyIterations {
            let i = randomRisk(&g)
            let expected = i.lid == .closed && !i.restoredSleepDisabled && !(i.onMains && i.externalDisplay)
            #expect(wouldSleep(i) == expected)
        }
    }

    @Test(arguments: propertySeeds)
    func setModeOffCarriedOutIffConfirmedOrSafe(seed: UInt64) {
        var g = SeededRandom(seed: seed)
        for _ in 0..<propertyIterations {
            let risk = randomRisk(&g)
            let confirm = Bool.random(using: &g)
            var s = State.initial
            s.headlessMode = true
            let after = needsConfirmation(.setMode(false), risk: risk, confirm: confirm)
                ? s
                : (try? apply(.setMode(false), to: s).get()) ?? s
            let carriedOut = after.headlessMode == false
            #expect(carriedOut == (confirm || !wouldSleep(risk)))
            if !carriedOut { #expect(after == s) }
        }
    }

    @Test func otherCommandsNeverNeedConfirmation() {
        let risky = SleepRiskInput(lid: .closed, restoredSleepDisabled: false, onMains: false, externalDisplay: false)
        #expect(wouldSleep(risky))
        #expect(!needsConfirmation(.setMode(true), risk: risky, confirm: false))
        #expect(!needsConfirmation(.setThreshold(10), risk: risky, confirm: false))
        #expect(!needsConfirmation(.setProtection(.mic, false), risk: risky, confirm: false))
    }

    /// No lid, or an unreadable one, reads `.none`, so the lid warning is only ever asked for with the
    /// lid closed; `.none` and `.open` never ask, whatever the other inputs.
    @Test func neverWouldSleepUnlessLidClosed() {
        for lid in [LidState.none, .open] {
            for sleepDisabled in [false, true] {
                for onMains in [false, true] {
                    for external in [false, true] {
                        let i = SleepRiskInput(lid: lid, restoredSleepDisabled: sleepDisabled, onMains: onMains,
                                               externalDisplay: external)
                        #expect(!wouldSleep(i))
                        #expect(!needsConfirmation(.setMode(false), risk: i, confirm: false))
                    }
                }
            }
        }
    }

    @Test func clamshellDoesNotSleep() {
        #expect(!wouldSleep(SleepRiskInput(lid: .closed, restoredSleepDisabled: false, onMains: true, externalDisplay: true)))
        #expect(wouldSleep(SleepRiskInput(lid: .closed, restoredSleepDisabled: false, onMains: false, externalDisplay: true)))
        #expect(!wouldSleep(SleepRiskInput(lid: .none, restoredSleepDisabled: false, onMains: false, externalDisplay: false)))
    }
}
