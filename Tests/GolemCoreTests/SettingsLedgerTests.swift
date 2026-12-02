import Testing
@testable import GolemCore

private let settings = ["SleepDisabled", "autorestart"]
private let values = ["0", "1", "2"]

@Suite("Off after on restores every setting to its first value")
struct SettingsLedgerTests {
    @Test(arguments: propertySeeds)
    func sequenceEndingInOffRestores(seed: UInt64) {
        var g = SeededRandom(seed: seed)
        for _ in 0..<propertyIterations {
            var world = Dictionary(uniqueKeysWithValues: settings.map { ($0, values.randomElement(using: &g)!) })
            let applying = Dictionary(uniqueKeysWithValues: settings.map { ($0, values.randomElement(using: &g)!) })
            var ledger: [LedgerEntry] = []
            var on = false
            var episodeBefore: [String: String] = [:]

            let steps = Int.random(in: 0...8, using: &g)
            var events: [Int] = (0..<steps).map { _ in Int.random(in: 0..<4, using: &g) }
            events.append(2) // ends in off

            for ev in events {
                switch ev {
                case 0, 1: // 0 = on, 1 = restart (daemon re-applies when mode is on)
                    if ev == 1 && !on { continue }
                    if !on { episodeBefore = world }
                    ledger = ledgerEngage(ledger, current: world, applying: applying)
                    for (k, v) in applying { world[k] = v }
                    on = true
                case 2: // off
                    let atOff = world
                    let r = ledgerRelease(ledger, current: world)
                    for (k, v) in r.restore { world[k] = v }
                    ledger = r.ledger
                    if on {
                        for s in settings {
                            if atOff[s] == applying[s] {
                                #expect(world[s] == episodeBefore[s])
                                #expect(!r.changedByHand.contains(s))
                            } else {
                                #expect(world[s] == atOff[s])
                                #expect(r.changedByHand.contains(s))
                            }
                        }
                    } else {
                        #expect(r.restore.isEmpty && r.changedByHand.isEmpty)
                    }
                    on = false
                default: // the owner edits a setting by hand
                    world[settings.randomElement(using: &g)!] = values.randomElement(using: &g)!
                }
            }
            #expect(ledger.isEmpty)
        }
    }

    @Test func restartDoesNotOverwriteOriginal() {
        var l = ledgerEngage([], current: ["SleepDisabled": "0"], applying: ["SleepDisabled": "1"])
        l = ledgerEngage(l, current: ["SleepDisabled": "1"], applying: ["SleepDisabled": "1"])
        #expect(l == [LedgerEntry(setting: "SleepDisabled", before: "0", applied: "1")])
    }

    @Test func handChangedSettingIsLeftAndReported() {
        let l = [LedgerEntry(setting: "autorestart", before: "0", applied: "1")]
        let r = ledgerRelease(l, current: ["autorestart": "0"])
        #expect(r.restore.isEmpty)
        #expect(r.changedByHand == ["autorestart"])
        #expect(r.ledger.isEmpty)
    }
}
