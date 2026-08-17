import Foundation
import Testing
import HeadlessCore
import HeadlessSystem
@testable import headlessd

/// A clock the test advances by hand.
final class FakeClock {
    var t = Date(timeIntervalSince1970: 1_800_000_000)
    func advance(_ s: TimeInterval) { t += s }
}

private struct GuardRig {
    let clock = FakeClock()
    let store: FakeStore
    let power = FakePowerControl()
    let source: FakePowerSource
    let agent = FakeAgent()
    let c: Controller

    init(power ps: PowerState = .mains, threshold: Int = 20, mode: Bool = true) {
        var s = State.initial
        s.lowBatteryThreshold = threshold
        store = FakeStore(s)
        source = FakePowerSource(ps)
        power.lid = .open
        let clock = self.clock
        c = Controller(store: store, power: power, source: source, agent: agent, now: { clock.t }, log: { _ in })
        source.observe { [c] in c.systemEvent(.powerSourceChanged) }
        if mode { _ = c.handle(.command(.setMode(true), confirm: false), peer: .root) }
        power.calls = []
    }

    func tick() { clock.advance(30); c.systemEvent(.tick) }
    var sleeps: Int { power.calls.filter { $0 == .sleepNow }.count }
}

@Suite("Battery_Guard in the daemon")
struct BatteryGuardTests {
    @Test func lowBatterySleepsAndRecordsBeforeSleeping() {
        let r = GuardRig(power: .battery(percent: 50))
        r.clock.advance(100)
        r.source.set(.battery(percent: 20))
        #expect(r.sleeps == 1)
        #expect(r.store.saved?.guardRecord == GuardRecord(at: r.clock.t, batteryPercent: 20))
        #expect(r.store.saved?.guardEpisodeActive == true)
        #expect(r.store.saved?.headlessMode == true)
        #expect(r.power.calls == [.setSleepDisabled(false), .holdIdleAssertion(false),
                                  .scheduleWake(r.clock.t + 1800), .sleepNow])
    }

    @Test func aboveThresholdStaysAwake() {
        let r = GuardRig(power: .battery(percent: 50))
        r.source.set(.battery(percent: 21))
        r.tick()
        #expect(r.sleeps == 0)
        #expect(r.power.sleepDisabledValue && r.power.assertionHeld)
    }

    @Test func tickCatchesLowBatteryWithoutNotification() {
        let r = GuardRig(power: .battery(percent: 50))
        r.source.state = .battery(percent: 10)   // no notification
        r.tick()
        #expect(r.sleeps == 1)
    }

    @Test func inactiveWhileModeOff() {
        let r = GuardRig(power: .battery(percent: 5), mode: false)
        r.source.set(.battery(percent: 4))
        r.tick()
        #expect(r.power.calls.isEmpty)
        #expect(r.store.saved?.guardRecord == nil)
    }

    @Test func refusedSleepIsRetriedAndTickDoesNotRearm() {
        let r = GuardRig(power: .battery(percent: 50))
        r.power.failSleepNow = PowerControlError("refused")
        r.source.set(.battery(percent: 15))
        #expect(r.sleeps == 1)
        r.tick()
        #expect(r.sleeps == 2)
        #expect(r.power.sleepDisabledValue == false)
        #expect(r.power.assertionHeld == false)
        #expect(!r.power.calls.contains(.setSleepDisabled(true)))
    }

    @Test func oneRecordPerEpisode() {
        let r = GuardRig(power: .battery(percent: 50))
        r.source.set(.battery(percent: 18))
        let first = r.store.saved?.guardRecord
        r.clock.advance(1800)
        r.source.set(.battery(percent: 16))   // woke again, still low
        r.tick()
        #expect(r.sleeps == 3)
        #expect(r.store.saved?.guardRecord == first)
    }

    @Test func episodeEndsOnMainsAndNextEpisodeReplacesRecord() {
        let r = GuardRig(power: .battery(percent: 50))
        r.source.set(.battery(percent: 18))
        r.source.set(.mains)
        #expect(r.store.saved?.guardEpisodeActive == false)
        #expect(r.power.sleepDisabledValue && r.power.assertionHeld)
        r.clock.advance(3600)
        r.source.set(.battery(percent: 12))
        #expect(r.store.saved?.guardRecord == GuardRecord(at: r.clock.t, batteryPercent: 12))
    }

    @Test func batteryRiseWithinEpisodeDoesNotRearm() {
        let r = GuardRig(power: .battery(percent: 50))
        r.source.set(.battery(percent: 20))
        r.power.calls = []
        r.source.set(.battery(percent: 21))
        r.tick()
        #expect(r.power.calls.isEmpty)
    }

    @Test func commandsDuringEpisodeDoNotRearm() {
        let r = GuardRig(power: .battery(percent: 50))
        r.source.set(.battery(percent: 15))
        r.power.calls = []
        _ = r.c.handle(.command(.setProtection(.mic, false), confirm: false), peer: .root)
        #expect(!r.power.calls.contains(.setSleepDisabled(true)))
        #expect(!r.power.calls.contains(.holdIdleAssertion(true)))
    }

    @Test func modeOffEndsEpisodeAndRestoresLedgerValue() {
        let r = GuardRig(power: .battery(percent: 50))
        r.source.set(.battery(percent: 15))
        let resp = r.c.handle(.command(.setMode(false), confirm: false), peer: .root)
        guard case .ok = resp else { Issue.record("\(resp)"); return }
        #expect(r.store.saved?.guardEpisodeActive == false)
        #expect(r.c.lastChangedByHand.isEmpty)
        #expect(r.store.savedLedger.isEmpty)
        r.source.set(.battery(percent: 10))
        #expect(r.sleeps == 1)   // inactive once off
    }

    @Test func noBatteryNeverSleeps() {
        let r = GuardRig(power: .noBattery, threshold: 50)
        r.tick()
        #expect(r.sleeps == 0)
    }
}
