import Foundation
import Testing
@testable import HeadlessCore

private let devices = ["192.168.1.2", "192.168.1.3", "fe80::1"]
private let t0 = Date(timeIntervalSince1970: 1_765_800_000)

/// Reference model of the throttle: per device, the failures since its last success
/// or expired lockout; locked while the 5th of them is less than 300 s old.
private struct Model {
    var streak: [String: [Date]] = [:]
    var lockedAt: [String: Date] = [:]

    mutating func retry(_ d: String, now: Date) -> Date? {
        if let at = lockedAt[d] {
            if now.timeIntervalSince(at) < 300 { return at.addingTimeInterval(300) }
            lockedAt[d] = nil
            streak[d] = []
        }
        return nil
    }

    mutating func record(_ d: String, success: Bool, now: Date) {
        if success { streak[d] = []; return }
        streak[d, default: []].append(now)
        if streak[d]!.count == 5 { lockedAt[d] = now; streak[d] = [] }
    }
}

@Suite("Five wrong passwords in a row lock the device for five minutes")
struct LoginThrottleTests {
    @Test(arguments: propertySeeds)
    func matchesModel(seed: UInt64) {
        var g = SeededRandom(seed: seed)
        var throttle = LoginThrottle()
        var model = Model()
        var now = t0
        for _ in 0..<(propertyIterations * 4) {
            now = now.addingTimeInterval(Double(Int.random(in: 0...90, using: &g)))
            let d = devices.randomElement(using: &g)!
            // Every device's view is checked, so other devices are shown to be unaffected.
            for other in devices {
                #expect(throttle.check(other, now: now) == model.retry(other, now: now), "device \(other)")
            }
            // Like the server: a locked device is refused before its password is checked.
            guard throttle.check(d, now: now) == nil else { continue }
            let ok = Int.random(in: 0..<6, using: &g) == 0
            throttle.record(d, success: ok, now: now)
            model.record(d, success: ok, now: now)
        }
    }

    @Test func fifthFailureLocksForExactlyFiveMinutes() {
        var t = LoginThrottle()
        for i in 0..<4 {
            t.record("a", success: false, now: t0.addingTimeInterval(Double(i)))
            #expect(t.check("a", now: t0.addingTimeInterval(Double(i))) == nil)
        }
        let fifth = t0.addingTimeInterval(10)
        t.record("a", success: false, now: fifth)
        #expect(t.check("a", now: fifth) == fifth.addingTimeInterval(300))
        #expect(t.check("a", now: fifth.addingTimeInterval(299.9)) == fifth.addingTimeInterval(300))
        #expect(t.check("a", now: fifth.addingTimeInterval(300)) == nil)
        #expect(t.check("b", now: fifth) == nil)
    }

    @Test func successResetsTheCount() {
        var t = LoginThrottle()
        for i in 0..<4 { t.record("a", success: false, now: t0.addingTimeInterval(Double(i))) }
        t.record("a", success: true, now: t0.addingTimeInterval(5))
        for i in 0..<4 { t.record("a", success: false, now: t0.addingTimeInterval(Double(6 + i))) }
        #expect(t.check("a", now: t0.addingTimeInterval(10)) == nil)
        t.record("a", success: false, now: t0.addingTimeInterval(11))
        #expect(t.check("a", now: t0.addingTimeInterval(11)) == t0.addingTimeInterval(311))
    }

    @Test func failuresWhileLockedDoNotExtendIt() {
        var t = LoginThrottle()
        for _ in 0..<5 { t.record("a", success: false, now: t0) }
        t.record("a", success: false, now: t0.addingTimeInterval(100))
        #expect(t.check("a", now: t0.addingTimeInterval(100)) == t0.addingTimeInterval(300))
    }

    @Test func expiredLockoutStartsAFreshCountAndIsDropped() {
        var t = LoginThrottle()
        for _ in 0..<5 { t.record("a", success: false, now: t0) }
        #expect(t.entries["a"] != nil)
        t.record("b", success: true, now: t0.addingTimeInterval(301))
        #expect(t.entries["a"] == nil)
        t.record("a", success: false, now: t0.addingTimeInterval(302))
        #expect(t.check("a", now: t0.addingTimeInterval(302)) == nil)
        #expect(t.entries["a"]?.failures == 1)
    }
}
