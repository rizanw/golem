import Foundation
import Testing
import HeadlessCore
import HeadlessSystem
@testable import headlessd
@testable import headless

/// The in-process CLI drives a real Daemon (real StateStore, IPC socket, HeartbeatService
/// and HeartbeatClient) that sends to a local HTTP listener. Only the power, Tailscale and packet-filter
/// sides and the 300 s timer are fakes, so no test waits five minutes.
private final class EndToEndRig {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hb-e2e-\(UUID().uuidString)")
    let sock = "/tmp/hm-e2e-\(UUID().uuidString.prefix(8)).sock"
    let queue = DispatchQueue(label: "test.e2e")
    let hbQueue = DispatchQueue(label: "test.e2e.heartbeat")
    let wake = FakeWake()
    let timer = FakeHeartbeatTimer()
    private(set) var daemon: Daemon!

    init() throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try StateStore(directory: dir).saveOwner(uid: getuid())
        try start()
    }

    func start() throws {
        let power = FakePowerControl()
        power.lid = .closed
        daemon = Daemon(store: StateStore(directory: dir), power: power, source: FakePowerSource(.mains), wake: wake,
                        socketPath: sock, queue: queue,
                        tailscale: FakeTailscale(), filter: FakePacketFilter(),
                        heartbeatClient: HeartbeatClient(), heartbeatQueue: hbQueue, heartbeatTimer: timer,
                        log: { _ in })
        try queue.sync { try daemon.start() }
    }

    func stop() { queue.sync { daemon.stop() } }

    deinit {
        stop()
        try? FileManager.default.removeItem(at: dir)
    }

    var heartbeatFile: URL { StateStore(directory: dir).heartbeatURL }

    func run(_ args: String...) -> (code: Int32, out: String, err: String) {
        var out: [String] = [], err: [String] = []
        let env = CLIEnv(socketPath: sock, out: { out.append($0) }, err: { err.append($0) },
                         timeZone: TimeZone(identifier: "UTC")!)
        let code = CLI.run(args, env: env)
        return (code, out.joined(separator: "\n"), err.joined(separator: "\n"))
    }

    func heartbeatLine() -> String? {
        run("status").out.split(separator: "\n").map(String.init).first { $0.hasPrefix("Heartbeat:") }
    }
}

/// Polls until `cond` holds or `seconds` pass; real sends finish on URLSession's own threads.
private func eventually(_ seconds: TimeInterval = 5, _ cond: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end {
        if cond() { return true }
        Thread.sleep(forTimeInterval: 0.02)
    }
    return cond()
}

@Suite("Heartbeat end to end: CLI, daemon and a real send", .serialized)
struct HeartbeatEndToEndTests {
    static let path = "/api/push/e2e-secret-token?status=up&msg=OK%20now&ping="

    @Test func setTestStatusWakeRestartAndClear() throws {
        let listener = try Listener(.status(200))
        defer { listener.stop() }
        let url = "http://127.0.0.1:\(listener.port)\(Self.path)"
        let rig = try EndToEndRig()

        // Off: nothing is sent and a test is refused.
        #expect(rig.run("heartbeat", "show").out == "Heartbeat: off")
        #expect(rig.heartbeatLine()?.hasSuffix("off") == true)
        let refused = rig.run("heartbeat", "test")
        #expect(refused.code == 1)
        #expect(refused.err == "Heartbeat is off")
        #expect(listener.requests.isEmpty)

        // Set: saved with mode 0600, sent at once to the exact path and query, and the 2xx reaches the
        // status report masked to the host.
        let set = rig.run("heartbeat", "set", url)
        #expect(set.code == 0)
        #expect(set.out == "Heartbeat: on (127.0.0.1)")
        let attrs = try FileManager.default.attributesOfItem(atPath: rig.heartbeatFile.path)
        #expect((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        #expect(eventually { listener.requests.count == 1 })
        #expect(listener.requests.first?.components(separatedBy: "\r\n").first == "GET \(Self.path) HTTP/1.1")
        #expect(eventually { rig.heartbeatLine()?.contains("last success") == true })
        let line = try #require(rig.heartbeatLine())
        #expect(line.contains("on (127.0.0.1)"))
        for secret in ["e2e-secret-token", "status=up", "/api/push", "\(listener.port)"] {
            #expect(!line.contains(secret))
        }
        #expect(!rig.run("status").out.contains("e2e-secret-token"))

        // The CLI shows the full URL.
        #expect(rig.run("heartbeat", "show").out == url)

        // A test send goes out and reports the real code.
        let test = rig.run("heartbeat", "test")
        #expect(test.code == 0)
        #expect(test.out == "Heartbeat sent: the service answered 200")
        #expect(listener.requests.count == 2)

        // Wake sends at once.
        rig.wake.fire()
        #expect(eventually { listener.requests.count == 3 })

        // A daemon restart loads the saved URL and sends at once.
        rig.stop()
        try rig.start()
        #expect(eventually { listener.requests.count == 4 })
        #expect(rig.run("heartbeat", "show").out == url)

        // Clear: the file is gone and nothing more is sent.
        let clear = rig.run("heartbeat", "clear")
        #expect(clear.code == 0)
        #expect(clear.out == "Heartbeat: off")
        #expect(!FileManager.default.fileExists(atPath: rig.heartbeatFile.path))
        rig.wake.fire()
        Thread.sleep(forTimeInterval: 0.3)
        #expect(listener.requests.count == 4)
        #expect(listener.requests.allSatisfy { $0.hasPrefix("GET \(Self.path) HTTP/1.1") })
    }

    @Test func failingServiceLeavesNoSuccessAndTestExitsOne() throws {
        let listener = try Listener(.status(404))
        defer { listener.stop() }
        let rig = try EndToEndRig()
        #expect(rig.run("heartbeat", "set", "http://127.0.0.1:\(listener.port)/ping").code == 0)
        #expect(eventually { listener.requests.count == 1 })
        let test = rig.run("heartbeat", "test")
        #expect(test.code == 1)
        #expect(test.err == "HTTP 404")
        #expect(rig.heartbeatLine() == "Heartbeat:             on (127.0.0.1) · no success yet")
        // Headless mode commands still answer after failed sends.
        #expect(rig.run("status").code == 0)
    }
}
