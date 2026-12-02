import Testing
@testable import GolemCore

@Suite("The battery guard sleeps the Mac exactly when on battery at or below the threshold with mode on")
struct BatteryGuardPolicyTests {
    @Test(arguments: propertySeeds)
    func sleepsExactlyWhen(seed: UInt64) {
        var g = SeededRandom(seed: seed)
        for _ in 0..<propertyIterations {
            let mode = Bool.random(using: &g)
            let threshold = Int.random(in: State.thresholdRange, using: &g)
            let power: PowerState
            switch Int.random(in: 0..<3, using: &g) {
            case 0: power = .mains
            case 1: power = .noBattery
            default: power = .battery(percent: Int.random(in: 0...100, using: &g))
            }
            var expected = GuardDecision.stayAwake
            if mode, case .battery(let p) = power, p <= threshold { expected = .sleep }
            #expect(guardDecision(mode: mode, power: power, threshold: threshold) == expected)
        }
    }

    @Test func examples() {
        #expect(guardDecision(mode: true, power: .battery(percent: 20), threshold: 20) == .sleep)
        #expect(guardDecision(mode: true, power: .battery(percent: 21), threshold: 20) == .stayAwake)
        #expect(guardDecision(mode: false, power: .battery(percent: 1), threshold: 50) == .stayAwake)
        #expect(guardDecision(mode: true, power: .mains, threshold: 50) == .stayAwake)
        #expect(guardDecision(mode: true, power: .noBattery, threshold: 50) == .stayAwake)
    }
}
