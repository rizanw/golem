import Foundation
import Testing
import GolemCore
import GolemSystem
@testable import golemd

private final class ServerRig {
    let path = "/tmp/golem-\(UUID().uuidString.prefix(8)).sock"
    let queue = DispatchQueue(label: "test.controller")
    let store = FakeStore()
    let power = FakePowerControl()
    let server: IPCServer
    let controller: Controller

    init(owner: UInt32?) throws {
        store.owner = owner
        power.lid = .open
        server = IPCServer(path: path, queue: queue, log: { _ in })
        controller = Controller(store: store, power: power, source: FakePowerSource(.mains),
                                agent: server, log: { _ in })
        server.controller = controller
        try queue.sync { try server.start() }
    }

    deinit { queue.sync { server.stop() } }
}

@Suite("IPC server and client", .serialized)
struct IPCTests {
    @Test func roundTripStatusAndCommand() throws {
        let rig = try ServerRig(owner: getuid())
        let client = try IPCClient(path: rig.path)
        guard case .ok(let s) = try client.send(.status) else { Issue.record("expected ok"); return }
        #expect(s.headlessMode == false)
        guard case .ok(let s2) = try client.send(.command(.setThreshold(15), confirm: false)) else {
            Issue.record("expected ok"); return
        }
        #expect(s2.lowBatteryThreshold == 15)
        #expect(try client.send(.command(.setThreshold(99), confirm: false)) == .error(.command(.thresholdOutOfRange)))
        #expect(try client.send(.readiness) == .readiness(nil, daemonVersion: GolemVersion.current))
    }

    @Test func subscribeGetsCurrentThenPushedDesired() throws {
        let rig = try ServerRig(owner: getuid())
        let sub = try IPCClient(path: rig.path)
        #expect(try sub.subscribe() == .desired(Desired(active: [], snapshots: [:])))
        #expect(rig.queue.sync { rig.server.agentConnected })

        let cli = try IPCClient(path: rig.path)
        guard case .ok = try cli.send(.command(.setMode(true), confirm: false)) else { Issue.record(); return }
        #expect(try sub.receive() == .desired(Desired(active: [.display, .input, .mic], snapshots: [:])))
        _ = try cli.send(.command(.setProtection(.mic, false), confirm: false))
        #expect(try sub.receive() == .desired(Desired(active: [.display, .input], snapshots: [:])))
    }

    @Test func unauthorisedPeerIsRefusedForEveryRequest() throws {
        let me = getuid()
        try #require(me != 0, "run as a normal user")
        let rig = try ServerRig(owner: me + 1)
        let client = try IPCClient(path: rig.path)
        #expect(try client.send(.status) == .error(.notAuthorised))
        #expect(try client.send(.command(.setMode(true), confirm: false)) == .error(.notAuthorised))
        #expect(try client.send(.readiness) == .error(.notAuthorised))
        #expect(rig.store.saves == 0)
        // The agent's requests are authorised too.
        let hello = AgentInfo(uid: me, inputMonitoringGranted: false)
        #expect(try client.send(.agentHello(hello)) == .error(.notAuthorised))
        #expect(try client.send(.snapshot(.display, .display(brightness: 0.1))) == .error(.notAuthorised))
        let sub = try IPCClient(path: rig.path)
        #expect(try sub.subscribe() == .error(.notAuthorised))
        // A refused subscribe is not a subscribe connection.
        #expect(!rig.queue.sync { rig.server.agentConnected })
        #expect(rig.store.saves == 0)
    }

    @Test func peerCredentialIsTheConnectingUser() throws {
        let rig = try ServerRig(owner: getuid())
        _ = try IPCClient(path: rig.path).send(.status)
        // The owner check above passes only if LOCAL_PEERCRED returned our uid; with no owner set, the same caller is refused (unless it is root).
        rig.store.owner = nil
        let r = try IPCClient(path: rig.path).send(.status)
        #expect(r == (getuid() == 0 ? r : .error(.notAuthorised)))
    }

