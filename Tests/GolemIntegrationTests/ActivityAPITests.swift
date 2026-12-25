import Foundation
import Testing
import GolemCore
@testable import golemd
@testable import GolemSystem

/// `GET /api/processes` and `GET /api/ports` through the router.
///
/// Requests go to `WebServer.route` and are awaited, so no test thread blocks on a socket: the
/// lists are answered on other queues, and blocking here would starve them under parallel tests.
@Suite("Web API: process and port lists", .serialized)
struct ActivityAPITests {
    private func rig() throws -> WebRig {
        let rig = try WebRig()
        let m = sampleMachine()
        rig.reader.procs = m.procs
        rig.reader.socketsByPid = m.socketsByPid
        rig.reader.ports = m.ports
        rig.catalog.labelsByPid = [140: "com.openssh.sshd", 300: "com.plexapp.plexmediaserver"]
        rig.activityClock.now = rig.now
        return rig
    }

    @Test func signedInGetsBothLists() async throws {
        let rig = try rig()
        let token = rig.session()
        let p = await rig.route("GET", "/api/processes", token: token)
        #expect(p.status == 200)
        #expect(p.header("Content-Type") == "application/json")
        #expect(p.header("Cache-Control") == "no-store")
        let procs = try WireJSON.decoder().decode(ProcessListReply.self, from: p.body)
        #expect(procs.processes.map(\.pid) == [0, 1, 140, 300, 812, 813, 900])
        let q = await rig.route("GET", "/api/ports", token: token)
        #expect(q.status == 200)
        let ports = try WireJSON.decoder().decode(PortListReply.self, from: q.body)
        #expect(ports.ports.contains { $0.port == 32400 && $0.holderName == "com.plexapp.plexmediaserver" })
        // One sample fed both lists.
        #expect(rig.reader.processReads == 1)
    }

    @Test func withoutASessionTheSamplerIsNeverReached() async throws {
        let rig = try rig()
        var unknown = WebSessions()
        let tokens: [String?] = [nil, "AAAA", unknown.create(generation: "x", now: rig.now, token: WebSessions.newToken())]
        for path in ["/api/processes", "/api/ports"] {
            for token in tokens {
                let r = await rig.route("GET", path, token: token)
                #expect(r.status == 401)
                #expect(r.body.isEmpty)
            }
        }
        #expect(rig.reader.processReads == 0)
        #expect(rig.catalog.asked.isEmpty)
    }

    @Test func aSessionThatEndsDuringTheReadGets401() async throws {
        let rig = try rig()
        let token = rig.session()
        // Hold the sampler as a slow read would.
        let gate = DispatchSemaphore(value: 0)
        rig.sampler.queue.async { gate.wait() }
        let req = rig.request("GET", "/api/processes", token: token)
        let r = await withCheckedContinuation { c in
            // `queue` is serial: the request passes the first check and waits at the sampler,
            // then the session ends, then the read finishes.
            rig.queue.async { rig.web.route(req, device: "127.0.0.1") { c.resume(returning: $0) } }
            rig.queue.async {
                #expect(rig.reader.processReads == 0)
                rig.web.sessions.end(token)
                gate.signal()
            }
        }
        #expect(rig.reader.processReads == 1)
        #expect(r.status == 401)
        #expect(r.body.isEmpty)
    }

