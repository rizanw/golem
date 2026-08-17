import Foundation
import Testing
import HeadlessCore
import HeadlessSystem
@testable import headlessd

@Suite("Status_Report assembly and SystemStats")
struct StatusReportAssemblyTests {
    private func controller(power ps: PowerState = .battery(percent: 64), agent: FakeAgent? = FakeAgent(),
                            stats: SystemStatsProviding? = nil, store: FakeStore = FakeStore()) -> Controller {
        let p = FakePowerControl()
        p.lid = .open
        return Controller(store: store, power: p, source: FakePowerSource(ps), agent: agent, stats: stats, log: { _ in })
    }

    private func report(_ c: Controller) -> StatusReport? {
        if case .ok(let r) = c.handle(.status, peer: .root) { return r }
        return nil
    }

    @Test func allFieldsFilledFromStateSourceAndStats() throws {
        let sample = SystemSample(batteryHealthPercent: 87, batteryCycles: 412, cpuLoadPercent: 12.5,
                                  memoryUsedBytes: 8 << 30, memoryTotalBytes: 16 << 30, temperatureC: 48.2,
                                  thermalState: "fair")
        var s = State.initial
        s.lowBatteryThreshold = 25
        s.guardRecord = GuardRecord(at: Date(timeIntervalSince1970: 1_800_000_000), batteryPercent: 19)
        let c = controller(stats: FakeStats(sample), store: FakeStore(s))
        let r = try #require(report(c))
        #expect(r.powerSource == .battery && r.batteryPercent == 64)
        #expect(r.batteryHealthPercent == 87 && r.batteryCycles == 412)
        #expect(r.cpuLoadPercent == 12.5 && r.memoryUsedBytes == 8 << 30 && r.memoryTotalBytes == 16 << 30)
        #expect(r.temperatureC == 48.2 && r.thermalState == "fair")
        #expect(r.lastGuardSleep == .init(at: Date(timeIntervalSince1970: 1_800_000_000), batteryPercent: 19))
        #expect(r.lowBatteryThreshold == 25 && r.stateReset == false)
    }

    @Test func noTemperatureKeepsThermalState() throws {
        let c = controller(stats: FakeStats(SystemSample(temperatureC: nil, thermalState: "serious")))
        let r = try #require(report(c))
        #expect(r.temperatureC == nil && r.thermalState == "serious")
        let json = String(decoding: try WireJSON.encoder().encode(r), as: UTF8.self)
        #expect(json.contains("\"temperature_c\":null"))
        #expect(json.contains("\"thermal_state\":\"serious\""))
    }

    @Test func noBatteryReportsMainsAndNullPercent() throws {
        let r = try #require(report(controller(power: .noBattery)))
        #expect(r.powerSource == .mains && r.batteryPercent == nil)
    }

    @Test func activeProtectionsNotAppliedWithoutAgent() throws {
        let agent = FakeAgent()
        agent.agentConnected = false
        let c = controller(agent: agent)
        _ = c.handle(.command(.setMode(true), confirm: false), peer: .root)
        let r = try #require(report(c))
        for p in Protection.allCases {
            #expect(r.protections[p] == .init(enabled: true, active: true, applied: false, reason: "no agent connected"))
        }
    }

