import Foundation
import Testing
@testable import GolemCore

let sampleReport = StatusReport(
    headlessMode: true,
    protections: [
        .display: .init(enabled: true, active: true, applied: true, reason: nil),
        .input: .init(enabled: true, active: true, applied: false, reason: "Input Monitoring not granted"),
        .mic: .init(enabled: false, active: false, applied: false, reason: nil),
    ],
    powerSource: .battery,
    batteryPercent: 64,
    batteryHealthPercent: 91,
    batteryCycles: 212,
    cpuLoadPercent: 12.5,
    memoryUsedBytes: 8_589_934_592,
    memoryTotalBytes: 17_179_869_184,
    temperatureC: nil,
    thermalState: "nominal",
    lastGuardSleep: .init(at: Date(timeIntervalSince1970: 1_765_800_000), batteryPercent: 20),
    lowBatteryThreshold: 20,
    stateReset: false
)

@Suite("Wire protocol and status report JSON")
struct ProtocolTests {
    @Test func statusReportGolden() throws {
        let json = String(decoding: try WireJSON.encoder().encode(sampleReport), as: UTF8.self)
        let golden = #"{"battery_cycles":212,"battery_health_percent":91,"battery_percent":64,"cpu_load_percent":12.5,"hardware":{"battery":null,"built_in_display":null,"built_in_input":null,"built_in_mic":null,"lid":null},"headless_mode":true,"heartbeat":{"host":null,"last_success_at":null,"on":false},"last_guard_sleep":{"at":"2025-12-15T12:00:00Z","battery_percent":20},"left_unchanged":[],"local_host":null,"local_web_url":null,"low_battery_threshold":20,"memory_total_bytes":17179869184,"memory_used_bytes":8589934592,"power_source":"battery","protections":{"display":{"active":true,"applied":true,"enabled":true,"reason":null},"input":{"active":true,"applied":false,"enabled":true,"reason":"Input Monitoring not granted"},"mic":{"active":false,"applied":false,"enabled":false,"reason":null}},"remote_access":{"on":false,"reason":null,"ssh_host":null,"ssh_reachable":false,"web_console_url":null,"web_reachable":false},"schema_version":1,"state_reset":false,"temperature_c":null,"thermal_state":"nominal","version_skew":false,"versions":{"agent":null,"cli":null,"daemon":null,"homebrew":null}}"#
        #expect(json == golden)
        #expect(try WireJSON.decode(StatusReport.self, from: Data(json.utf8)) == sampleReport)
    }

    @Test func remoteAccessGolden() throws {
        var r = sampleReport
        r.remoteAccess = RemoteAccessStatus(on: true, sshReachable: true, webReachable: false,
                                            reason: "Web console is off; set a password with `golem password`",
                                            webConsoleURL: nil, sshHost: "mac.tailnet.ts.net")
        let data = try WireJSON.encoder().encode(r)
        let obj = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(obj["schema_version"] as? Int == 1)
        let remote = try JSONSerialization.data(withJSONObject: try #require(obj["remote_access"]),
                                                options: [.sortedKeys, .withoutEscapingSlashes])
        #expect(String(decoding: remote, as: UTF8.self)
            == #"{"on":true,"reason":"Web console is off; set a password with `golem password`","ssh_host":"mac.tailnet.ts.net","ssh_reachable":true,"web_console_url":null,"web_reachable":false}"#)
        #expect(try WireJSON.decode(StatusReport.self, from: data) == r)

        r.remoteAccess = RemoteAccessStatus(on: true, sshReachable: true, webReachable: true, reason: nil,
                                            webConsoleURL: "https://mac.tailnet.ts.net/", sshHost: "mac.tailnet.ts.net")
        let json = String(decoding: try WireJSON.encoder().encode(r.remoteAccess), as: UTF8.self)
        #expect(json == #"{"on":true,"reason":null,"ssh_host":"mac.tailnet.ts.net","ssh_reachable":true,"web_console_url":"https://mac.tailnet.ts.net/","web_reachable":true}"#)
    }

    @Test func heartbeatGolden() throws {
        var r = sampleReport
        r.heartbeat = HeartbeatStatus(on: true, host: "hc-ping.com", lastSuccessAt: Date(timeIntervalSince1970: 1_765_800_000))
        let data = try WireJSON.encoder().encode(r)
        let obj = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(obj["schema_version"] as? Int == 1)
        #expect(String(decoding: try WireJSON.encoder().encode(r.heartbeat), as: UTF8.self)
            == #"{"host":"hc-ping.com","last_success_at":"2025-12-15T12:00:00Z","on":true}"#)
        #expect(try WireJSON.decode(StatusReport.self, from: data) == r)

        r.heartbeat = HeartbeatStatus(on: true, host: "kuma.lan", lastSuccessAt: nil)
        #expect(String(decoding: try WireJSON.encoder().encode(r.heartbeat), as: UTF8.self)
            == #"{"host":"kuma.lan","last_success_at":null,"on":true}"#)
        #expect(try WireJSON.decode(StatusReport.self, from: WireJSON.encoder().encode(r)) == r)
        #expect(StatusReport.currentSchemaVersion == 1)
    }

