import Foundation
import Testing
import GolemCore
import GolemSystem
@testable import golemd

typealias HTTPReply = (status: Int, headers: [String: String], body: Data)

extension WebRig {
    static let json = "Content-Type: application/json"

    func login(_ password: String = WebRig.password) throws -> HTTPReply {
        let body = String(decoding: try JSONEncoder().encode(["password": password]), as: UTF8.self)
        return try RawHTTP.request(port, "POST", "/api/login", headers: [Self.json], body: body)
    }

    /// Signs in and returns the session token from the reply.
    func signIn() throws -> String {
        let r = try login()
        try #require(r.status == 200, "login: \(r.status)")
        return try sessionToken(r)
    }

    func get(_ path: String, token: String?) throws -> HTTPReply {
        try RawHTTP.request(port, "GET", path, headers: token.map { [bearer($0)] } ?? [])
    }

    func post(_ path: String, token: String?, body: String = "{}", headers: [String] = [WebRig.json]) throws -> HTTPReply {
        try RawHTTP.request(port, "POST", path, headers: headers + (token.map { [bearer($0)] } ?? []),
                            body: body)
    }

    func advance(_ t: TimeInterval) { queue.sync { now = now.addingTimeInterval(t) } }
}

/// The header that signs a request in.
func bearer(_ token: String) -> String { "Authorization: Bearer \(token)" }

/// The token in a sign-in reply.
func sessionToken(_ r: HTTPReply) throws -> String {
    try #require(jsonObject(r.body)["token"] as? String, "no token in the sign-in reply")
}

func jsonObject(_ d: Data) -> [String: Any] {
    (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:]
}

@Suite("Web API: login, logout, status", .serialized)
struct WebLoginTests {
    @Test func correctPasswordGivesASessionAndStatus() throws {
        let rig = try WebRig()
        let r = try rig.login()
        #expect(r.status == 200)
        #expect(r.headers["content-type"] == "application/json")
        #expect(r.headers["cache-control"] == "no-store")
        #expect(Set(jsonObject(r.body).keys) == ["token"])
        let token = try sessionToken(r)

        let s = try rig.get("/api/status", token: token)
        #expect(s.status == 200)
        #expect(s.headers["content-type"] == "application/json")
        let obj = jsonObject(s.body)
        #expect(obj["at"] as? String == ISO8601DateFormatter().string(from: rig.now))
        // The same status report JSON as `golem status --json`.
        let report = try #require(rig.queue.sync { rig.controller.statusReport() })
        let status = try JSONSerialization.data(withJSONObject: obj["status"] as Any, options: [.sortedKeys])
        let expected = try JSONSerialization.data(
            withJSONObject: try JSONSerialization.jsonObject(with: try WireJSON.encoder().encode(report)), options: [.sortedKeys])
        #expect(status == expected)
    }

    @Test func wrongPasswordIs401WithNoToken() throws {
        let rig = try WebRig()
        let r = try rig.login("not the right one")
        #expect(r.status == 401)
        #expect(r.body.isEmpty)
    }

