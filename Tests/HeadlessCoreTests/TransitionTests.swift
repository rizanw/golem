import Foundation
import Testing
@testable import HeadlessCore

private func randomState(_ g: inout SeededRandom) -> State {
    State(
        headlessMode: Bool.random(using: &g),
        protections: Dictionary(uniqueKeysWithValues: Protection.allCases.map { ($0, Bool.random(using: &g)) }),
        lowBatteryThreshold: Int.random(in: State.thresholdRange, using: &g),
        remoteAccess: Bool.random(using: &g)
    )
}

private func randomCommand(_ g: inout SeededRandom) -> Command {
    switch Int.random(in: 0..<4, using: &g) {
    case 0: return .setMode(Bool.random(using: &g))
    case 3: return .setRemoteAccess(Bool.random(using: &g))
    case 1: return .setProtection(Protection.allCases.randomElement(using: &g)!, Bool.random(using: &g))
    default: return .setThreshold(Int.random(in: -100...150, using: &g))
    }
}

@Suite("Commands change only what they name")
struct TransitionTests {
    @Test func initialState() {
        #expect(State.initial.headlessMode == false)
        #expect(State.initial.lowBatteryThreshold == 20)
        for p in Protection.allCases { #expect(State.initial.protections[p] == true) }
    }

    @Test(arguments: propertySeeds)
    func applyChangesOnlyNamedField(seed: UInt64) {
        var g = SeededRandom(seed: seed)
        for _ in 0..<propertyIterations {
            let s = randomState(&g)
            let c = randomCommand(&g)
            switch (c, apply(c, to: s)) {
            case (.setMode(let on), .success(let n)):
                var expected = s; expected.headlessMode = on
                #expect(n == expected)
            case (.setProtection(let p, let on), .success(let n)):
                var expected = s; expected.protections[p] = on
                #expect(n == expected)
            case (.setThreshold(let t), .success(let n)):
                #expect((5...50).contains(t))
                var expected = s; expected.lowBatteryThreshold = t
                #expect(n == expected)
            case (.setRemoteAccess(let on), .success(let n)):
                var expected = s; expected.remoteAccess = on
                #expect(n == expected)
            case (.setThreshold(let t), .failure(let e)):
                #expect(!(5...50).contains(t))
                #expect(e == .thresholdOutOfRange)
            case (_, .failure):
                Issue.record("only setThreshold may fail: \(c)")
            }
        }
    }

    @Test func setRemoteAccessLeavesModeLedgerAndPolicyAlone() throws {
        var s = State.initial
        s.headlessMode = true
        s.protections[.mic] = false
        s.lowBatteryThreshold = 35
        s.guardRecord = GuardRecord(at: .init(timeIntervalSince1970: 1_700_000_000), batteryPercent: 12)
        s.guardEpisodeActive = true
        s.deviceSnapshots = [.display: .display(brightness: 0.4)]
        let on = try apply(.setRemoteAccess(true), to: s).get()
        #expect(on.remoteAccess)
        var back = on; back.remoteAccess = false
        #expect(back == s)
        #expect(try apply(.setRemoteAccess(false), to: on).get() == s)
        #expect(State.initial.remoteAccess == false)
    }

    @Test(arguments: [4, 5, 20, 50, 51, 0, -1, Int.max, Int.min])
    func thresholdBoundaries(n: Int) {
        let r = apply(.setThreshold(n), to: .initial)
        if (5...50).contains(n) {
            #expect((try? r.get())?.lowBatteryThreshold == n)
        } else {
            #expect(r == .failure(.thresholdOutOfRange))
        }
    }
}
