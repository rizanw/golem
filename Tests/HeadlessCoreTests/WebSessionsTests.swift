import Foundation
import Testing
@testable import HeadlessCore

private let t0 = Date(timeIntervalSince1970: 1_765_800_000)
private let day: TimeInterval = 24 * 3600

private func token(_ g: inout SeededRandom) -> Data {
    Data((0..<32).map { _ in UInt8.random(in: .min ... .max, using: &g) })
}

@Suite("A session is valid exactly while known, recently used and current")
struct WebSessionsTests {
    @Test(arguments: propertySeeds)
    func matchesModel(seed: UInt64) {
        struct Ref { var generation: String; var lastUse: Date; var alive: Bool }
        var g = SeededRandom(seed: seed)
        var sessions = WebSessions()
        var model: [String: Ref] = [:]
        var tokens: [String] = ["unknown-token", "", "not base64!"]
        let gens = ["g1", "g2", "g3"]
        var now = t0
        for _ in 0..<propertyIterations {
            // Gaps straddle the 7-day limit.
            now = now.addingTimeInterval([0, 60, day, 3 * day, 6.9 * day, 7 * day, 8 * day].randomElement(using: &g)!)
            switch Int.random(in: 0..<10, using: &g) {
            case 0...2:
                let gen = gens.randomElement(using: &g)!
                let t = sessions.create(generation: gen, now: now, token: token(&g))
                tokens.append(t)
                model[t] = Ref(generation: gen, lastUse: now, alive: true)
            case 3...7:
                let t = tokens.randomElement(using: &g)!
                let gen = gens.randomElement(using: &g)!
                let expected: Bool
                if var r = model[t], r.alive, now.timeIntervalSince(r.lastUse) < WebSessions.idleLimit {
                    expected = r.generation == gen
                    if expected { r.lastUse = now; model[t] = r }
                } else {
                    expected = false
                }
                let got = sessions.touch(t, generation: gen, now: now)
                #expect(got == expected)
            case 8:
                let t = tokens.randomElement(using: &g)!
                sessions.end(t)
                model[t]?.alive = false
            default:
                sessions.endAll()
                for k in model.keys { model[k]!.alive = false }
            }
        }
    }

    @Test func tokenIsBase64url32BytesAndOnlyItsHashIsStored() {
        var s = WebSessions()
        let raw = WebSessions.newToken()
        #expect(raw.count == 32)
        let t = s.create(generation: "g", now: t0, token: raw)
        #expect(t.count == 43)
        #expect(t.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" })
        #expect(WebSessions.decode(t) == raw)
        #expect(Array(s.table.keys) == [WebSessions.digest(raw)])
        #expect(!s.table.keys.contains(raw))
        #expect(WebSessions.newToken() != raw)
    }

    @Test func idleLimitBoundary() {
        var s = WebSessions()
        let t = s.create(generation: "g", now: t0, token: WebSessions.newToken())
        let r1 = s.touch(t, generation: "g", now: t0.addingTimeInterval(7 * day - 1))
        #expect(r1)
        // Activity moved the clock: another almost-7-day gap is still fine.
        let r2 = s.touch(t, generation: "g", now: t0.addingTimeInterval(14 * day - 2))
        #expect(r2)
        let r3 = s.touch(t, generation: "g", now: t0.addingTimeInterval(21 * day - 2))
        #expect(!r3)
        #expect(s.count == 0)
    }

    @Test func passwordChangeEndsSessions() {
        var s = WebSessions()
        let a = s.create(generation: "old", now: t0, token: WebSessions.newToken())
        let r4 = s.touch(a, generation: "new", now: t0)
        #expect(!r4)
        let b = s.create(generation: "old", now: t0, token: WebSessions.newToken())
        s.endAll()
        let r5 = s.touch(b, generation: "old", now: t0)
        #expect(!r5)
        #expect(s.count == 0)
    }

    @Test func signOutEndsOnlyThatSession() {
        var s = WebSessions()
        let a = s.create(generation: "g", now: t0, token: WebSessions.newToken())
        let b = s.create(generation: "g", now: t0, token: WebSessions.newToken())
        s.end(a)
        let r6 = s.touch(a, generation: "g", now: t0)
        #expect(!r6)
        let r7 = s.touch(b, generation: "g", now: t0)
        #expect(r7)
    }
}