    @Test func agentStateIsReportedWhenConnected() throws {
        let agent = FakeAgent()   // the Controller holds its agent weakly
        let c = controller(agent: agent)
        _ = c.handle(.command(.setMode(true), confirm: false), peer: .root)
        _ = c.handle(.command(.setProtection(.mic, false), confirm: false), peer: .root)
        _ = c.handle(.agentState([.display: .applied(reason: nil),
                                  .input: .notApplied(reason: "permission missing, run headless check")]),
                     peer: PeerIdentity(uid: 501))
        let r = try #require(report(c))
        #expect(r.protections[.display] == .init(enabled: true, active: true, applied: true, reason: nil))
        #expect(r.protections[.input] == .init(enabled: true, active: true, applied: false,
                                               reason: "permission missing, run headless check"))
        #expect(r.protections[.mic] == .init(enabled: false, active: false, applied: false, reason: nil))
    }

    @Test func modeOffShowsNothingActive() throws {
        let r = try #require(report(controller()))
        #expect(r.headlessMode == false)
        #expect(r.protections.values.allSatisfy { $0.enabled && !$0.active && !$0.applied && $0.reason == nil })
    }

    // MARK: Hardware profile

    private func hardwareController(battery: Presence, lid: Presence, agent: FakeAgent) -> Controller {
        let p = FakePowerControl()
        p.lidPresenceValue = lid
        let src = FakePowerSource(.mains)
        src.batteryPresenceValue = battery
        return Controller(store: FakeStore(), power: p, source: src, agent: agent, log: { _ in })
    }

    private func hello(_ c: Controller, _ hw: AgentHardware?) {
        _ = c.handle(.agentHello(AgentInfo(uid: 501, inputMonitoringGranted: true, hardware: hw)),
                     peer: PeerIdentity(uid: 501))
    }

    @Test func hardwareBeforeAnyHelloLeavesAgentItemsUnknown() throws {
        let agent = FakeAgent()
        let c = hardwareController(battery: .absent, lid: .absent, agent: agent)
        let r = try #require(report(c))
        #expect(r.hardware == HardwareProfile(battery: .absent, lid: .absent, builtInDisplay: .unknown,
                                              builtInInput: .unknown, builtInMic: .unknown))
    }

    @Test func hardwareLidImpliesDisplayBeforeHello() throws {
        let agent = FakeAgent()
        let c = hardwareController(battery: .unknown, lid: .present, agent: agent)
        let r = try #require(report(c))
        #expect(r.hardware == HardwareProfile(battery: .unknown, lid: .present, builtInDisplay: .present,
                                              builtInInput: .unknown, builtInMic: .unknown))
    }

    @Test func hardwareTakesAgentReadingFromHello() throws {
        let agent = FakeAgent()
        let c = hardwareController(battery: .absent, lid: .absent, agent: agent)
        hello(c, AgentHardware(builtInDisplay: .absent, builtInInput: .present, builtInMic: .unknown))
        let r = try #require(report(c))
        #expect(r.hardware == HardwareProfile(battery: .absent, lid: .absent, builtInDisplay: .absent,
                                              builtInInput: .present, builtInMic: .unknown))
    }

    @Test func hardwareAgentReadingSurvivesDisconnect() throws {
        let agent = FakeAgent()
        let c = hardwareController(battery: .present, lid: .present, agent: agent)
        hello(c, AgentHardware(builtInDisplay: .absent, builtInInput: .absent, builtInMic: .present))
        agent.agentConnected = false
        let r = try #require(report(c))
        #expect(r.hardware == HardwareProfile(battery: .present, lid: .present, builtInDisplay: .present,
                                              builtInInput: .absent, builtInMic: .present))
    }

    @Test func hardwareIsInTheWireReport() throws {
        let agent = FakeAgent()
        let c = hardwareController(battery: .present, lid: .unknown, agent: agent)
        let json = String(decoding: try WireJSON.encoder().encode(try #require(report(c))), as: UTF8.self)
        #expect(json.contains("\"battery\":true"))
        #expect(json.contains("\"lid\":null"))
    }

    @Test func batteryHealthMath() {
        #expect(SystemStatsMath.batteryHealth(["DesignCapacity": 5103, "NominalChargeCapacity": 3852]) == 75)
        #expect(SystemStatsMath.batteryHealth(["BatteryData": ["DesignCapacity": 5000, "AppleRawMaxCapacity": 4500]]) == 90)
        #expect(SystemStatsMath.batteryHealth(["CycleCount": 3]) == nil)
        #expect(SystemStatsMath.batteryHealth(["DesignCapacity": 0, "NominalChargeCapacity": 3]) == nil)
    }

    @Test func cpuLoadMath() {
        #expect(SystemStatsMath.cpuLoad(from: [100, 100, 100, 0], to: [130, 110, 160, 0]) == 40)
        #expect(SystemStatsMath.cpuLoad(from: [1, 1, 1, 1], to: [1, 1, 1, 1]) == nil)
    }

    @Test func hottestPrefersSoCSensors() {
        #expect(SystemStatsMath.hottest([("PMU tdie1", 52), ("NAND CH0 temp", 60), ("PMU tdie2", 55)]) == 55)
        #expect(SystemStatsMath.hottest([("gas gauge battery", 31), ("NAND", 40)]) == 40)
        #expect(SystemStatsMath.hottest([("PMU tdie1", -1)]) == nil)
        #expect(SystemStatsMath.hottest([]) == nil)
    }

    /// Reads this Mac: every value is either nil or plausible.
    @Test func realSampleIsPlausible() {
        let s = SystemStats().sample()
        if let h = s.batteryHealthPercent { #expect((0...100).contains(h)) }
        if let l = s.cpuLoadPercent { #expect((0...100).contains(l)) }
        #expect(s.memoryTotalBytes == ProcessInfo.processInfo.physicalMemory)
        if let u = s.memoryUsedBytes, let t = s.memoryTotalBytes { #expect(u <= t) }
        if let c = s.temperatureC { #expect(c > 0 && c < 150) }
        #expect(["nominal", "fair", "serious", "critical"].contains(s.thermalState))
    }

    /// A status poller inside the reuse interval gets the cached sample, not a new sensor sweep.
    @Test func samplesAreReusedWithinTheInterval() {
        var clock = Date(timeIntervalSince1970: 1_000)
        let stats = SystemStats(now: { clock })
        let first = stats.sample()
        clock += SystemStats.reuseInterval - 1
        #expect(stats.sample().memoryUsedBytes == first.memoryUsedBytes)
        #expect(stats.sample().cpuLoadPercent == first.cpuLoadPercent)
    }
}