    /// A browser would send a cookie to every other port of this Mac.
    @Test func noReplySetsACookie() throws {
        let rig = try WebRig()
        let signedIn = try rig.login()
        let token = try sessionToken(signedIn)
        let replies: [(String, HTTPReply)] = [
            ("page", try rig.get("/", token: nil)),
            ("sign-in", signedIn),
            ("wrong password", try rig.login("not the right one")),
            ("no session", try rig.get("/api/status", token: nil)),
            ("status", try rig.get("/api/status", token: token)),
            ("command", try rig.post("/api/command", token: token, body: #"{"type":"command","command":"set_threshold","percent":30}"#)),
            ("sign-out", try rig.post("/api/logout", token: token)),
            ("ended session", try rig.get("/api/status", token: token)),
        ]
        for (name, r) in replies { #expect(r.headers["set-cookie"] == nil, "\(name)") }
    }

    /// For any live token and API route, only the Authorization header signs the request in.
    @Test func aLiveTokenAnywhereElseIs401() async throws {
        let rig = try WebRig()
        let routes = [("GET", "/api/status"), ("GET", "/api/processes"), ("GET", "/api/ports"), ("POST", "/api/command"),
                      ("POST", "/api/heartbeat"), ("POST", "/api/heartbeat/test"), ("POST", "/api/logout")]
        for _ in 0..<20 {
            let token = rig.session()
            let command = #"{"type":"command","command":"set_mode","on":true,"token":"\#(token)"}"#
            for (method, path) in routes {
                let elsewhere: [(target: String, header: (String, String)?, body: String)] = [
                    (path, ("cookie", "hm_session=\(token)"), "{}"),
                    (path, ("cookie", "golem_session=\(token)"), "{}"),
                    (path, ("cookie", "Authorization=Bearer \(token)"), "{}"),
                    ("\(path)?token=\(token)", nil, "{}"),
                    ("\(path)?access_token=\(token)&authorization=Bearer%20\(token)", nil, "{}"),
                    (path, nil, command),
                    (path, ("authorization", token), "{}"),
                    (path, ("authorization", "Basic \(token)"), "{}"),
                    (path, ("x-authorization", "Bearer \(token)"), "{}"),
                ]
                for e in elsewhere {
                    var req = rig.request(method, e.target, token: nil, body: e.body)
                    if let (name, value) = e.header { req.headers.append(HTTPHeader(name: name, value: value)) }
                    #expect(await rig.route(req).status == 401, "\(method) \(e.target) \(e.header?.0 ?? "body")")
                }
            }
            // Still live: none of the requests above ended it.
            #expect(await rig.route("GET", "/api/status", token: token).status == 200)
        }
        #expect(rig.queue.sync { rig.controller.state.headlessMode } == false)
    }

    @Test func malformedLoginBodyIs400() throws {
        let rig = try WebRig()
        #expect(try rig.post("/api/login", token: nil, body: #"{"pass":1}"#).status == 400)
        #expect(try rig.post("/api/login", token: nil, body: "nope").status == 400)
    }

    @Test func fiveWrongPasswordsLockTheDeviceForFiveMinutes() throws {
        let rig = try WebRig()
        for _ in 0..<5 { #expect(try rig.login("wrong password!!").status == 401) }
        let locked = try rig.login()   // even the right password is refused while locked
        #expect(locked.status == 429)
        let retry = jsonObject(locked.body)["retry_at"] as? String
        #expect(retry == ISO8601DateFormatter().string(from: rig.now.addingTimeInterval(300)))
        rig.advance(299)
        #expect(try rig.login().status == 429)
        rig.advance(1)
        #expect(try rig.login().status == 200)
    }

    @Test func successResetsTheCount() throws {
        let rig = try WebRig()
        for _ in 0..<4 { _ = try rig.login("wrong password!!") }
        #expect(try rig.login().status == 200)
        for _ in 0..<4 { #expect(try rig.login("wrong password!!").status == 401) }
        #expect(try rig.login().status == 200)
    }

    @Test func secondLoginWhileOneIsInFlightGets429Now() throws {
        let rig = try WebRig()
        let gate = DispatchSemaphore(value: 0)
        let entered = DispatchSemaphore(value: 0)
        rig.queue.sync {
            rig.web.verify = { p, r in
                entered.signal()
                gate.wait()
                return OwnerPassword.verify(p, r)
            }
        }
        let first = DispatchQueue.global()
        let firstDone = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var firstStatus = 0
        first.async {
            firstStatus = (try? rig.login().status) ?? -1
            firstDone.signal()
        }
        #expect(entered.wait(timeout: .now() + 5) == .success)
        let second = try rig.login()
        #expect(second.status == 429)
        #expect(jsonObject(second.body)["retry_at"] as? String == ISO8601DateFormatter().string(from: rig.now))
        gate.signal()
        #expect(firstDone.wait(timeout: .now() + 5) == .success)
        #expect(firstStatus == 200)
        rig.queue.sync { rig.web.verify = { OwnerPassword.verify($0, $1) } }
        #expect(try rig.login().status == 200)
    }

    @Test func logoutEndsTheSession() throws {
        let rig = try WebRig()
        let token = try rig.signIn()
        let r = try rig.post("/api/logout", token: token)
        #expect(r.status == 204)
        #expect(try rig.get("/api/status", token: token).status == 401)
        // Another session is untouched.
        let other = try rig.signIn()
        #expect(try rig.get("/api/status", token: other).status == 200)
    }

    @Test func sessionExpiresAfterSevenIdleDays() throws {
        let rig = try WebRig()
        let token = try rig.signIn()
        rig.advance(WebSessions.idleLimit - 1)
        #expect(try rig.get("/api/status", token: token).status == 200)   // activity moves the clock on
        rig.advance(WebSessions.idleLimit - 1)
        #expect(try rig.get("/api/status", token: token).status == 200)
        rig.advance(WebSessions.idleLimit)
        #expect(try rig.get("/api/status", token: token).status == 401)
    }

    @Test func passwordChangeEndsSessionsAndOldPasswordFails() throws {
        let rig = try WebRig()
        let token = try rig.signIn()
        let next = OwnerPassword.hash("another long password", salt: OwnerPassword.newSalt(), rounds: 1_000)
        try rig.queue.sync { try rig.web.passwordChanged(next) }
        #expect(try rig.get("/api/status", token: token).status == 401)
        #expect(try rig.login().status == 401)
        #expect(try rig.login("another long password").status == 200)
    }

    @Test func passwordChangeOverTheSocketEndsWebSessions() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("web-\(UUID().uuidString)")
        let sock = "/tmp/golem-\(UUID().uuidString.prefix(8)).sock"
        let store = StateStore(directory: dir)
        try store.saveOwner(uid: getuid())
        try store.savePassword(OwnerPassword.hash(WebRig.password, salt: OwnerPassword.newSalt(), rounds: 1_000))
        let q = DispatchQueue(label: "test.web.daemon")
        let d = Daemon(store: StateStore(directory: dir), power: FakePowerControl(), source: FakePowerSource(),
                       wake: FakeWake(), socketPath: sock, queue: q, webPort: 0,
                       tailscale: FakeTailscale(), filter: FakePacketFilter(), log: { _ in })
        try q.sync { try d.start() }
        defer { q.sync { d.stop() } }
        q.sync { d.controller.passwordRounds = 1_000 }
        let port = try #require(q.sync { d.web.boundPort })

        let body = String(decoding: try JSONEncoder().encode(["password": WebRig.password]), as: UTF8.self)
        let login = try RawHTTP.request(port, "POST", "/api/login", headers: [WebRig.json], body: body)
        #expect(login.status == 200)
        let auth = bearer(try sessionToken(login))
        #expect(try RawHTTP.request(port, "GET", "/api/status", headers: [auth]).status == 200)

        guard case .webConsole = try IPCClient(path: sock).send(.setPassword("another long password")) else {
            Issue.record("set_password failed"); return
        }
        #expect(try RawHTTP.request(port, "GET", "/api/status", headers: [auth]).status == 401)
    }

    @Test func wrongMethodIs405() throws {
        let rig = try WebRig()
        let token = try rig.signIn()
        #expect(try rig.get("/api/login", token: nil).status == 405)
        #expect(try rig.post("/api/status", token: token).status == 405)
        #expect(try rig.get("/api/logout", token: token).status == 405)
    }
}

@Suite("Web API: CSRF and caching", .serialized)
struct WebCSRFTests {
    @Test func postNeedsJSONContentType() throws {
        let rig = try WebRig()
        let token = try rig.signIn()
        for ct in ["Content-Type: text/plain", "Content-Type: application/x-www-form-urlencoded",
                   "Content-Type: multipart/form-data; boundary=x"] {
            let r = try rig.post("/api/logout", token: token, headers: [ct])
            #expect(r.status == 403, "\(ct)")
        }
        #expect(try rig.post("/api/logout", token: token, headers: []).status == 403)
        // Still signed in: the refused logout never ran.
        #expect(try rig.get("/api/status", token: token).status == 200)
        #expect(try rig.post("/api/logout", token: token, headers: ["Content-Type: application/json; charset=utf-8"]).status == 204)
    }

    @Test func mismatchedOriginIs403() throws {
        let rig = try WebRig()
        let token = try rig.signIn()
        for origin in ["http://evil.example", "http://127.0.0.1:1", "http://localhost:\(rig.port)", "null"] {
            let r = try rig.post("/api/logout", token: token, headers: [WebRig.json, "Origin: \(origin)"])
            #expect(r.status == 403, "\(origin)")
        }
        #expect(try rig.get("/api/status", token: token).status == 200)
    }

    @Test func matchingOrMissingOriginIsAllowed() throws {
        let rig = try WebRig()
        let a = try rig.signIn()
        #expect(try rig.post("/api/logout", token: a, headers: [WebRig.json, "Origin: http://127.0.0.1:\(rig.port)"]).status == 204)
        let b = try rig.signIn()
        #expect(try rig.post("/api/logout", token: b, headers: [WebRig.json]).status == 204)
    }

    @Test func originHostComparisonIsByHostAndPort() {
        #expect(WebServer.originHostPort("http://Studio-Mac.local:8420") == "studio-mac.local:8420")
        #expect(WebServer.hostHeaderHostPort("studio-mac.local:8420") == "studio-mac.local:8420")
        #expect(WebServer.originHostPort("http://mac.local") == WebServer.hostHeaderHostPort("mac.local"))
        #expect(WebServer.originHostPort("http://[::1]:8420") == WebServer.hostHeaderHostPort("[::1]:8420"))
        #expect(WebServer.originHostPort("null") == nil)
    }

    @Test func forgedLoginIsRefusedBeforeTheThrottle() throws {
        let rig = try WebRig()
        let body = #"{"password":"wrong password!!"}"#
        for _ in 0..<6 {
            let r = try rig.post("/api/login", token: nil, body: body, headers: [WebRig.json, "Origin: http://evil.example"])
            #expect(r.status == 403)
        }
        #expect(try rig.post("/api/login", token: nil, body: body, headers: ["Content-Type: text/plain"]).status == 403)
        // None of those counted as a failure.
        #expect(try rig.login().status == 200)
    }

    // Check order: size (431/413/411) → session (401) → CSRF (403) → decode (400).
    @Test func checkOrder() throws {
        let rig = try WebRig()
        let token = try rig.signIn()
        // No session beats a bad Content-Type and a bad Origin.
        #expect(try rig.post("/api/logout", token: nil, body: "nope", headers: ["Content-Type: text/plain", "Origin: http://evil"]).status == 401)
        // Session ok: CSRF beats a body that would not decode.
        #expect(try rig.post("/api/command", token: token, body: "nope", headers: ["Content-Type: text/plain"]).status == 403)
        // Size beats everything.
        let big = "POST /api/logout HTTP/1.1\r\nHost: x\r\n\(bearer(token))\r\nContent-Type: text/plain\r\nContent-Length: 5000\r\n\r\n"
        #expect(RawHTTP.parse(try RawHTTP.exchange(rig.port, big))?.status == 413)
        // Login: CSRF beats decode.
        #expect(try rig.post("/api/login", token: nil, body: "nope", headers: ["Content-Type: text/plain"]).status == 403)
        #expect(try rig.post("/api/login", token: nil, body: "nope").status == 400)
    }

    @Test func everyAPIResponseIsNoStore() throws {
        let rig = try WebRig()
        let token = try rig.signIn()
        let replies: [HTTPReply] = [
            try rig.login("wrong password!!"),
            try rig.get("/api/status", token: nil),
            try rig.get("/api/status", token: token),
            try rig.post("/api/logout", token: token, headers: ["Content-Type: text/plain"]),
            try rig.get("/api/nothing", token: token),
            try rig.get("/api/login", token: nil),
            try rig.post("/api/login", token: nil, body: "nope"),
            try rig.post("/api/logout", token: token),
        ]
        for r in replies { #expect(r.headers["cache-control"] == "no-store", "status \(r.status)") }
        #expect(RawHTTP.parse(try RawHTTP.exchange(rig.port, "POST /api/login HTTP/1.1\r\nHost: x\r\n\r\n"))?.headers["cache-control"] == "no-store")
    }

    /// Without a valid session, no body of any kind reaches the Controller.
    @Test func withoutASessionNothingReachesTheController() throws {
        let rig = try WebRig()
        let bodies = [
            #"{"type":"command","command":"set_mode","on":true,"confirm":true}"#,
            #"{"type":"command","command":"set_threshold","percent":30}"#,
            #"{"type":"command","command":"set_protection","protection":"mic","enabled":false}"#,
            #"{"type":"set_password","password":"attacker password"}"#,
            #"{"type":"snapshot","protection":"display","snapshot":null}"#,
            #"{"type":"subscribe"}"#, "{}", "", "garbage",
        ]
        var unknown = WebSessions()
        let tokens: [String?] = [nil, "AAAA", unknown.create(generation: "x", now: rig.now, token: WebSessions.newToken())]
        let before = rig.queue.sync { rig.controller.state }
        for body in bodies {
            for token in tokens {
                for path in ["/api/command", "/api/status", "/api/logout", "/api/x", "/api/heartbeat", "/api/heartbeat/test"] {
                    #expect(try rig.post(path, token: token, body: body).status == 401)
                }
            }
        }
        #expect(rig.queue.sync { rig.controller.state } == before)
        #expect(rig.store.saves == 0 && rig.store.passwordSaves == 0)
    }
}

@Suite("Web API: commands", .serialized)
struct WebCommandTests {
    private func command(_ rig: WebRig, _ token: String, _ body: String) throws -> (Int, [String: Any]) {
        let r = try rig.post("/api/command", token: token, body: body)
        return (r.status, jsonObject(r.body))
    }

    private func status(_ obj: [String: Any]) -> [String: Any] { obj["status"] as? [String: Any] ?? [:] }

    @Test func setModeOnAndOff() throws {
        let rig = try WebRig()
        let token = try rig.signIn()
        let (code, obj) = try command(rig, token, #"{"type":"command","command":"set_mode","on":true,"confirm":false}"#)
        #expect(code == 200)
        #expect(status(obj)["headless_mode"] as? Bool == true)
        #expect(obj["at"] is String)
        #expect(rig.queue.sync { rig.controller.state.headlessMode })
        #expect(rig.power.sleepDisabledValue)
        // Lid open: no warning owed.
        let (off, offObj) = try command(rig, token, #"{"type":"command","command":"set_mode","on":false}"#)
        #expect(off == 200)
        #expect(status(offObj)["headless_mode"] as? Bool == false)
    }

    @Test func setProtection() throws {
        let rig = try WebRig()
        let token = try rig.signIn()
        let (code, obj) = try command(rig, token, #"{"type":"command","command":"set_protection","protection":"mic","enabled":false}"#)
        #expect(code == 200)
        #expect(rig.queue.sync { rig.controller.state.protections[.mic] } == false)
        let prots = status(obj)["protections"] as? [String: Any]
        #expect((prots?["mic"] as? [String: Any])?["enabled"] as? Bool == false)
    }

    @Test func setThreshold() throws {
        let rig = try WebRig()
        let token = try rig.signIn()
        let (code, obj) = try command(rig, token, #"{"type":"command","command":"set_threshold","percent":25}"#)
        #expect(code == 200)
        #expect(status(obj)["low_battery_threshold"] as? Int == 25)
        #expect(rig.queue.sync { rig.controller.state.lowBatteryThreshold } == 25)
    }

    @Test func outOfRangeThresholdIs422WithUnchangedState() throws {
        let rig = try WebRig()
        let token = try rig.signIn()
        let before = rig.queue.sync { rig.controller.state.lowBatteryThreshold }
        let (code, obj) = try command(rig, token, #"{"type":"command","command":"set_threshold","percent":51}"#)
        #expect(code == 422)
        #expect((obj["error"] as? String)?.contains("between 5 and 50") == true)
        #expect(status(obj)["low_battery_threshold"] as? Int == before)
        #expect(obj["at"] is String)
    }

    @Test func systemFailureIs422WithReasonAndUnchangedState() throws {
        let rig = try WebRig()
        let token = try rig.signIn()
        rig.queue.sync { rig.power.failSetSleepDisabled = CocoaError(.fileWriteNoPermission) }
        let (code, obj) = try command(rig, token, #"{"type":"command","command":"set_mode","on":true}"#)
        #expect(code == 422)
        #expect((obj["error"] as? String)?.hasPrefix("The Mac could not make the change:") == true)
        #expect(status(obj)["headless_mode"] as? Bool == false)
        #expect(rig.queue.sync { rig.controller.state.headlessMode } == false)
    }

    @Test func turningOffWithTheLidClosedNeedsConfirmation() throws {
        let rig = try WebRig()
        let token = try rig.signIn()
        rig.queue.sync { rig.power.lid = .closed }
        #expect(try command(rig, token, #"{"type":"command","command":"set_mode","on":true}"#).0 == 200)

        let off = #"{"type":"command","command":"set_mode","on":false,"confirm":false}"#
        let (code, obj) = try command(rig, token, off)
        #expect(code == 409)
        #expect(obj["warning"] as? String == sleepWarning)
        #expect(status(obj)["headless_mode"] as? Bool == true)
        #expect(rig.queue.sync { rig.controller.state.headlessMode })

        let (confirmed, cObj) = try command(rig, token, off.replacingOccurrences(of: #""confirm":false"#, with: #""confirm":true"#))
        #expect(confirmed == 200)
        #expect(status(cObj)["headless_mode"] as? Bool == false)
        #expect(rig.queue.sync { rig.controller.state.headlessMode } == false)
    }

    @Test(arguments: [
        "not json", "", "{", #"{"type":"command","command":"reboot"}"#, #"{"type":"command","command":"set_mode"}"#,
        #"{"type":"command","command":"set_threshold","percent":"ten"}"#,
    ])
    func malformedBodiesAre400(body: String) throws {
        let rig = try WebRig()
        let token = try rig.signIn()
        let before = rig.queue.sync { rig.controller.state }
        let r = try rig.post("/api/command", token: token, body: body)
        #expect(r.status == 400)
        #expect(jsonObject(r.body)["error"] is String)
        #expect(rig.queue.sync { rig.controller.state } == before)
    }

    /// With a valid session, only `.command` reaches the Controller.
    @Test(arguments: [
        #"{"type":"status"}"#, #"{"type":"subscribe"}"#, #"{"type":"readiness"}"#,
        #"{"type":"set_password","password":"attacker password"}"#,
        #"{"type":"snapshot","protection":"display","snapshot":{"kind":"display","brightness":0}}"#,
        #"{"type":"agent_state","states":{}}"#, #"{"type":"agent_hello","agent":{"uid":0,"input_monitoring_granted":true}}"#,
    ])
    func nonCommandRequestsAre400(body: String) throws {
        let rig = try WebRig()
        let token = try rig.signIn()
        let before = rig.queue.sync { rig.controller.state }
        let r = try rig.post("/api/command", token: token, body: body)
        #expect(r.status == 400)
        #expect(rig.queue.sync { rig.controller.state } == before)
        #expect(rig.queue.sync { rig.controller.agentInfo } == nil)
        #expect(rig.store.saves == 0 && rig.store.passwordSaves == 0)
    }
}

/// `set_remote_access` over `/api/command`, in the serialized command suite.
extension WebCommandTests {
    /// Wires a reconcile service with fakes into the rig's Controller.
    private func wireRemote(_ rig: WebRig, _ ts: FakeTailscale = FakeTailscale(), on: Bool = false) -> FakeTailscale {
        let remote = RemoteAccessService(tailscale: ts, filter: FakePacketFilter(), webPort: 8420,
                                         queue: DispatchQueue(label: "test.web.remote"))
        let c = rig.controller, q = rig.queue
        remote.onStatus = { s in q.async { c.remoteStatus = s } }
        q.sync {
            c.remote = remote
            c.webConsoleEnabled = { true }
            c.state.remoteAccess = on
        }
        return ts
    }

    private func remote(_ obj: [String: Any]) -> [String: Any] { status(obj)["remote_access"] as? [String: Any] ?? [:] }

    @Test func remoteAccessOnRepliesWithTheAddresses() throws {
        let rig = try WebRig()
        let token = try rig.signIn()
        let ts = wireRemote(rig)
        let (code, obj) = try command(rig, token, #"{"type":"command","command":"set_remote_access","on":true}"#)
        #expect(code == 200)
        #expect(remote(obj)["on"] as? Bool == true)
        #expect(remote(obj)["web_console_url"] as? String == "https://mac.example.ts.net/")
        #expect(remote(obj)["ssh_host"] as? String == "mac.example.ts.net")
        #expect(ts.state.serve == .ours)
        #expect(rig.queue.sync { rig.controller.state.remoteAccess })
    }

    @Test func remoteAccessBlockedIs422WithMissingItems() throws {
        let rig = try WebRig()
        let token = try rig.signIn()
        _ = wireRemote(rig, FakeTailscale(TailscaleFacts(installed: true, backend: .needsLogin, dnsName: nil, serve: .absent)))
        let (code, obj) = try command(rig, token, #"{"type":"command","command":"set_remote_access","on":true}"#)
        #expect(code == 422)
        #expect(obj["error"] as? String == "Remote access stays off until Tailscale is ready.")
        let missing = obj["missing"] as? [[String: Any]] ?? []
        #expect(missing.map { $0["item"] as? String } == ["not_signed_in", "not_connected"])
        #expect(missing.map { $0["next_step"] as? String } == [RemoteGap.notSignedIn.nextStep, RemoteGap.notConnected.nextStep])
        #expect(remote(obj)["on"] as? Bool == false)
        #expect(rig.queue.sync { rig.controller.state.remoteAccess } == false)
    }

    @Test func remoteAccessOffNeeds409ConfirmationThenTurnsOff() throws {
        let rig = try WebRig()
        let token = try rig.signIn()
        let ts = wireRemote(rig, FakeTailscale(TailscaleFacts(installed: true, backend: .running,
                                                              dnsName: "mac.example.ts.net", serve: .ours)), on: true)
        let off = #"{"type":"command","command":"set_remote_access","on":false,"confirm":false}"#
        let (code, obj) = try command(rig, token, off)
        #expect(code == 409)
        #expect(obj["warning"] as? String == Controller.remoteOffWarning)
        #expect(obj["missing"] == nil)
        #expect(rig.queue.sync { rig.controller.state.remoteAccess })

        let (ok, okObj) = try command(rig, token, off.replacingOccurrences(of: #""confirm":false"#, with: #""confirm":true"#))
        #expect(ok == 200)
        #expect(remote(okObj)["on"] as? Bool == false)
        #expect(remote(okObj)["web_console_url"] is NSNull)
        #expect(rig.queue.sync { rig.controller.state.remoteAccess } == false)
        _ = rig.queue.sync { rig.controller.remote!.queue }.sync {}
        #expect(ts.state.serve == .absent)
    }

    /// The page's remote access row: the switch, its note and its 422 list.
    @Test func servedPageHasTheRemoteAccessRow() throws {
        let rig = try WebRig()
        let html = String(decoding: try RawHTTP.request(rig.port, "GET", "/").body, as: UTF8.self)
        #expect(html.contains(#"id="remote-switch" type="checkbox" role="switch""#))
        #expect(html.contains(#"id="remote-note""#))
        #expect(html.contains(#"id="remote-error""#))
        #expect(html.contains(#"command: "set_remote_access""#))
        #expect(html.contains("reply && reply.missing"))
        // A Controls tile after the headless mode tile, not in the status band.
        let band = try #require(html.range(of: "</header>"))
        let controls = try #require(html.range(of: #"id="controls-title""#))
        let mode = try #require(html.range(of: #"id="mode-switch""#))
        let remote = try #require(html.range(of: #"id="remote-switch""#))
        #expect(band.upperBound < controls.lowerBound && controls.upperBound < mode.lowerBound
                && mode.upperBound < remote.lowerBound)
    }

    /// The 409 dialog takes its title from the command; the lid wording stays for `set_mode`.
    @Test func confirmDialogWordingFollowsTheCommand() throws {
        let rig = try WebRig()
        let html = String(decoding: try RawHTTP.request(rig.port, "GET", "/").body, as: UTF8.self)
        #expect(html.contains(#"set_remote_access: { title: "Turn off remote access?""#))
        #expect(html.contains(#"set_mode: { title: "Turn off Headless Mode?""#))
        #expect(html.contains("ask(body.command, reply.warning)"))
        #expect(html.contains("$(\"confirm-text\").textContent = warning || words.text"))
        #expect(html.contains("sendOnce(group, { ...body, confirm: true }, errorId)"))
    }

    @Test func otherCommandsBodiesHaveNoMissingKey() throws {
        let rig = try WebRig()
        let token = try rig.signIn()
        let (code, obj) = try command(rig, token, #"{"type":"command","command":"set_threshold","percent":99}"#)
        #expect(code == 422)
        #expect(obj["missing"] == nil)
        #expect(try rig.get("/api/command", token: token).status == 405)
    }
}

// Nested in the serialized commands suite rather than a suite of its own: one more Web suite running in
// parallel stalls the blocking RawHTTP reads past their 5 s timeout in a full `swift test` run.
extension WebCommandTests {
@Suite("Web API: heartbeat")
struct WebHeartbeatTests {
    /// User info, path and query must never come back from the page's API.
    static let secretURL = "https://user:pw@hc-ping.com/0f3c-secret-uuid?token=abc"
    static let secrets = ["user", "pw@", "0f3c-secret-uuid", "token=abc", "secret"]

    private func expectNoSecrets(_ d: Data, _ where_: String) {
        let text = String(decoding: d, as: UTF8.self)
        for s in Self.secrets { #expect(!text.contains(s), "\(where_) leaks \(s): \(text)") }
    }

    private func setURL(_ rig: WebRig, _ token: String, _ url: String?) throws -> HTTPReply {
        let body = url.map { #"{"url":"\#($0)"}"# } ?? #"{"url":null}"#
        return try rig.post("/api/heartbeat", token: token, body: body)
    }

    private func heartbeat(_ r: HTTPReply) -> [String: Any] {
        (jsonObject(r.body)["status"] as? [String: Any])?["heartbeat"] as? [String: Any] ?? [:]
    }

    @Test func setReturnsTheMaskedHostOnly() throws {
        let rig = try WebRig(heartbeat: FakeHeartbeatClient())
        let token = try rig.signIn()
        let r = try setURL(rig, token, Self.secretURL)
        #expect(r.status == 200)
        #expect(heartbeat(r)["on"] as? Bool == true)
        #expect(heartbeat(r)["host"] as? String == "hc-ping.com")
        expectNoSecrets(r.body, "set reply")
        #expect(rig.queue.sync { rig.controller.heartbeatURL } == Self.secretURL)
        #expect(rig.store.heartbeat == Self.secretURL)
        let s = try rig.get("/api/status", token: token)
        #expect(s.status == 200)
        expectNoSecrets(s.body, "/api/status")
    }

    @Test func clearTurnsHeartbeatOff() throws {
        let rig = try WebRig(heartbeat: FakeHeartbeatClient())
        let token = try rig.signIn()
        #expect(try setURL(rig, token, Self.secretURL).status == 200)
        let r = try setURL(rig, token, nil)
        #expect(r.status == 200)
        #expect(heartbeat(r)["on"] as? Bool == false)
        #expect(rig.store.heartbeat == nil)
    }

    @Test(arguments: [
        ("ftp://hc-ping.com/0f3c-secret-uuid?token=abc", "Heartbeat URL must start with http:// or https://."),
        ("https:///0f3c-secret-uuid?token=abc", "Heartbeat URL must include a host name."),
    ])
    func refusalIs422WithTheFixedText(_ url: String, _ text: String) throws {
        let rig = try WebRig(heartbeat: FakeHeartbeatClient())
        let token = try rig.signIn()
        let r = try setURL(rig, token, url)
        #expect(r.status == 422)
        #expect(jsonObject(r.body)["error"] as? String == text)
        #expect(heartbeat(r)["on"] as? Bool == false)
        expectNoSecrets(r.body, "refusal")
        #expect(rig.store.heartbeatSaves == 0)
    }

    @Test func saveFailureIs422AndKeepsTheOldSetting() throws {
        let rig = try WebRig(heartbeat: FakeHeartbeatClient())
        let token = try rig.signIn()
        rig.store.failSaveHeartbeat = NSError(domain: "disk", code: 28)
        let r = try setURL(rig, token, Self.secretURL)
        #expect(r.status == 422)
        #expect((jsonObject(r.body)["error"] as? String)?.contains("could not save the heartbeat setting") == true)
        #expect(heartbeat(r)["on"] as? Bool == false)
        expectNoSecrets(r.body, "save failure")
    }

    @Test func badBodiesAndMethods() throws {
        let rig = try WebRig(heartbeat: FakeHeartbeatClient())
        let token = try rig.signIn()
        for body in ["{}", #"{"url":3}"#, "nope", ""] {
            #expect(try rig.post("/api/heartbeat", token: token, body: body).status == 400)
        }
        #expect(try rig.get("/api/heartbeat", token: token).status == 405)
        #expect(try rig.get("/api/heartbeat/test", token: token).status == 405)
    }

    /// `heartbeat_settings` carries the full URL and is for the CLI only: no web route reaches it.
    @Test func heartbeatSettingsIsNotReachable() throws {
        let rig = try WebRig(heartbeat: FakeHeartbeatClient())
        let token = try rig.signIn()
        #expect(try setURL(rig, token, Self.secretURL).status == 200)
        for body in [#"{"type":"heartbeat_settings"}"#, #"{"type":"test_heartbeat"}"#,
                     #"{"type":"set_heartbeat_url","url":null}"#] {
            let r = try rig.post("/api/command", token: token, body: body)
            #expect(r.status == 400)
            expectNoSecrets(r.body, "/api/command")
        }
        #expect(try rig.get("/api/heartbeat_settings", token: token).status == 404)
        #expect(try rig.post("/api/heartbeat/settings", token: token).status == 404)
        #expect(rig.store.heartbeat == Self.secretURL)
    }

    /// The page's heartbeat row: in the settings view after Battery and before Session, an
    /// empty URL field, Add, Remove and Send test in one control group, and no way to ask for the full URL.
    @Test func servedPageHasTheHeartbeatRow() throws {
        let rig = try WebRig()
        let html = String(decoding: try RawHTTP.request(rig.port, "GET", "/").body, as: UTF8.self)
        let settings = try #require(html.range(of: #"id="settings-view""#))
        let battery = try #require(html.range(of: #"id="sleep-title""#))
        let row = try #require(html.range(of: #"id="heartbeat-form""#))
        let session = try #require(html.range(of: #"id="session-title""#))
        #expect(settings.upperBound < battery.lowerBound && battery.upperBound < row.lowerBound
                && row.upperBound < session.lowerBound)
        #expect(html.contains(#"id="heartbeat-state">Off</p>"#))
        let field = try #require(html.range(of: #"<input class="field" id="heartbeat-url"[^>]*>"#, options: .regularExpression))
        #expect(!html[field].contains("value="))
        for id in ["heartbeat-url", "heartbeat-save", "heartbeat-test", "heartbeat-clear"] {
            let tag = try #require(html.range(of: #"id="\#(id)"[^>]*>"#, options: .regularExpression), "\(id)")
            #expect(html[tag].contains(#"data-control="heartbeat""#), "\(id)")
        }
        #expect(html.contains(#"sendHeartbeat("save", "/api/heartbeat", { url })"#))
        #expect(html.contains(#"sendHeartbeat("clear", "/api/heartbeat", { url: null })"#))
        #expect(html.contains(#"sendHeartbeat("test", "/api/heartbeat/test", {})"#))
        #expect(!html.contains("heartbeat_settings"))
    }

    @Test func testWhenOffIs422() throws {
        let rig = try WebRig(heartbeat: FakeHeartbeatClient())
        let token = try rig.signIn()
        let r = try rig.post("/api/heartbeat/test", token: token)
        #expect(r.status == 422)
        #expect(jsonObject(r.body)["error"] as? String == "Heartbeat is off.")
    }

    @Test(arguments: [
        (HeartbeatOutcome.success(200), "success", 200),
        (.httpStatus(404), "http_status", 404),
        (.redirectRefused(302), "redirect_refused", 302),
        (.timedOut, "timed_out", nil),
        (.failed("connection refused"), "failed", nil),
    ] as [(HeartbeatOutcome, String, Int?)])
    func testRepliesWithTheResult(_ outcome: HeartbeatOutcome, _ type: String, _ status: Int?) throws {
        let client = FakeHeartbeatClient()
        let rig = try WebRig(heartbeat: client)
        let token = try rig.signIn()
        #expect(try setURL(rig, token, Self.secretURL).status == 200)
        client.autoReply = outcome
        let r = try rig.post("/api/heartbeat/test", token: token)
        #expect(r.status == 200)
        let obj = jsonObject(r.body)
        #expect(obj["type"] as? String == type)
        #expect(obj["status"] as? Int == status)
        expectNoSecrets(r.body, "test reply")
    }

    @Test func testAbandonedByAClearIs200Abandoned() throws {
        let client = FakeHeartbeatClient()
        let rig = try WebRig(heartbeat: client)
        let token = try rig.signIn()
        #expect(try setURL(rig, token, Self.secretURL).status == 200)
        let controller = rig.controller, queue = rig.queue
        client.onSend = { count in
            guard count == 2 else { return }
            queue.async { _ = controller.handleHeartbeatURL(nil, peer: .root) }
        }
        let r = try rig.post("/api/heartbeat/test", token: token)
        #expect(r.status == 200)
        #expect(jsonObject(r.body)["type"] as? String == "abandoned")
    }

    /// The send runs off the queue; a session that ended meanwhile gets 401, not the result.
    @Test func testRechecksTheSessionBeforeReplying() throws {
        let client = FakeHeartbeatClient()
        let rig = try WebRig(heartbeat: client)
        let token = try rig.signIn()
        #expect(try setURL(rig, token, Self.secretURL).status == 200)
        let web = rig.web, queue = rig.queue
        client.onSend = { count in
            guard count == 2 else { return }
            queue.async {
                web.sessions.end(token)
                client.sends[1].finish(.success(200))
            }
        }
        #expect(try rig.post("/api/heartbeat/test", token: token).status == 401)
    }
}
}
