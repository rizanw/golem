import Testing
@testable import HeadlessCore

private func randomSubset(_ g: inout SeededRandom) -> Set<Protection> {
    Set(Protection.allCases.filter { _ in Bool.random(using: &g) })
}

private func snapshot(for p: Protection) -> Snapshot {
    p == .mic ? .mic(muted: false, volume: 0.5) : .display(brightness: 0.7)
}

@Suite("The Protection plan engages exactly the active set")
struct ProtectionPlanTests {
    @Test(arguments: propertySeeds)
    func engagesExactlyActiveSet(seed: UInt64) {
        var g = SeededRandom(seed: seed)
        for _ in 0..<propertyIterations {
            let active = randomSubset(&g)
            let engaged = randomSubset(&g)
            var snaps: DeviceSnapshots = [:]
            for p in randomSubset(&g) { snaps[p] = snapshot(for: p) }
            let steps = plan(desired: Desired(active: active, snapshots: snaps), engaged: engaged)

            var result = engaged
            for s in steps {
                switch s {
                case .engage(let p): result.insert(p)
                case .restore(let p):
                    #expect(engaged.contains(p) && !active.contains(p))
                    result.remove(p)
                case .capture(let p):
                    #expect(snaps[p] == nil)
                    #expect(active.contains(p) && !engaged.contains(p))
                }
            }
            #expect(result == active)
            // a capture always precedes its engage
            for case .capture(let p) in steps {
                let ci = steps.firstIndex(of: .capture(p))!, ei = steps.firstIndex(of: .engage(p))!
                #expect(ci < ei)
            }
        }
    }

    @Test func oneDisabledRestoresOnlyItself() {
        let steps = plan(desired: Desired(active: [.display, .mic], snapshots: [:]), engaged: [.display, .input, .mic])
        #expect(steps == [.restore(.input)])
    }

    @Test func activeProtectionsFollowModeAndEnabled() {
        var s = State.initial
        #expect(s.activeProtections.isEmpty)
        s.headlessMode = true
        s.protections[.input] = false
        #expect(s.activeProtections == [.display, .mic])
    }
}
