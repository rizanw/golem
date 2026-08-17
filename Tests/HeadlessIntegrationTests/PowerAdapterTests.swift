import Foundation
import IOKit.ps
import Testing
import HeadlessCore
@testable import HeadlessSystem

@Suite("Power adapters")
struct PowerAdapterTests {
    @Test func pmsetSleepDisabledSet() {
        let out = """
        System-wide power settings:
         SleepDisabled\t\t1
        Currently in use:
         standby              1
         sleep                1 (sleep prevented by powerd)
         autorestart          0
        """
        #expect(PmsetSettings.parse(out) == PmsetSettings(sleepDisabled: true, autorestart: false))
    }

    @Test func pmsetSleepDisabledAbsentAndNoAutorestart() {
        let out = """
        Currently in use:
         standby              1
         sleep                1
        """
        #expect(PmsetSettings.parse(out) == PmsetSettings(sleepDisabled: false, autorestart: nil))
        #expect(PmsetSettings.parse("System-wide power settings:\n SleepDisabled\t\t0\n").sleepDisabled == false)
        #expect(PmsetSettings.parse(" autorestart 1\n").autorestart == true)
    }

    @Test func powerStateFromSources() {
        let batt = PowerSourceDescription(isInternalBattery: true, currentCapacity: 40, maxCapacity: 100)
        let ups = PowerSourceDescription(isInternalBattery: false, currentCapacity: 90, maxCapacity: 100)
        #expect(PowerSourceDescription.powerState(providing: kIOPSACPowerValue, sources: [batt]) == .mains)
        #expect(PowerSourceDescription.powerState(providing: kIOPSBatteryPowerValue, sources: [batt]) == .battery(percent: 40))
        #expect(PowerSourceDescription.powerState(providing: kIOPSACPowerValue, sources: []) == .noBattery)
        // battery_percent is null only with no battery, so mains still reports the charge.
        #expect(PowerSourceDescription.batteryPercent(sources: [batt]) == 40)
        #expect(PowerSourceDescription.batteryPercent(sources: []) == nil)
        #expect(PowerSourceDescription.powerState(providing: kIOPSACPowerValue, sources: [ups]) == .noBattery)
        let mah = PowerSourceDescription(isInternalBattery: true, currentCapacity: 2500, maxCapacity: 5000)
        #expect(PowerSourceDescription.powerState(providing: kIOPSBatteryPowerValue, sources: [mah]) == .battery(percent: 50))
    }

    /// Read-only calls against this Mac: they must not crash and must return a well-formed value.
    @Test func realAdaptersReadOnly() {
        switch PowerSource().current() {
        case .battery(let p): #expect((0...100).contains(p))
        case .mains, .noBattery: break
        }
        _ = PowerControl().lidState()
        _ = PowerControl().sleepDisabled()
        // Every Mac has IOPMrootDomain, so the lid read is never unknown; a lid means a clamshell state.
        let lid = PowerControl().lidPresence()
        #expect(lid != .unknown)
        #expect((lid == .present) == (PowerControl().lidState() != LidState.none))
        _ = PowerSource().batteryPresence()
    }

    @Test func fakesRecordCalls() throws {
        let p = FakePowerControl()
        try p.setSleepDisabled(true)
        p.holdIdleAssertion(true)
        #expect(p.sleepDisabledValue && p.assertionHeld)
        #expect(p.calls == [.setSleepDisabled(true), .holdIdleAssertion(true)])
        p.failSetSleepDisabled = PowerControlError("refused")
        #expect(throws: PowerControlError.self) { try p.setSleepDisabled(false) }
        #expect(p.sleepDisabledValue)

        let s = FakePowerSource(.mains)
        var fired = 0
        s.observe { fired += 1 }
        s.set(.battery(percent: 10))
        #expect(fired == 1 && s.current() == .battery(percent: 10))
    }
}