    @Test(arguments: [
        (HeartbeatTestResult.success(status: 200), #"{"status":200,"type":"success"}"#),
        (.httpStatus(404), #"{"status":404,"type":"http_status"}"#),
        (.redirectRefused(status: 302), #"{"status":302,"type":"redirect_refused"}"#),
        (.timedOut, #"{"type":"timed_out"}"#),
        (.failed, #"{"type":"failed"}"#),
        (.abandoned, #"{"type":"abandoned"}"#),
    ])
    func heartbeatTestResultLine(result: HeartbeatTestResult, golden: String) throws {
        let json = String(decoding: try WireJSON.encoder().encode(result), as: UTF8.self)
        #expect(json == golden)
        #expect(try WireJSON.decode(HeartbeatTestResult.self, from: Data(json.utf8)) == result)
    }

    @Test(arguments: [#"{"type":"success"}"#, #"{"type":"teapot"}"#, #"{}"#, #"{"type":"http_status","status":"x"}"#])
    func malformedHeartbeatTestResultsFail(line: String) {
        #expect(throws: (any Error).self) { try WireJSON.decode(HeartbeatTestResult.self, from: Data(line.utf8)) }
    }

    @Test func unavailableValuesAreNullNotOmitted() throws {
        var r = sampleReport
        (r.powerSource, r.batteryPercent) = StatusReport.source(of: .noBattery)
        r.batteryHealthPercent = nil; r.batteryCycles = nil; r.cpuLoadPercent = nil
        r.memoryUsedBytes = nil; r.memoryTotalBytes = nil; r.lastGuardSleep = nil
        let obj = try JSONSerialization.jsonObject(with: WireJSON.encoder().encode(r)) as! [String: Any]
        #expect(obj.count == 23)
        for key in ["battery_percent", "battery_health_percent", "battery_cycles", "cpu_load_percent",
                    "memory_used_bytes", "memory_total_bytes", "temperature_c", "last_guard_sleep",
                    "local_host", "local_web_url"] {
            #expect(obj[key] is NSNull, "\(key) should be null")
        }
        #expect(obj["power_source"] as? String == "mains")
    }

    @Test(arguments: [
        (Request.status, #"{"type":"status"}"#),
        (.command(.setMode(false), confirm: true), #"{"command":"set_mode","confirm":true,"on":false,"type":"command"}"#),
        (.command(.setProtection(.input, false), confirm: false), #"{"command":"set_protection","confirm":false,"enabled":false,"protection":"input","type":"command"}"#),
        (.command(.setThreshold(15), confirm: false), #"{"command":"set_threshold","confirm":false,"percent":15,"type":"command"}"#),
        (.command(.setRemoteAccess(true), confirm: false), #"{"command":"set_remote_access","confirm":false,"on":true,"type":"command"}"#),
        (.command(.setRemoteAccess(false), confirm: false), #"{"command":"set_remote_access","confirm":false,"on":false,"type":"command"}"#),
        (.readiness, #"{"type":"readiness"}"#),
        (.subscribe, #"{"type":"subscribe"}"#),
        (.agentHello(AgentInfo(uid: 501, inputMonitoringGranted: true)), #"{"agent":{"input_monitoring_granted":true,"uid":501},"type":"agent_hello"}"#),
        (.snapshot(.input, .input(keys: [KeyMapping(from: 2, to: 1)])), #"{"protection":"input","snapshot":{"keys":[{"from":2,"to":1}],"kind":"input"},"type":"snapshot"}"#),
        (.snapshot(.mic, .mic(muted: false, volume: 0.5)), #"{"protection":"mic","snapshot":{"kind":"mic","muted":false,"volume":0.5},"type":"snapshot"}"#),
        (.snapshot(.display, nil), #"{"protection":"display","snapshot":null,"type":"snapshot"}"#),
        (.agentState([.display: .applied(reason: nil), .input: .notApplied(reason: "Input Monitoring not granted")]), #"{"states":{"display":{"applied":true,"reason":null},"input":{"applied":false,"reason":"Input Monitoring not granted"}},"type":"agent_state"}"#),
        (.setPassword("correct horse battery"), #"{"password":"correct horse battery","type":"set_password"}"#),
        (.setPassword("caf\u{E9} \"q\" 🙂"), #"{"password":"café \"q\" 🙂","type":"set_password"}"#),
        (.setHeartbeatURL("https://hc-ping.com/abc?x=1"), #"{"type":"set_heartbeat_url","url":"https://hc-ping.com/abc?x=1"}"#),
        (.setHeartbeatURL(nil), #"{"type":"set_heartbeat_url","url":null}"#),
        (.heartbeatSettings, #"{"type":"heartbeat_settings"}"#),
        (.testHeartbeat, #"{"type":"test_heartbeat"}"#),
    ])
    func requestLine(request: Request, golden: String) throws {
        let line = try WireJSON.line(request)
        #expect(String(decoding: line, as: UTF8.self) == golden + "\n")
        #expect(try WireJSON.decode(Request.self, from: line) == request)
    }

    @Test func agentHelloWithoutHardwareDecodesAsNil() throws {
        let line = #"{"agent":{"input_monitoring_granted":true,"uid":501},"type":"agent_hello"}"#
        let request = try WireJSON.decode(Request.self, from: Data(line.utf8))
        guard case .agentHello(let info) = request else {
            Issue.record("expected agent_hello, got \(request)"); return
        }
        #expect(info.hardware == nil)
        #expect(info == AgentInfo(uid: 501, inputMonitoringGranted: true))
    }

    @Test func agentHelloWithHardware() throws {
        let hw = AgentHardware(builtInDisplay: .present, builtInInput: .absent, builtInMic: .unknown)
        let request = Request.agentHello(AgentInfo(uid: 501, inputMonitoringGranted: true, hardware: hw))
        let line = try WireJSON.line(request)
        #expect(String(decoding: line, as: UTF8.self)
            == #"{"agent":{"hardware":{"built_in_display":true,"built_in_input":false,"built_in_mic":null},"input_monitoring_granted":true,"uid":501},"type":"agent_hello"}"# + "\n")
        #expect(try WireJSON.decode(Request.self, from: line) == request)
    }

    @Test(arguments: [(Presence.present, "true"), (.absent, "false"), (.unknown, "null")])
    func presenceWireForm(presence: Presence, json: String) throws {
        #expect(String(decoding: try WireJSON.encoder().encode([presence]), as: UTF8.self) == "[\(json)]")
        #expect(try WireJSON.decode([Presence].self, from: Data("[\(json)]".utf8)) == [presence])
    }

    @Test func responsesRoundTrip() throws {
        let responses: [Response] = [
            .ok(sampleReport), .readiness(nil, daemonVersion: nil),
            .readiness(AgentInfo(uid: 501, inputMonitoringGranted: false), daemonVersion: nil),
            .readiness(AgentInfo(uid: 501, inputMonitoringGranted: true, version: "1.2.3"), daemonVersion: "1.2.4"),
            .desired(Desired(active: [.display], snapshots: [.display: .display(brightness: 0.75)])),
            .error(.notAuthorised), .error(.confirmationRequired(warning: sleepWarning)),
            .error(.command(.thresholdOutOfRange)), .error(.system("pmset failed")),
            .error(.command(.passwordTooShort)),
            .error(.remoteAccessBlocked([.notSignedIn, .notConnected])), .error(.remoteAccessBlocked([.tailscaleNotInstalled])),
            .webConsole(addresses: ["http://192.168.1.10:8080"], error: nil),
            .webConsole(addresses: [], error: "address in use"),
            .heartbeatSettings(url: "http://kuma.lan:3001/api/push/XYZ?status=up"), .heartbeatSettings(url: nil),
            .error(.command(.heartbeatOff)), .error(.command(.heartbeatNotHTTP)),
            .heartbeatTest(.redirectRefused(status: 302)), .heartbeatTest(.timedOut), .heartbeatTest(.failed),
        ]
        for r in responses {
            #expect(try WireJSON.decode(Response.self, from: WireJSON.line(r)) == r)
        }
    }

    @Test(arguments: [
        (Response.error(.notAuthorised), #"{"error":{"code":"not_authorised","message":null},"type":"error"}"#),
        (.error(.confirmationRequired(warning: "w")), #"{"error":{"code":"confirmation_required","message":"w"},"type":"error"}"#),
        (.error(.command(.thresholdOutOfRange)), #"{"error":{"code":"threshold_out_of_range","message":null},"type":"error"}"#),
        (.readiness(nil, daemonVersion: nil), #"{"agent":null,"type":"readiness"}"#),
        (.readiness(nil, daemonVersion: "1.2.3"), #"{"agent":null,"daemon_version":"1.2.3","type":"readiness"}"#),
        (.error(.remoteAccessBlocked([.notSignedIn, .notConnected])), #"{"error":{"code":"remote_access_blocked","message":null,"missing":["not_signed_in","not_connected"]},"type":"error"}"#),
        (.error(.command(.passwordTooShort)), #"{"error":{"code":"password_too_short","message":null},"type":"error"}"#),
        (.webConsole(addresses: ["http://192.168.1.10:8080", "http://mac.local:8080"], error: nil), #"{"addresses":["http://192.168.1.10:8080","http://mac.local:8080"],"type":"web_console"}"#),
        (.webConsole(addresses: [], error: "address in use"), #"{"addresses":[],"error":"address in use","type":"web_console"}"#),
        (.heartbeatSettings(url: "https://hc-ping.com/abc"), #"{"type":"heartbeat_settings","url":"https://hc-ping.com/abc"}"#),
        (.heartbeatSettings(url: nil), #"{"type":"heartbeat_settings","url":null}"#),
        (.heartbeatTest(.success(status: 200)), #"{"result":{"status":200,"type":"success"},"type":"heartbeat_test"}"#),
        (.heartbeatTest(.abandoned), #"{"result":{"type":"abandoned"},"type":"heartbeat_test"}"#),
        (.desired(Desired(active: [.mic, .display], snapshots: [.display: .display(brightness: 0.5)])), #"{"desired":{"active":["display","mic"],"snapshots":{"display":{"brightness":0.5,"kind":"display"}}},"type":"desired"}"#),
    ])
    func responseLine(response: Response, golden: String) throws {
        #expect(String(decoding: try WireJSON.encoder().encode(response), as: UTF8.self) == golden)
    }

    @Test(arguments: [#"{"type":"reboot"}"#, #"{"type":"command","command":"explode"}"#, #"{"type":"command","command":"set_threshold"}"#, #"{"type":"command","command":"set_remote_access"}"#, #"{"type":"error_never"}"#, #"{}"#, #"{"type":"set_password"}"#, #"{"type":"set_password","password":12}"#, #"{"type":"set_heartbeat_url"}"#, #"{"type":"set_heartbeat_url","url":5}"#])
    func malformedRequestsFail(line: String) {
        #expect(throws: (any Error).self) { try WireJSON.decode(Request.self, from: Data(line.utf8)) }
    }
}

private func randomPresence(_ g: inout SeededRandom) -> Presence {
    [Presence.present, .absent, .unknown].randomElement(using: &g)!
}

private func optional<T>(_ g: inout SeededRandom, _ make: (inout SeededRandom) -> T) -> T? {
    Bool.random(using: &g) ? nil : make(&g)
}

@Suite("The hardware wire form is complete and round-trips")
struct HardwareWireTests {
    static let existingKeys: Set<String> = [
        "schema_version", "headless_mode", "protections", "power_source", "battery_percent",
        "battery_health_percent", "battery_cycles", "cpu_load_percent", "memory_used_bytes",
        "memory_total_bytes", "temperature_c", "thermal_state", "last_guard_sleep", "low_battery_threshold",
        "state_reset", "left_unchanged", "remote_access", "heartbeat",
    ]
    static let hardwareKeys: Set<String> = ["battery", "lid", "built_in_display", "built_in_input", "built_in_mic"]

    @Test(arguments: propertySeeds)
    func completeAndRoundTrips(seed: UInt64) throws {
        var g = SeededRandom(seed: seed)
        for _ in 0..<propertyIterations {
            var r = sampleReport
            r.headlessMode = Bool.random(using: &g)
            (r.powerSource, r.batteryPercent) = StatusReport.source(
                of: [PowerState.mains, .noBattery, .battery(percent: Int.random(in: 0...100, using: &g))]
                    .randomElement(using: &g)!)
            r.batteryHealthPercent = optional(&g) { Int.random(in: 0...100, using: &$0) }
            r.batteryCycles = optional(&g) { Int.random(in: 0...2000, using: &$0) }
            r.cpuLoadPercent = optional(&g) { Double(Int.random(in: 0...1000, using: &$0)) / 10 }
            r.temperatureC = optional(&g) { Double(Int.random(in: 0...1000, using: &$0)) / 10 }
            r.lastGuardSleep = optional(&g) { .init(at: Date(timeIntervalSince1970: 1_765_800_000),
                                                   batteryPercent: Int.random(in: 5...50, using: &$0)) }
            r.stateReset = Bool.random(using: &g)
            r.hardware = HardwareProfile(battery: randomPresence(&g), lid: randomPresence(&g),
                                         builtInDisplay: randomPresence(&g), builtInInput: randomPresence(&g),
                                         builtInMic: randomPresence(&g))

            let data = try WireJSON.encoder().encode(r)
            let obj = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            #expect(Set(obj.keys) == Self.existingKeys.union(["hardware", "versions", "version_skew", "local_host", "local_web_url"]))
            #expect(obj["schema_version"] as? Int == 1)
            let hw = try #require(obj["hardware"] as? [String: Any])
            #expect(Set(hw.keys) == Self.hardwareKeys)
            let expected: [String: Presence] = [
                "battery": r.hardware.battery, "lid": r.hardware.lid,
                "built_in_display": r.hardware.builtInDisplay, "built_in_input": r.hardware.builtInInput,
                "built_in_mic": r.hardware.builtInMic,
            ]
            for (key, presence) in expected {
                switch presence {
                case .unknown: #expect(hw[key] is NSNull, "\(key) should be null")
                case .present: #expect(hw[key] as? Bool == true)
                case .absent: #expect(hw[key] as? Bool == false)
                }
            }
            #expect(try WireJSON.decode(StatusReport.self, from: data) == r)
        }
    }

    @Test func reportWithoutHardwareDecodesAllUnknown() throws {
        var obj = try #require(try JSONSerialization.jsonObject(with: WireJSON.encoder().encode(sampleReport))
            as? [String: Any])
        obj.removeValue(forKey: "hardware")
        let decoded = try WireJSON.decode(StatusReport.self, from: JSONSerialization.data(withJSONObject: obj))
        #expect(decoded.hardware == .unknown)
        #expect(decoded == sampleReport)
    }

    @Test func reportWithVersionsRoundTrips() throws {
        var r = sampleReport
        r.versions = Versions(cli: "1.2.3", daemon: "1.2.3", agent: nil, homebrew: "1.2.4")
        r.versionSkew = true
        let json = String(decoding: try WireJSON.encoder().encode(r), as: UTF8.self)
        #expect(json.contains(#""version_skew":true,"versions":{"agent":null,"cli":"1.2.3","daemon":"1.2.3","homebrew":"1.2.4"}"#))
        #expect(try WireJSON.decode(StatusReport.self, from: Data(json.utf8)) == r)
    }

    @Test func reportWithoutVersionsDecodesUnknownAndNoSkew() throws {
        var obj = try #require(try JSONSerialization.jsonObject(with: WireJSON.encoder().encode(sampleReport))
            as? [String: Any])
        obj.removeValue(forKey: "versions")
        obj.removeValue(forKey: "version_skew")
        let decoded = try WireJSON.decode(StatusReport.self, from: JSONSerialization.data(withJSONObject: obj))
        #expect(decoded.versions == Versions())
        #expect(decoded.versionSkew == false)
        #expect(decoded == sampleReport)
    }

    @Test func versionsWithMissingKeysDecodeAsNil() throws {
        let v = try WireJSON.decode(Versions.self, from: Data(#"{"cli":"1.0.0"}"#.utf8))
        #expect(v == Versions(cli: "1.0.0"))
    }

    @Test func readinessFromOlderDaemonHasNoVersion() throws {
        let line = Data(#"{"agent":{"input_monitoring_granted":true,"uid":501},"type":"readiness"}"#.utf8)
        #expect(try WireJSON.decode(Response.self, from: line)
            == .readiness(AgentInfo(uid: 501, inputMonitoringGranted: true), daemonVersion: nil))
    }

    @Test func agentHelloCarriesVersion() throws {
        let request = Request.agentHello(AgentInfo(uid: 501, inputMonitoringGranted: true, version: "1.2.3"))
        let line = try WireJSON.line(request)
        #expect(String(decoding: line, as: UTF8.self)
            == #"{"agent":{"input_monitoring_granted":true,"uid":501,"version":"1.2.3"},"type":"agent_hello"}"# + "\n")
        #expect(try WireJSON.decode(Request.self, from: line) == request)
    }

    @Test func goldenHardware() throws {
        let p = HardwareProfile(battery: .present, lid: .absent, builtInDisplay: .unknown,
                                builtInInput: .present, builtInMic: .absent)
        #expect(String(decoding: try WireJSON.encoder().encode(p), as: UTF8.self)
            == #"{"battery":true,"built_in_display":null,"built_in_input":true,"built_in_mic":false,"lid":false}"#)
        #expect(StatusReport.currentSchemaVersion == 1)
    }
}