    @Test func malformedLineGetsAnErrorAndConnectionStaysUsable() throws {
        let rig = try ServerRig(owner: getuid())
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: Array(rig.path.utf8)) }
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        try #require(rc == 0)
        let msg = Array("not json\n{\"type\":\"status\"}\n".utf8)
        _ = write(fd, msg, msg.count)
        var buf = [UInt8](repeating: 0, count: 65536)
        var got = Data()
        while got.filter({ $0 == 0x0A }).count < 2 {
            let n = read(fd, &buf, buf.count)
            if n <= 0 { break }
            got.append(contentsOf: buf[0..<n])
        }
        close(fd)
        let lines = got.split(separator: 0x0A).map { try? WireJSON.decode(Response.self, from: Data($0)) }
        #expect(lines.count == 2)
        if case .error(.system)?? = lines.first {} else { Issue.record("expected system error, got \(String(describing: lines.first))") }
        if case .ok?? = lines.last {} else { Issue.record("expected ok") }
    }

    @Test func socketIsWorldConnectable() throws {
        let rig = try ServerRig(owner: getuid())
        let attrs = try FileManager.default.attributesOfItem(atPath: rig.path)
        #expect((attrs[.posixPermissions] as? Int) == 0o666)
    }
}

@Suite("IPC server stays responsive", .serialized)
struct IPCResponsivenessTests {
    private func rawConnect(_ path: String) throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var addr = try #require(unixAddress(path))
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        try #require(rc == 0)
        return fd
    }

    @Test func peerThatNeverReadsDoesNotStallOthers() throws {
        let path = "/tmp/golem-\(UUID().uuidString.prefix(8)).sock"
        let queue = DispatchQueue(label: "test.stall")
        let store = FakeStore()
        store.owner = getuid()
        let server = IPCServer(path: path, queue: queue, log: { _ in })
        let controller = Controller(store: store, power: FakePowerControl(), source: FakePowerSource(),
                                    agent: server, log: { _ in })
        server.controller = controller
        try queue.sync { try server.start() }
        defer { queue.sync { server.stop() } }

        // A peer floods requests and never reads its replies.
        let flooder = try rawConnect(path)
        defer { close(flooder) }
        _ = fcntl(flooder, F_SETFL, fcntl(flooder, F_GETFL) | O_NONBLOCK)
        let line = Array("{\"type\":\"agent_state\",\"states\":{}}\n".utf8)
        for _ in 0..<2000 { if write(flooder, line, line.count) < 0 { break } }

        // Another peer must still get a reply, within a bounded time.
        let fd = try rawConnect(path)
        defer { close(fd) }
        var tv = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        let req = Array("{\"type\":\"status\"}\n".utf8)
        #expect(write(fd, req, req.count) == req.count)
        var buf = [UInt8](repeating: 0, count: 65536)
        var got = Data()
        while !got.contains(0x0A) {
            let n = read(fd, &buf, buf.count)
            if n <= 0 { break }
            got.append(contentsOf: buf[0..<n])
        }
        let reply = got.split(separator: 0x0A).first.flatMap { try? WireJSON.decode(Response.self, from: Data($0)) }
        if case .ok? = reply {} else { Issue.record("no reply within 2 s: \(String(decoding: got, as: UTF8.self))") }
    }
}

@Suite("IPC remote access replies", .serialized)
struct IPCRemoteAccessTests {
    /// A blocked turn-on answers over the socket with `remote_access_blocked`.
    @Test func blockedTurnOnRepliesOverTheSocket() throws {
        let path = "/tmp/golem-\(UUID().uuidString.prefix(8)).sock"
        let queue = DispatchQueue(label: "test.ipc.remote")
        let store = FakeStore()
        store.owner = getuid()
        let server = IPCServer(path: path, queue: queue, log: { _ in })
        let c = Controller(store: store, power: FakePowerControl(), source: FakePowerSource(.mains),
                           agent: server, queue: queue, log: { _ in })
        let ts = FakeTailscale(TailscaleFacts(installed: true, backend: .stopped, dnsName: "mac.example.ts.net", serve: .foreign))
        c.remote = RemoteAccessService(tailscale: ts, filter: FakePacketFilter(), webPort: 8420,
                                       queue: DispatchQueue(label: "test.ipc.remote.service"))
        c.webConsoleEnabled = { true }
        server.controller = c
        try queue.sync { try server.start() }
        defer { queue.sync { server.stop() } }
        let client = try IPCClient(path: path)
        #expect(try client.send(.command(.setRemoteAccess(true), confirm: false))
                == .error(.remoteAccessBlocked([.notConnected])))
    }
}