    @Test func otherMethodsAre405AndChangeNothing() async throws {
        let rig = try rig()
        let token = rig.session()
        for path in ["/api/processes", "/api/ports"] {
            for method in ["POST", "PUT", "DELETE", "PATCH"] {
                let r = await rig.route(method, path, token: token, body: #"{"pid":300,"signal":9}"#)
                #expect(r.status == 405)
            }
        }
        #expect(rig.reader.processReads == 0)
    }

    @Test func aFailedProcessListIs503WithTheReason() async throws {
        let rig = try rig()
        rig.reader.failProcesses = ReadFailed()
        let token = rig.session()
        for path in ["/api/processes", "/api/ports"] {
            let r = await rig.route("GET", path, token: token)
            #expect(r.status == 503)
            #expect(jsonObject(r.body) as? [String: String] == ["error": "Cannot read the list of processes: operation not permitted"])
        }
    }

    @Test func aFailedKernelTableIs503ForPortsOnly() async throws {
        let rig = try rig()
        rig.reader.failPorts = ReadFailed()
        let token = rig.session()
        #expect(await rig.route("GET", "/api/processes", token: token).status == 200)
        let r = await rig.route("GET", "/api/ports", token: token)
        #expect(r.status == 503)
        #expect(jsonObject(r.body)["error"] as? String == "Cannot read the kernel's port table: operation not permitted")
    }

    /// The first list starts the check and does not wait for it; a later one carries the answer.
    @Test func aPortsRequestAsksAndALaterOneAnswers() async throws {
        let asked = FakeFrontPages()
        let clock = SharedClock()
        let s = ActivitySampler(reader: sampleMachine(), catalog: FakeLaunchdCatalog(), clock: { clock.now }, frontPages: asked)
        func web() async throws -> [UInt16: Bool?] {
            let r = try WireJSON.decoder().decode(PortListReply.self, from: await ask(s, .ports).body)
            return Dictionary(r.ports.map { ($0.port, $0.web) }, uniquingKeysWith: { a, _ in a })
        }
        _ = await ask(s, .processes)
        s.queue.sync {}
        #expect(asked.ports.isEmpty)

        // The check hangs, yet lists keep coming.
        #expect(try await web()[32400] == .some(nil))
        clock.advance(2)
        #expect(try await web()[32400] == .some(nil))
        s.queue.sync {}
        #expect(asked.ports == [32400])   // not SSH, UDP or a port of unknown reach

        asked.answer(32400, true)
        s.queue.sync {}
        clock.advance(2)
        #expect(try await web()[32400] == .some(true))
        #expect(try await web()[22] == .some(nil))
    }

    /// A real process started with options: neither the options nor their values reach the reply.
    @Test func noStartOptionsInAReply() async throws {
        let marker = "golem-secret-\(UUID().uuidString.prefix(8))"
        // Spawned with no inherited descriptors, so other tests' connections are not held open.
        // bash itself, since /bin/sh starts another shell and changes name; two commands keep it from becoming sleep.
        let child = try #require(ChildProcess.spawn("/bin/bash", ["-c", "sleep 30; : --token=\(marker)", marker]))
        defer { kill(child, SIGKILL); var st: Int32 = 0; waitpid(child, &st, 0) }

        let s = ActivitySampler(reader: ProcessReader(), catalog: FakeLaunchdCatalog())
        let r = await ask(s, .processes)
        #expect(r.status == 200)
        let text = String(decoding: r.body, as: UTF8.self)
        let reply = try WireJSON.decoder().decode(ProcessListReply.self, from: r.body)
        let row = try #require(reply.processes.first { $0.pid == child })
        #expect(row.name == "bash")
        #expect(!text.contains(marker))
        #expect(!text.contains("--token"))
        #expect(!text.contains("sleep 30"))
        // No row has a field for start options.
        let rows = try #require(jsonObject(r.body)["processes"] as? [[String: Any]])
        #expect(rows.allSatisfy { Set($0.keys) == ["pid", "started_at", "name", "path", "user", "cpu_percent",
                                                     "cpu_state", "memory_bytes", "ports", "group", "system"] })
    }

    /// The real reader and the real launchd catalogue feed both lists end to end,
    /// and a TCP port this test opens shows up held by this process.
    @Test func realMachineFeedsBothLists() async throws {
        let tcp = try openSocket(SOCK_STREAM, listen: true)
        defer { close(tcp.fd) }
        let s = ActivitySampler(reader: ProcessReader(), catalog: LaunchdCatalog())
        let p = await ask(s, .processes)
        #expect(p.status == 200)
        let procs = try WireJSON.decoder().decode(ProcessListReply.self, from: p.body)
        let me = getpid()
        #expect(procs.processes.contains { $0.pid == me })
        #expect(procs.processes.contains { $0.pid == 1 })
        let q = await ask(s, .ports)
        #expect(q.status == 200)
        let ports = try WireJSON.decoder().decode(PortListReply.self, from: q.body)
        #expect(ports.ports.contains { $0.port == tcp.port && $0.proto == .tcp && $0.pid == me })
    }

    /// `/api/status` keeps its two keys and the same status report.
    @Test func statusIsUnchanged() async throws {
        let rig = try rig()
        let token = rig.session()
        _ = await rig.route("GET", "/api/processes", token: token)
        let s = await rig.route("GET", "/api/status", token: token)
        #expect(s.status == 200)
        let obj = jsonObject(s.body)
        #expect(Set(obj.keys) == ["status", "at"])
        let report = try #require(rig.queue.sync { rig.controller.statusReport() })
        let status = try JSONSerialization.data(withJSONObject: obj["status"] as Any, options: [.sortedKeys])
        let expected = try JSONSerialization.data(
            withJSONObject: try JSONSerialization.jsonObject(with: try WireJSON.encoder().encode(report)), options: [.sortedKeys])
        #expect(status == expected)
        let statusKeys = (obj["status"] as? [String: Any]).map { Set($0.keys) } ?? []
        #expect(statusKeys.isDisjoint(with: ["processes", "ports", "groups"]))
    }
}

extension HTTPResponse {
    func header(_ name: String) -> String? { headers.first { $0.0.lowercased() == name.lowercased() }?.1 }
}

extension WebRig {
    /// Sends one request through the router on `queue` and awaits its reply.
    func route(_ method: String, _ path: String, token: String?, body: String = "") async -> HTTPResponse {
        await route(request(method, path, token: token, body: body))
    }

    func route(_ req: HTTPRequest) async -> HTTPResponse {
        await withCheckedContinuation { c in
            queue.async { [web] in web.route(req, device: "127.0.0.1") { c.resume(returning: $0) } }
        }
    }

    func request(_ method: String, _ path: String, token: String?, body: String = "") -> HTTPRequest {
        var headers = [HTTPHeader(name: "host", value: "127.0.0.1:8420")]
        if let token { headers.append(HTTPHeader(name: "authorization", value: "Bearer \(token)")) }
        if method != "GET" { headers.append(HTTPHeader(name: "content-type", value: "application/json")) }
        return HTTPRequest(method: method, target: path, headers: headers, body: Data(body.utf8))
    }
}
