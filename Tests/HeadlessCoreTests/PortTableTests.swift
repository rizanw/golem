import Foundation
import Testing
@testable import HeadlessCore

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

private func proc(_ pid: Int32, _ path: String?, startedAt: Date = t0) -> RawProcess {
    RawProcess(pid: pid, parentPid: 1, uid: 501, user: "owner", hasTerminal: false, startedAt: startedAt,
               path: path, bsdName: "p\(pid)", cpuTimeNs: nil, memoryBytes: nil)
}

private func tcp(_ port: UInt16, so: UInt64 = 0, listen: Bool = true, loopback: Bool = false) -> RawSocket {
    RawSocket(soiSo: so, proto: .tcp, localPort: port, remotePort: listen ? 0 : 51000, listening: listen, loopback: loopback)
}

private func udp(_ port: UInt16, so: UInt64 = 0, remote: UInt16 = 0, loopback: Bool = false) -> RawSocket {
    RawSocket(soiSo: so, proto: .udp, localPort: port, remotePort: remote, listening: false, loopback: loopback)
}

// MARK: - Property tests

@Suite("No open port disappears")
struct PortTablePropertyTests {
    @Test(arguments: propertySeeds)
    func everyOpenPortHasARow(seed: UInt64) {
        var g = SeededRandom(seed: seed)
        for _ in 0..<propertyIterations {
            let n = Int.random(in: 0...8, using: &g)
            let pids = (0..<n).map { Int32($0 + 1) }  // pid 1 is launchd
            let procs = pids.map { proc($0, Bool.random(using: &g) ? "/usr/sbin/p\($0)" : nil,
                                       startedAt: t0 + Double(Int.random(in: 0...5, using: &g))) }
            var sockets: [Int32: [RawSocket]] = [:]
            for pid in pids where Int.random(in: 0..<5, using: &g) != 0 {  // some cannot be read
                sockets[pid] = (0..<Int.random(in: 0...4, using: &g)).map { _ in
                    RawSocket(soiSo: UInt64.random(in: 1...6, using: &g),
                              proto: Bool.random(using: &g) ? .tcp : .udp,
                              localPort: UInt16.random(in: 0...6, using: &g),
                              remotePort: Bool.random(using: &g) ? 0 : 443,
                              listening: Bool.random(using: &g), loopback: Bool.random(using: &g))
                }
            }
            let kernel = Set((0..<Int.random(in: 0...4, using: &g)).map { _ in
                PortKey(proto: Bool.random(using: &g) ? .tcp : .udp, port: UInt16.random(in: 1...8, using: &g))
            })
            var groups: [Int32: GroupKey] = [:]
            for pid in pids where Bool.random(using: &g) {
                groups[pid] = Bool.random(using: &g) ? .app(path: "/Applications/A.app") : .service(label: "svc")
            }

            let rows = portRows(processes: procs, sockets: sockets, kernelPorts: kernel, groups: groups)
            let shown = Set(rows.map { PortKey(proto: $0.proto, port: $0.port) })
            let held = Set(sockets.values.joined().filter(\.isListening).map(\.portKey))
            #expect(kernel.isSubset(of: shown))
            #expect(held.isSubset(of: shown))
            #expect(shown == kernel.union(held))  // and nothing that is not open
            // One row per protocol, port and holder.
            let ids = rows.map { "\($0.proto)/\($0.port)/\($0.holderKind)/\($0.holderName ?? "-")" }
            #expect(Set(ids).count == ids.count)
            // Only a launchd row or an unknown holder goes without a link.
            for r in rows where r.pid == nil { #expect(r.holderKind != .process) }
        }
    }
}

// MARK: - Examples

@Suite("Port table examples")
struct PortTableExampleTests {
    @Test func tcpListeningAndUdpWithoutRemoteCount() {
        #expect(tcp(80).isListening)
        #expect(!tcp(80, listen: false).isListening)      // an outgoing or accepted connection
        #expect(udp(5353).isListening)
        #expect(!udp(61000, remote: 53).isListening)      // an outgoing UDP query
        #expect(!udp(0).isListening)
    }

