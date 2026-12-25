import Foundation
import Testing
@testable import GolemCore

func randomFullState(_ g: inout SeededRandom) -> State {
    var snaps: DeviceSnapshots = [:]
    if Bool.random(using: &g) { snaps[.display] = .display(brightness: Float.random(in: 0...1, using: &g)) }
    if Bool.random(using: &g) {
        snaps[.mic] = .mic(muted: Bool.random(using: &g), volume: Float.random(in: 0...1, using: &g))
    }
    if Bool.random(using: &g) {
        snaps[.input] = .input(keys: (0..<Int.random(in: 0...3, using: &g)).map { _ in
            KeyMapping(from: UInt64.random(in: 0...0xFF_FFFF_FFFF, using: &g), to: UInt64.random(in: 0...0xFF_FFFF_FFFF, using: &g))
        })
    }
    let record: GuardRecord? = Bool.random(using: &g)
        ? GuardRecord(at: Date(timeIntervalSince1970: Double.random(in: 0...2_000_000_000, using: &g)),
                      batteryPercent: Int.random(in: 0...100, using: &g))
        : nil
    return State(
        headlessMode: Bool.random(using: &g),
        protections: Dictionary(uniqueKeysWithValues: Protection.allCases.map { ($0, Bool.random(using: &g)) }),
        lowBatteryThreshold: Int.random(in: State.thresholdRange, using: &g),
        guardRecord: record,
        guardEpisodeActive: Bool.random(using: &g),
        deviceSnapshots: snaps,
        remoteAccess: Bool.random(using: &g)
    )
}

@Suite("State survives a save and load unchanged")
struct StateCodingTests {
    @Test(arguments: propertySeeds)
    func roundTrip(seed: UInt64) throws {
        var g = SeededRandom(seed: seed)
        for _ in 0..<propertyIterations {
            let s = randomFullState(&g)
            #expect(try State.decode(s.encoded()) == s)
        }
    }

    @Test(arguments: propertySeeds)
    func truncatedPrefixFails(seed: UInt64) throws {
        var g = SeededRandom(seed: seed)
        for _ in 0..<50 {
            let data = try randomFullState(&g).encoded()
            for n in 0..<data.count {
                #expect(throws: (any Error).self) { try State.decode(data.prefix(n)) }
            }
        }
    }

    @Test func initialCarriesSchemaVersion() throws {
        let s = State.initial
        #expect(s.schemaVersion == State.currentSchemaVersion)
        #expect(s.guardRecord == nil && !s.guardEpisodeActive && s.deviceSnapshots.isEmpty)
        let json = String(decoding: try s.encoded(), as: UTF8.self)
        #expect(json.contains("\"protections\":{\"display\":true"))
    }
}

@Suite("Old state decodes as off")
struct RemoteAccessStateCodingTests {
    @Test(arguments: propertySeeds)
    func missingKeyDecodesAsOff(seed: UInt64) throws {
        var g = SeededRandom(seed: seed)
        for _ in 0..<propertyIterations {
            let s = randomFullState(&g)
            let data = try s.encoded()
            #expect(try State.decode(data).remoteAccess == s.remoteAccess)

            var obj = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            #expect(obj["remoteAccess"] as? Bool == s.remoteAccess)
            obj.removeValue(forKey: "remoteAccess")
            let old = try State.decode(JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]))
            var expected = s; expected.remoteAccess = false
            #expect(old == expected)
            #expect(old.schemaVersion == 1)
        }
    }

    @Test func preSpecStateFileDecodesAsOff() throws {
        let json = #"{"deviceSnapshots":{},"guardEpisodeActive":false,"headlessMode":true,"lowBatteryThreshold":25,"protections":{"display":true,"input":false,"mic":true},"schemaVersion":1}"#
        let s = try State.decode(Data(json.utf8))
        #expect(s.headlessMode && s.lowBatteryThreshold == 25 && s.protections[.input] == false)
        #expect(s.remoteAccess == false)
        #expect(s.schemaVersion == State.currentSchemaVersion)
    }
}
