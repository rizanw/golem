import Foundation
import Testing
@testable import GolemCore

private let at = Date(timeIntervalSince1970: 1_800_000_000)       // 2027-01-15T08:00:00Z
private let started = Date(timeIntervalSince1970: 1_799_996_400)  // one hour earlier

private func json<T: Encodable>(_ value: T) throws -> String {
    String(decoding: try WireJSON.encoder().encode(value), as: UTF8.self)
}

@Suite("List reply shapes")
struct ActivityListTests {
    @Test func processesReplyGolden() throws {
        let reply = ProcessListReply(at: at, ageMs: 420, processes: [
            ProcessRow(
                pid: 812, startedAt: started, name: "Safari",
                path: "/Applications/Safari.app/Contents/MacOS/Safari", user: "owner",
                cpuPercent: 12.5, cpuState: .measured, memoryBytes: 104_857_600,
                ports: [PortRef(port: 8080, proto: .tcp)],
                group: ProcessGroupRef(key: "app:/Applications/Safari.app", name: "Safari", kind: .app),
                system: false
            ),
            ProcessRow(
                pid: 0, startedAt: started, name: "kernel_task", path: nil, user: nil,
                cpuPercent: nil, cpuState: .unknown, memoryBytes: nil,
                ports: nil, group: nil, system: true
            ),
        ])
        let expected = """
        {"age_ms":420,"at":"2027-01-15T08:00:00Z","processes":[\
        {"cpu_percent":12.5,"cpu_state":"measured","group":{"key":"app:/Applications/Safari.app","kind":"app","name":"Safari"},\
        "memory_bytes":104857600,"name":"Safari","path":"/Applications/Safari.app/Contents/MacOS/Safari","pid":812,\
        "ports":[{"port":8080,"protocol":"tcp"}],"started_at":"2027-01-15T07:00:00Z","system":false,"user":"owner"},\
        {"cpu_percent":null,"cpu_state":"unknown","group":null,"memory_bytes":null,"name":"kernel_task","path":null,\
        "pid":0,"ports":null,"started_at":"2027-01-15T07:00:00Z","system":true,"user":null}]}
        """
        #expect(try json(reply) == expected)
        #expect(try WireJSON.decoder().decode(ProcessListReply.self, from: Data(expected.utf8)) == reply)
    }

    @Test func portsReplyGolden() throws {
        let reply = PortListReply(at: at, ageMs: 0, ports: [
            PortRow(port: 22, proto: .tcp, reach: .network, holderName: "Remote Login",
                    holderKind: .process, pid: 140, startedAt: started),
            PortRow(port: 5353, proto: .udp, reach: .local,
                    holderName: "macOS service manager (launchd)", holderKind: .serviceManager,
                    pid: nil, startedAt: nil),
            PortRow(port: 49152, proto: .tcp, reach: nil, holderName: nil,
                    holderKind: .unknown, pid: nil, startedAt: nil),
        ])
        let expected = """
        {"age_ms":0,"at":"2027-01-15T08:00:00Z","ports":[\
        {"holder_kind":"process","holder_name":"Remote Login","pid":140,"port":22,"protocol":"tcp","reach":"network","started_at":"2027-01-15T07:00:00Z","web":null},\
        {"holder_kind":"service_manager","holder_name":"macOS service manager (launchd)","pid":null,"port":5353,"protocol":"udp","reach":"local","started_at":null,"web":null},\
        {"holder_kind":"unknown","holder_name":null,"pid":null,"port":49152,"protocol":"tcp","reach":null,"started_at":null,"web":null}]}
        """
        #expect(try json(reply) == expected)
        #expect(try WireJSON.decoder().decode(PortListReply.self, from: Data(expected.utf8)) == reply)
    }

    /// A process carries no start options, so its name comes from the path or `pbi_name` only.
    @Test func rawProcessNameAndNoArguments() {
        let p = RawProcess(pid: 9, parentPid: 1, uid: 501, user: "owner", hasTerminal: true, startedAt: started,
                           path: "/usr/local/bin/node", bsdName: "node", cpuTimeNs: nil, memoryBytes: nil)
        #expect(p.name == "node")
        let labels = Mirror(reflecting: p).children.compactMap(\.label)
        #expect(!labels.contains { $0.lowercased().contains("arg") || $0.lowercased().contains("command") })
        var k = p
        k.path = nil
        k.bsdName = "kernel_task"
        #expect(k.name == "kernel_task")
    }
}
