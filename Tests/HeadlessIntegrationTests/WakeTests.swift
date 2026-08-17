import Foundation
import Testing
import HeadlessCore
import HeadlessSystem
@testable import headlessd

private struct WakeRig {
    let clock = FakeClock()
    let store = FakeStore()
    let power = FakePowerControl()
    let source = FakePowerSource(.battery(percent: 50))
    let c: Controller

    init(autorestart: Bool? = false) {
        power.lid = .open
        power.autorestartValue = autorestart
        let clock = self.clock
        c = Controller(store: store, power: power, source: source, agent: FakeAgent(), now: { clock.t }, log: { _ in })
        _ = c.handle(.command(.setMode(true), confirm: false), peer: .root)
        power.calls = []
    }
}

@Suite("Wake handling")
struct WakeTests {
    @Test func fallbackWakeScheduledThirtyMinutesAheadBeforeEachSleep() {
        let r = WakeRig()
        r.source.state = .battery(percent: 10)
        r.c.systemEvent(.tick)
        let i = r.power.calls.firstIndex(of: .scheduleWake(r.clock.t + 1800))
        let j = r.power.calls.firstIndex(of: .sleepNow)
        #expect(i != nil && j != nil && i! < j!)
        // Fallback wake fires, battery still low: sleeps again and reschedules.
        r.clock.advance(1800)
        r.power.calls = []
        r.c.systemEvent(.didWake)
        #expect(r.power.calls.contains(.scheduleWake(r.clock.t + 1800)))
        #expect(r.power.calls.last == .sleepNow)
        #expect(!r.power.calls.contains(.declareUserActivity))
        #expect(r.power.sleepDisabledValue == false)
    }

    @Test func didWakeOnMainsMakesAFullWake() {
        let r = WakeRig()
        r.source.state = .battery(percent: 10)
        r.c.systemEvent(.tick)
        #expect(r.power.scheduledWake != nil)
        r.clock.advance(600)
        r.source.state = .mains           // charger attached during sleep
        r.power.calls = []
        r.c.systemEvent(.didWake)
        #expect(r.power.sleepDisabledValue)
        #expect(r.power.assertionHeld)
        #expect(r.power.calls.contains(.declareUserActivity))
        #expect(r.power.calls.contains(.cancelScheduledWake))
        #expect(r.power.scheduledWake == nil)
        #expect(r.store.saved?.guardEpisodeActive == false)
    }

    @Test func fallbackWakeFailureStillSleeps() {
        let r = WakeRig()
        r.power.failScheduleWake = PowerControlError("no")
        r.source.state = .battery(percent: 10)
        r.c.systemEvent(.tick)
        #expect(r.power.calls.last == .sleepNow)
    }

    @Test func modeOffDuringEpisodeCancelsFallback() {
        let r = WakeRig()
        r.source.state = .battery(percent: 10)
        r.c.systemEvent(.tick)
        _ = r.c.handle(.command(.setMode(false), confirm: false), peer: .root)
        #expect(r.power.scheduledWake == nil)
    }

    @Test func autorestartTrackedAndRestored() {
        let r = WakeRig(autorestart: false)
        #expect(r.power.autorestartValue == true)
        #expect(r.store.savedLedger.contains(LedgerEntry(setting: "autorestart", before: "0", applied: "1")))
        _ = r.c.handle(.command(.setMode(false), confirm: false), peer: .root)
        #expect(r.power.autorestartValue == false)
        #expect(r.store.savedLedger.isEmpty)
    }

    @Test func autorestartUnsupportedIsLeftOut() {
        let r = WakeRig(autorestart: nil)
        #expect(r.store.savedLedger == [LedgerEntry(setting: "SleepDisabled", before: "0", applied: "1")])
        #expect(r.power.autorestartValue == nil)
    }

    @Test func autorestartAlreadyOnStaysOnAfterOff() {
        let r = WakeRig(autorestart: true)
        _ = r.c.handle(.command(.setMode(false), confirm: false), peer: .root)
        #expect(r.power.autorestartValue == true)
    }
}