    @Test func ipv4AndIpv6MergeAndReachFollowsTheAddresses() {
        let procs = [proc(200, "/usr/local/bin/node"), proc(201, "/usr/local/bin/redis-server")]
        let rows = portRows(
            processes: procs,
            sockets: [
                200: [tcp(3000, so: 1, loopback: true), tcp(3000, so: 2, loopback: false)],  // 127.0.0.1 + [::]
                201: [tcp(6379, so: 3, loopback: true), tcp(6379, so: 4, loopback: true)],   // 127.0.0.1 + ::1
            ],
            kernelPorts: [], groups: [:])
        #expect(rows == [
            PortRow(port: 3000, proto: .tcp, reach: .network, holderName: "node", holderKind: .process, pid: 200, startedAt: t0),
            PortRow(port: 6379, proto: .tcp, reach: .local, holderName: "redis-server", holderKind: .process, pid: 201, startedAt: t0),
        ])
        #expect(listeningPorts([tcp(3000), tcp(3000), udp(3000), tcp(22, listen: false)])
                == [PortRef(port: 3000, proto: .tcp), PortRef(port: 3000, proto: .udp)])
    }

    @Test func appGroupHoldsAndLinksToItsLongestRunningProcess() {
        let app = GroupKey.app(path: "/Applications/Plex Media Server.app")
        let rows = portRows(
            processes: [proc(300, "/a", startedAt: t0 + 60), proc(301, "/b", startedAt: t0), proc(302, "/c")],
            sockets: [300: [tcp(32400, so: 1)], 301: [tcp(32400, so: 2)], 302: [tcp(32400, so: 3)]],
            kernelPorts: [PortKey(proto: .tcp, port: 32400)],
            groups: [300: app, 301: app])
        #expect(rows == [
            PortRow(port: 32400, proto: .tcp, reach: .network, holderName: "Plex Media Server", holderKind: .process, pid: 301, startedAt: t0),
            PortRow(port: 32400, proto: .tcp, reach: .network, holderName: "c", holderKind: .process, pid: 302, startedAt: t0),
        ])
    }

    @Test func launchdIsDroppedWhenAServiceHoldsTheSameSocket() {
        let ssh = GroupKey.service(label: "com.openssh.sshd")
        let rows = portRows(
            processes: [proc(1, "/sbin/launchd"), proc(20, "/usr/sbin/sshd")],
            sockets: [1: [tcp(22, so: 77)], 20: [tcp(22, so: 77)]],
            kernelPorts: [], groups: [20: ssh])
        #expect(rows == [
            PortRow(port: 22, proto: .tcp, reach: .network, holderName: "com.openssh.sshd", holderKind: .process, pid: 20, startedAt: t0),
        ])
    }

    @Test func portOnlyLaunchdHoldsGetsTheServiceManagerAndNoLink() {
        let rows = portRows(
            processes: [proc(1, "/sbin/launchd")],
            sockets: [1: [tcp(22, so: 77)]],
            kernelPorts: [PortKey(proto: .tcp, port: 22)], groups: [:])
        #expect(rows == [
            PortRow(port: 22, proto: .tcp, reach: .network, holderName: "macOS service manager (launchd)",
                    holderKind: .serviceManager, pid: nil, startedAt: nil),
        ])
    }

    @Test func portOnlyTheKernelTableHasGetsAnUnknownHolder() {
        let rows = portRows(processes: [], sockets: [:], kernelPorts: [PortKey(proto: .udp, port: 137)], groups: [:])
        #expect(rows == [
            PortRow(port: 137, proto: .udp, reach: nil, holderName: nil, holderKind: .unknown, pid: nil, startedAt: nil),
        ])
    }

    /// A system process's port is listed; the table never applies the system rule.
    @Test func systemProcessPortsAreListed() {
        let rows = portRows(processes: [proc(90, "/usr/sbin/mDNSResponder")],
                            sockets: [90: [udp(5353, so: 5)]], kernelPorts: [], groups: [:])
        #expect(rows.map(\.holderName) == ["mDNSResponder"])
    }

    @Test func groupDisplayName() {
        #expect(GroupKey.app(path: "/Applications/Safari.app").displayName == "Safari")
        #expect(GroupKey.service(label: "homebrew.mxcl.postgresql").displayName == "homebrew.mxcl.postgresql")
    }
}
