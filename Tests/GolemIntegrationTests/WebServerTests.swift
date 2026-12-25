import Foundation
import Testing
import GolemCore
import GolemSystem
import Network
@testable import golemd

/// A raw HTTP exchange over a loopback TCP socket.
struct RawHTTP {
    /// Opens a connection to 127.0.0.1:`port`.
    static func connect(_ port: UInt16) throws -> Int32 {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        var tv = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        try #require(rc == 0, "connect: \(String(cString: strerror(errno)))")
        return fd
    }

    static func write(_ fd: Int32, _ bytes: Data) {
        bytes.withUnsafeBytes { buf in
            var off = 0
            while off < buf.count {
                let n = Darwin.write(fd, buf.baseAddress! + off, buf.count - off)
                if n <= 0 { return }
                off += n
            }
        }
    }

    /// Reads until EOF (or the 5 s receive timeout).
    static func readAll(_ fd: Int32) -> Data {
        var got = Data()
        var buf = [UInt8](repeating: 0, count: 65536)
        while true {
            let n = read(fd, &buf, buf.count)
            if n <= 0 { break }
            got.append(contentsOf: buf[0..<n])
        }
        return got
    }

    /// Sends `bytes` and returns everything the server answers before closing.
    static func exchange(_ port: UInt16, _ bytes: Data) throws -> Data {
        let fd = try connect(port)
        defer { close(fd) }
        write(fd, bytes)
        return readAll(fd)
    }

    static func exchange(_ port: UInt16, _ text: String) throws -> Data { try exchange(port, Data(text.utf8)) }

    /// The parsed reply: status, lower-cased header names, body.
    static func parse(_ d: Data) -> (status: Int, headers: [String: String], body: Data)? {
        guard let r = d.range(of: Data("\r\n\r\n".utf8)),
              let head = String(data: d[..<r.lowerBound], encoding: .utf8) else { return nil }
        var lines = head.components(separatedBy: "\r\n")
        let statusLine = lines.removeFirst().split(separator: " ")
        guard statusLine.count >= 2, let status = Int(statusLine[1]) else { return nil }
        var headers: [String: String] = [:]
        for l in lines {
            guard let c = l.firstIndex(of: ":") else { continue }
            headers[l[..<c].lowercased()] = l[l.index(after: c)...].trimmingCharacters(in: .whitespaces)
        }
        return (status, headers, Data(d[r.upperBound...]))
    }

    static func request(_ port: UInt16, _ method: String, _ path: String, headers: [String] = [],
                        body: String? = nil) throws -> (status: Int, headers: [String: String], body: Data) {
        var lines = ["\(method) \(path) HTTP/1.1", "Host: 127.0.0.1:\(port)"] + headers
        if let body { lines.append("Content-Length: \(Data(body.utf8).count)") }
        let text = lines.joined(separator: "\r\n") + "\r\n\r\n" + (body ?? "")
        let reply = try exchange(port, text)
        return try #require(parse(reply), "no HTTP reply: \(String(decoding: reply, as: UTF8.self))")
    }
}

/// A Controller and WebServer on a private queue, listening on an ephemeral port.
final class WebRig: @unchecked Sendable {
    let queue = DispatchQueue(label: "test.web")
    let store = FakeStore()
    let power = FakePowerControl()
    let controller: Controller
    let web: WebServer
    /// The lists' facts and the sampler's own clock (it runs off `queue`).
    let reader = FakeProcessReader()
    let catalog = FakeLaunchdCatalog()
    let activityClock = SharedClock()
    let sampler: ActivitySampler
    var now = Date(timeIntervalSince1970: 1_800_000_000)
    let record: PasswordRecord
    static let password = "correct horse battery"

    init(port: UInt16 = 0, readTimeout: TimeInterval = WebServer.readTimeout, maxConnections: Int = 32,
         start: Bool = true, heartbeat: FakeHeartbeatClient? = nil) throws {
        power.lid = .open
        record = OwnerPassword.hash(Self.password, salt: OwnerPassword.newSalt(), rounds: 1_000)
        store.password = record
        controller = Controller(store: store, power: power, source: FakePowerSource(.mains), agent: FakeAgent(),
                                queue: queue, log: { _ in })
        if let heartbeat {
            // Wired as in Daemon.start: a HeartbeatService on its own queue, successes hopped onto `queue`.
            let service = HeartbeatService(client: heartbeat, timer: FakeHeartbeatTimer(),
                                           queue: DispatchQueue(label: "test.web.heartbeat"), log: { _ in })
            let controller = controller, queue = queue
            service.onSuccess = { at, gen in queue.async { controller.heartbeatSucceeded(at: at, generation: gen) } }
            controller.heartbeat = service
            controller.onHeartbeatChanged = { url, gen in service.configure(url: url, generation: gen) }
        }
        var clock: (() -> Date)!
        sampler = ActivitySampler(reader: reader, catalog: catalog, clock: { [activityClock] in activityClock.now }, cores: 8)
        web = WebServer(controller: controller, sampler: sampler, queue: queue, clock: { clock() }, port: port,
                        readTimeout: readTimeout, maxConnections: maxConnections, log: { _ in })
        clock = { [weak self] in self?.now ?? Date(timeIntervalSince1970: 1_800_000_000) }
        // Higher priority so logins answer within the 5 s read limit while other tests keep the CPU busy.
        web.verifyQueue = .global(qos: .userInitiated)
        controller.hashQueue = .global(qos: .userInitiated)
        if start { try queue.sync { try web.start(record: record) } }
    }

    var port: UInt16 { queue.sync { web.boundPort ?? 0 } }

    /// A session created directly in the table, as `/api/login` would.
    func session() -> String {
        queue.sync { web.sessions.create(generation: web.record!.generation, now: now, token: WebSessions.newToken()) }
    }

    deinit { queue.sync { web.stop() } }
}

@Suite("Web listener and auth gate", .serialized)
struct WebServerTests {
    // MARK: No password, no listener

    private func daemon(password: PasswordRecord?, webPort: UInt16 = 0) throws
        -> (Daemon, DispatchQueue, String, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("web-\(UUID().uuidString)")
        let sock = "/tmp/golem-\(UUID().uuidString.prefix(8)).sock"
        let store = StateStore(directory: dir)
        try store.saveOwner(uid: getuid())
        if let password { try store.savePassword(password) }
        let queue = DispatchQueue(label: "test.web.daemon")
        let d = Daemon(store: StateStore(directory: dir), power: FakePowerControl(), source: FakePowerSource(),
                       wake: FakeWake(), socketPath: sock, queue: queue, webPort: webPort,
                       tailscale: FakeTailscale(), filter: FakePacketFilter(), log: { _ in })
        try queue.sync { try d.start() }
        return (d, queue, sock, dir)
    }

    @Test func noListenerWithoutAPassword() throws {
        let (d, q, _, _) = try daemon(password: nil)
        defer { q.sync { d.stop() } }
        #expect(q.sync { d.web.boundPort } == nil)
    }

    @Test func listenerStartsWhenAPasswordIsStored() throws {
        let r = OwnerPassword.hash(WebRig.password, salt: OwnerPassword.newSalt(), rounds: 1_000)
        let (d, q, _, _) = try daemon(password: r)
        defer { q.sync { d.stop() } }
        let port = try #require(q.sync { d.web.boundPort })
        #expect(try RawHTTP.request(port, "GET", "/").status == 200)
    }

    @Test func setPasswordStartsTheListener() throws {
        let (d, q, sock, _) = try daemon(password: nil)
        defer { q.sync { d.stop() } }
        q.sync { d.controller.passwordRounds = 1_000 }
        let reply = try IPCClient(path: sock).send(.setPassword(WebRig.password))
        guard case .webConsole(_, nil) = reply else { Issue.record("\(reply)"); return }
        let port = try #require(q.sync { d.web.boundPort })
        #expect(try RawHTTP.request(port, "GET", "/").status == 200)
    }

    @Test func bindFailureIsLoggedAndTheDaemonKeepsWorking() throws {
        let other = try WebRig()
        let taken = other.port
        let r = OwnerPassword.hash(WebRig.password, salt: OwnerPassword.newSalt(), rounds: 1_000)
        let (d, q, sock, _) = try daemon(password: r, webPort: taken)
        defer { q.sync { d.stop() } }
        #expect(q.sync { d.web.boundPort } == nil)
        guard case .ok = try IPCClient(path: sock).send(.status) else { Issue.record("socket not serving"); return }
        // set_password reports the listener failure but keeps the record.
        q.sync { d.controller.passwordRounds = 1_000 }
        let reply = try IPCClient(path: sock).send(.setPassword("another long password"))
        guard case .webConsole(_, let error?) = reply else { Issue.record("\(reply)"); return }
        #expect(error == "port \(taken) in use")
    }

    @Test func secondBindOnTheSamePortThrows() throws {
        let first = try WebRig()
        let second = try WebRig(port: first.port, start: false)
        #expect(throws: WebServerError.bind("port \(first.port) in use")) {
            try second.queue.sync { try second.web.start(record: second.record) }
        }
        #expect(throws: WebServerError.self) {
            try second.queue.sync { try second.web.passwordChanged(second.record) }
        }
        #expect(second.queue.sync { second.web.boundPort } == nil)
    }

    // MARK: Size limits

    @Test func headersOver8KBGet431() throws {
        let rig = try WebRig()
        var text = "GET / HTTP/1.1\r\nX-Pad: "
        text += String(repeating: "a", count: HTTPMessage.maxHeaderBytes - text.utf8.count)
        let reply = try #require(RawHTTP.parse(try RawHTTP.exchange(rig.port, text)))
        #expect(reply.status == 431)
        #expect(reply.headers["connection"] == "close")
    }

    @Test func bodyOver4KBGets413() throws {
        let rig = try WebRig()
        let text = "POST /api/login HTTP/1.1\r\nHost: x\r\nContent-Length: 5000\r\n\r\n"
        let reply = try #require(RawHTTP.parse(try RawHTTP.exchange(rig.port, text)))
        #expect(reply.status == 413)
        #expect(reply.headers["connection"] == "close")
    }

    @Test func chunkedBodyGets413() throws {
        let rig = try WebRig()
        let text = "POST /api/login HTTP/1.1\r\nHost: x\r\nTransfer-Encoding: chunked\r\n\r\n"
        #expect(RawHTTP.parse(try RawHTTP.exchange(rig.port, text))?.status == 413)
    }

    @Test func postWithoutLengthGets411() throws {
        let rig = try WebRig()
        let text = "POST /api/login HTTP/1.1\r\nHost: x\r\n\r\n"
        let reply = try #require(RawHTTP.parse(try RawHTTP.exchange(rig.port, text)))
        #expect(reply.status == 411)
        #expect(reply.headers["connection"] == "close")
    }

    @Test func malformedRequestLineGets400() throws {
        let rig = try WebRig()
        #expect(RawHTTP.parse(try RawHTTP.exchange(rig.port, "NONSENSE\r\n\r\n"))?.status == 400)
    }

    @Test func incompleteRequestTimesOutWithNoResponse() throws {
        let rig = try WebRig(readTimeout: 0.3)
        let fd = try RawHTTP.connect(rig.port)
        defer { close(fd) }
        RawHTTP.write(fd, Data("GET / HTTP/1.1\r\nHost: x\r\n".utf8))
        let started = Date()
        let got = RawHTTP.readAll(fd)
        #expect(got.isEmpty)
        #expect(Date().timeIntervalSince(started) < 3)
    }

    @Test func connectionsOverTheLimitAreClosed() throws {
        let rig = try WebRig(maxConnections: 2)
        let a = try RawHTTP.connect(rig.port), b = try RawHTTP.connect(rig.port)
        defer { close(a); close(b) }
        let deadline = Date().addingTimeInterval(3)
        while rig.queue.sync(execute: { rig.web.openConnections }) < 2, Date() < deadline { usleep(10_000) }
        #expect(rig.queue.sync { rig.web.openConnections } == 2)
        let c = try RawHTTP.connect(rig.port)
        defer { close(c) }
        RawHTTP.write(c, Data("GET / HTTP/1.1\r\nHost: x\r\n\r\n".utf8))
        #expect(RawHTTP.readAll(c).isEmpty)
        // A slot frees once a connection finishes.
        RawHTTP.write(a, Data("GET / HTTP/1.1\r\nHost: x\r\n\r\n".utf8))
        #expect(RawHTTP.parse(RawHTTP.readAll(a))?.status == 200)
    }

    // MARK: Auth gate

    @Test func pageIsPublicAndEmbedsNoStatus() throws {
        let rig = try WebRig()
        let r = try RawHTTP.request(rig.port, "GET", "/")
        #expect(r.status == 200)
        #expect(r.headers["content-type"]?.hasPrefix("text/html") == true)
        #expect(r.headers["connection"] == "close")
        let html = String(decoding: r.body, as: UTF8.self)
        // The page script reads `status.headless_mode`; what it must never carry is a serialized report.
        #expect(!html.contains("\"headless_mode\":"))
        #expect(!html.contains("\"schema_version\":"))
    }

    /// An app on another port must not show the signed-in console in a frame.
    @Test func pageRefusesToBeFramed() throws {
        let rig = try WebRig()
        #expect(try RawHTTP.request(rig.port, "GET", "/").headers["content-security-policy"] == "frame-ancestors 'none'")
    }

    /// An opened app gets no handle on the console.
    @Test func openLinksAreIsolated() throws {
        let rig = try WebRig()
        let html = String(decoding: try RawHTTP.request(rig.port, "GET", "/").body, as: UTF8.self)
        #expect(html.contains(#"open.target = "_blank";"#))
        #expect(html.contains(#"open.rel = "noopener noreferrer";"#))
        #expect(!html.contains("window.open("))
    }

    /// A phone saving the console to its home screen gets the Golem icon, without signing in.
    @Test func touchIconIsPublicAndLinkedFromThePage() throws {
        let rig = try WebRig()
        let r = try RawHTTP.request(rig.port, "GET", "/apple-touch-icon.png")
        #expect(r.status == 200)
        #expect(r.headers["content-type"] == "image/png")
        #expect(r.body.starts(with: [0x89, 0x50, 0x4E, 0x47]))
        let html = String(decoding: try RawHTTP.request(rig.port, "GET", "/").body, as: UTF8.self)
        #expect(html.contains(#"<link rel="apple-touch-icon" href="/apple-touch-icon.png">"#))
        #expect(try RawHTTP.request(rig.port, "POST", "/apple-touch-icon.png").status != 200)
    }

    /// `GET /` serves the embedded web console with its login form, poller and Sign out.
    @Test func pageIsTheEmbeddedWebConsole() throws {
        let rig = try WebRig()
        let html = String(decoding: try RawHTTP.request(rig.port, "GET", "/").body, as: UTF8.self)
        #expect(html.hasPrefix("<!doctype html>"))
        #expect(html.contains(#"name="viewport" content="width=device-width"#))
        #expect(html.contains(#"id="login-form""#))
        #expect(html.contains(#"type="password""#))
        #expect(html.contains(#"apiFetch("/api/status""#))
        #expect(html.contains("POLL_TIMEOUT_MS = 2500"))
        #expect(html.contains("POLL_GAP_MS = 2000"))
        #expect(html.contains(#"postJSON("/api/logout", {})"#))
        #expect(html.contains("Try again at"))
        // Controls: mode and protection switches, the 5–50 field, the 409 dialog.
        #expect(html.contains(#"id="mode-switch" type="checkbox" role="switch""#))
        for p in Protection.allCases {
            #expect(html.contains(#"id="prot-\#(p.rawValue)" type="checkbox" role="switch""#))
        }
        #expect(html.contains(#"min="5" max="50""#))
        #expect(html.contains(#"postJSON("/api/command", body)"#))
        #expect(html.contains("confirm: true"))
        #expect(html.contains(#"<dialog"#))
        // Stale banner: counts every second and disables every control until a poll succeeds.
        #expect(html.contains("Last updated <span id=\"stale-age\">"))
        #expect(html.contains("setInterval(tickStale, 1000)"))
        #expect(html.contains("el.disabled = !report || stale || busy"))
        // Self-contained: nothing fetched from another origin. The one address is built for the Open link.
        #expect(html.components(separatedBy: "http://").count == 2 && !html.contains("https://"))
        #expect(html.contains(#"return "http://" + hostname + ":" + port + "/";"#))
    }

    /// Only the open view's list is polled: 1.5 s abort, 0.5 s gap, paused while hidden; sign-out empties it.
    @Test func pagePollsTheOpenListAndDropsItAtSignOut() throws {
        let rig = try WebRig()
        let html = String(decoding: try RawHTTP.request(rig.port, "GET", "/").body, as: UTF8.self)
        #expect(html.contains("LIST_TIMEOUT_MS = 1500"))
        #expect(html.contains("LIST_GAP_MS = 500"))
        #expect(html.contains("LIST_MAX_AGE_MS = 5000"))
        #expect(html.contains(#"processes: "/api/processes", ports: "/api/ports""#))
        #expect(html.contains("setTimeout(() => ctl.abort(), LIST_TIMEOUT_MS)"))
        #expect(html.contains("scheduleList(LIST_GAP_MS)"))
        #expect(html.contains(#"addEventListener("visibilitychange""#))
        #expect(html.contains("if (view.console.hidden || !listOpen() || document.hidden) return;"))
        // The age is the sample's own age plus the time since the request started.
        #expect(html.contains("list.sampleAt = started - Math.max(0, Number(body.age_ms) || 0)"))
        // A 503 says so with the reason; the last list is not replaced by an empty one.
        #expect(html.contains("res.status === 503"))
        #expect(html.contains("<strong>Cannot read the list.</strong>"))
        // The list's own age shows at the top of its view; the page banner keeps the status age.
        #expect(html.contains(#"<p class="list-stale" id="processes-stale" hidden>"#))
        #expect(html.contains(#"<p class="list-stale" id="ports-stale" hidden>"#))
        #expect(html.contains("const show = !view.console.hidden && stale;"))
        // A 401 while signed in says the session ended and remembers the open view.
        #expect(html.contains(#"signedOut("Your session ended. Sign in again.", "info")"#))
        #expect(html.contains("resumeView = currentView;"))
        // Sign-out stops the poll and drops both lists and the view state.
        let signedOut = try #require(html.range(of: "function signedOut("))
        let body = html[signedOut.lowerBound...].prefix(900)
        #expect(body.contains("stopListPolling();") && body.contains("clearLists();") && body.contains("viewState = null;"))
        // Browser storage is named once, for the token store; only the store writes to it, under one key.
        #expect(html.contains("const tokens = makeTokenStore(browserStorage());"))
        #expect(html.components(separatedBy: "localStorage").count == 2)
        #expect(html.components(separatedBy: ".setItem(").count == 2)
        #expect(!html.contains("sessionStorage") && !html.contains("document.cookie"))
    }

    /// Four views under one status band, the Overview opened at sign-in.
    @Test func pageHasViewNavigation() throws {
        let rig = try WebRig()
        let html = String(decoding: try RawHTTP.request(rig.port, "GET", "/").body, as: UTF8.self)
        for view in ["overview", "processes", "ports", "settings"] {
            #expect(html.contains(##"href="#\##(view)" data-view-link="\##(view)""##))
            #expect(html.contains(#"id="\#(view)-view" data-view="\#(view)""#))
            // A link must route, never scroll: no element may carry the bare view name as its id.
            #expect(!html.contains(#"id="\#(view)""#))
        }
        #expect(html.contains(#"<nav class="views""#))
        #expect(html.contains(#"addEventListener("hashchange""#))
        #expect(html.contains("showConsole();\n      openAfterSignIn();"))
        // The status band (light, state line) sits before the nav, so every view shows it.
        let band = try #require(html.range(of: #"id="state-line""#))
        let nav = try #require(html.range(of: #"<nav class="views""#))
        let overview = try #require(html.range(of: #"id="overview-view""#))
        #expect(band.lowerBound < nav.lowerBound && nav.lowerBound < overview.lowerBound)
    }

    /// The text from `start` up to the end tag that closes it, counting nested tags of the same name.
    private static func element(_ html: String, _ start: String, tag: String) throws -> Substring {
        let open = try #require(html.range(of: start), "no \(start)")
        var depth = 0
        var i = open.lowerBound
        while i < html.endIndex {
            if html[i...].hasPrefix("<\(tag)") {
                depth += 1
            } else if html[i...].hasPrefix("</\(tag)>") {
                depth -= 1
                if depth == 0 { return html[open.lowerBound..<html.index(i, offsetBy: tag.count + 3)] }
            }
            i = html.index(after: i)
        }
        Issue.record("\(start) is never closed")
        return html[open.lowerBound...]
    }

    /// The switches the owner flips, as Home tiles.
    static let controlIds = ["mode-switch", "mode-note", "left-unchanged", "prot-group", "prot-display", "prot-input",
                             "prot-mic", "remote-switch", "remote-note"]
    /// The settings that take a value or an action, in the settings view.
    static let settingIds = ["threshold-form", "threshold", "heartbeat-form", "heartbeat-url", "heartbeat-save",
                             "heartbeat-test", "heartbeat-clear", "logout-btn"]

    /// The status band shows state only; the switches sit as tiles in the Home view's Controls section, the
    /// other settings in headed sections of the settings view, in order; the four views and the default remain.
    @Test func controlsAndSettingsLiveInHeadedSectionsOutsideTheStatusBand() throws {
        let rig = try WebRig()
        let html = String(decoding: try RawHTTP.request(rig.port, "GET", "/").body, as: UTF8.self)
        let band = try Self.element(html, #"<header class="top">"#, tag: "header")
        #expect(band.contains(#"id="state-line""#) && band.contains(#"id="led""#) && band.contains(#"id="glance""#))
        #expect(!band.contains("<input") && !band.contains("<button") && !band.contains("<form"))
        let nav = try #require(html.range(of: #"<nav class="views""#))
        let between = html[band.endIndex..<nav.lowerBound]
        #expect(!between.contains("<input") && !between.contains("<button") && !between.contains("<form"))

        let controls = try Self.element(html, #"<section class="section" aria-labelledby="controls-title">"#, tag: "section")
        #expect(controls.contains(#"<h2 class="section-title" id="controls-title">Controls</h2>"#))
        let overview = try Self.element(html, #"<section id="overview-view""#, tag: "section")
        #expect(overview.contains(#"aria-labelledby="controls-title""#))
        let settings = try Self.element(html, #"<section id="settings-view""#, tag: "section")
        for id in Self.controlIds {
            #expect(controls.contains(#"id="\#(id)""#), "\(id) is not in Controls")
        }
        for id in Self.settingIds {
            #expect(settings.contains(#"id="\#(id)""#), "\(id) is not in the settings view")
        }
        for id in Self.controlIds + Self.settingIds {
            #expect(html.components(separatedBy: #"id="\#(id)""#).count == 2, "\(id) is not unique")
        }
        // Each switch is a labelled tile.
        for (id, name) in [("mode-switch", "Headless Mode"), ("prot-display", "Dark display"), ("prot-input", "Block input"),
                           ("prot-mic", "Mute mic"), ("remote-switch", "Remote access")] {
            #expect(controls.contains(#"<label class="tile-name" for="\#(id)">\#(name)</label>"#), "\(id) label")
        }

        // Settings sections in order, each a section.section with an h2.section-title it is labelled by.
        let titles = ["Battery", "Heartbeat", "Session"]
        let pattern = try Regex(#"<section class="section"(?: id="[a-z-]+")? aria-labelledby="([a-z-]+)">\s*<h2 class="section-title" id="([a-z-]+)">([^<]+)</h2>"#)
        let groups = settings.matches(of: pattern).map { m in
            (String(m.output[1].substring ?? ""), String(m.output[2].substring ?? ""), String(m.output[3].substring ?? ""))
        }
        #expect(groups.map(\.2) == titles)
        for g in groups { #expect(g.0 == g.1, "\(g.2): aria-labelledby does not name its heading") }
        func group(of id: String) -> String? {
            guard let at = settings.range(of: #"id="\#(id)""#) else { return nil }
            return groups.last { g in settings.range(of: #"id="\#(g.1)""#).map { $0.lowerBound < at.lowerBound } ?? false }?.2
        }
        #expect(group(of: "threshold") == "Battery" && group(of: "heartbeat-url") == "Heartbeat")
        #expect(group(of: "logout-btn") == "Session")
        // Labels and help text keep their wording.
        #expect(controls.contains("Reach this Mac from anywhere over Tailscale."))
        for text in [#"<p class="row-label" id="heartbeat-state">Off</p>"#,
                     "Pings your monitoring service every 5 minutes while the Mac is awake.",
                     #"placeholder="Paste your Heartbeat URL""#, ">Send test</button>", ">Remove</button>", ">Add</button>"] {
            #expect(settings.contains(text), "lost: \(text)")
        }

        // Four view links in order, the Home (overview) view shown and opened by default.
        let links = html.matches(of: try Regex(##"<a class="view-link" href="#[a-z]+" data-view-link="([a-z]+)""##)).map { String($0.output[1].substring ?? "") }
        #expect(links == ["overview", "processes", "ports", "settings"])
        #expect(html.contains(#"<section id="overview-view" data-view="overview" aria-label="Home">"#))
        for v in ["settings", "processes", "ports"] {
            let open = try #require(html.range(of: #"id="\#(v)-view""#))
            let tagEnd = try #require(html[open.lowerBound...].firstIndex(of: ">"))
            #expect(html[open.lowerBound..<tagEnd].hasSuffix(" hidden"), "\(v) view not hidden at load")
        }
        #expect(html.contains(#"VIEWS.includes(resumeView) ? resumeView : "overview""#))
    }

    /// Every control keeps its send path and its error line;
    /// the 409 `confirm-dialog` is on the page outside every view, so it shows over whichever view is open
    /// when a reply asks, and it opens from the mode switch's `send()`.
    @Test func settingsKeepTheirSendConfirmAndErrorFlow() throws {
        let rig = try WebRig()
        let html = String(decoding: try RawHTTP.request(rig.port, "GET", "/").body, as: UTF8.self)
        let console = try Self.element(html, #"<div id="console-view""#, tag: "div")
        for id in Self.controlIds + Self.settingIds + ["mode-error", "remote-error", "heartbeat-error", "threshold-error"] {
            #expect(console.contains(#"id="\#(id)""#), "\(id) is not in the console")
        }
        let dialog = try #require(html.range(of: #"<dialog class="dialog" id="confirm-dialog""#))
        #expect(html.components(separatedBy: #"id="confirm-dialog""#).count == 2)
        #expect(console.endIndex <= dialog.lowerBound, "confirm-dialog must sit outside every view")
        // Each control sends through send() with its own error line; 409 asks, then resends with confirm.
        let sends = [#"send("mode-switch", { type: "command", command: "set_mode", on: e.target.checked, confirm: false }, "mode-error");"#,
                     #"send("remote-switch", { type: "command", command: "set_remote_access", on: e.target.checked, confirm: false }, "remote-error");"#,
                     #"send("threshold", { type: "command", command: "set_threshold", percent, confirm: false }, "threshold-error");"#,
                     "send(e.target.id, { type: \"command\", command: \"set_protection\", protection: p.key, enabled: e.target.checked, confirm: false }, `prot-${p.key}-error`);"]
        for line in sends { #expect(html.contains(line), "lost: \(line)") }
        #expect(html.contains("wanted.set(group, body.on ?? body.enabled);\n  pending.add(group);"))
        #expect(html.contains("asking.add(group);") && html.contains("asking.delete(group);"))
        #expect(html.contains(#"const dialog = $("confirm-dialog");"#) && html.contains("dialog.showModal();"))
        #expect(html.contains("el.disabled = !report || stale || busy"))
        // Long text, such as remote access addresses, wraps instead of widening the page.
        #expect(html.contains("  overflow-wrap: anywhere;\n"))
        // Each dot-separated part of an address moves whole and wraps inside only when wider than the line.
        #expect(html.contains(".addr-part { display: inline-block; max-width: 100%; overflow-wrap: anywhere; }"))
        #expect(html.contains(#"code.append(el("span", "addr-part", part));"#))
        // The heartbeat actions take no room while there is no heartbeat.
        #expect(html.contains(".hb-actions.is-off { display: none; }"))
    }

    /// The page draws from `report.hardware` through the
    /// hardware-logic helpers; the groups it hides carry the ids it hides them by.
    @Test func pageHidesWhatTheServerMacLacks() throws {
        let rig = try WebRig()
        let html = String(decoding: try RawHTTP.request(rig.port, "GET", "/").body, as: UTF8.self)
        #expect(html.contains(#"<section id="prot-group" aria-labelledby="prot-title">"#))
        #expect(html.contains(#"<section class="section" id="battery-group" aria-labelledby="sleep-title">"#))
        #expect(html.contains("drawHardware(s.hardware);"))
        #expect(html.contains(#"$("prot-group").hidden = shown.size === 0;"#))
        #expect(html.contains(#"$("battery-group").hidden = !hasBattery(hw);"#))
        #expect(html.contains("...(hasBattery(s.hardware) ? ["))
        #expect(html.contains("if (!hasBattery(report && report.hardware)) return;"))
        #expect(html.contains(": modeNote(report && report.hardware);"))
        #expect(!html.contains("MODE_NOTE"))
        for p in ["display", "input", "mic"] { #expect(html.contains(#"data-protection="\#(p)""#)) }
    }

    @Test(arguments: [("GET", "/api/status"), ("POST", "/api/command"), ("POST", "/api/logout"), ("GET", "/api/other")])
    func apiRoutesWithoutASessionGet401(method: String, path: String) throws {
        let rig = try WebRig()
        let body: String? = method == "POST" ? #"{"type":"command","command":"set_mode","on":true}"# : nil
        let r = try RawHTTP.request(rig.port, method, path, headers: ["Content-Type: application/json"], body: body)
        #expect(r.status == 401)
        #expect(r.body.isEmpty)
        #expect(rig.store.saves == 0)
        #expect(rig.queue.sync { rig.controller.state.headlessMode } == false)
    }

    @Test func badOrForeignTokenGets401() throws {
        let rig = try WebRig()
        for header in [bearer("AAAA"), bearer(""), "Authorization: Bearer", bearer("not*base64")] {
            #expect(try RawHTTP.request(rig.port, "GET", "/api/status", headers: [header]).status == 401)
        }
    }

    @Test func passwordChangeEndsSessions() throws {
        let rig = try WebRig()
        let token = rig.session()
        #expect(try RawHTTP.request(rig.port, "GET", "/api/status", headers: [bearer(token)]).status != 401)
        let next = OwnerPassword.hash("another long password", salt: OwnerPassword.newSalt(), rounds: 1_000)
        try rig.queue.sync { try rig.web.passwordChanged(next) }
        #expect(try RawHTTP.request(rig.port, "GET", "/api/status", headers: [bearer(token)]).status == 401)
    }

    @Test func passwordChangedStartsAStoppedServer() throws {
        let rig = try WebRig(start: false)
        #expect(rig.queue.sync { rig.web.boundPort } == nil)
        try rig.queue.sync { try rig.web.passwordChanged(rig.record) }
        #expect(try RawHTTP.request(rig.port, "GET", "/").status == 200)
    }

    @Test func unknownPathIs404() throws {
        let rig = try WebRig()
        #expect(try RawHTTP.request(rig.port, "GET", "/favicon.ico").status == 404)
    }
}

/// Tunnel guard: in the serialized listener suite, not a parallel one of its own.
extension WebServerTests {
    @Test(arguments: [false, true])
    func tailnetPeerClosedBeforeReadingWhateverTheSetting(_ remoteOn: Bool) throws {
        let rig = try WebRig()
        rig.queue.sync { rig.controller.state.remoteAccess = remoteOn }
        for host in ["100.64.0.1", "100.127.255.254", "fd7a:115c:a1e0::1", "::ffff:100.100.1.2"] {
            let conn = NWConnection(host: NWEndpoint.Host(host), port: 8420, using: .tcp)
            rig.queue.sync { rig.web.accept(conn) }
            #expect(rig.queue.sync { rig.web.openConnections } == 0, "\(host)")
            #expect(WebServer.Client.device(of: conn.endpoint).isEmpty == false)
        }
        // The loopback path still works.
        #expect(try RawHTTP.request(rig.port, "GET", "/").status == 200)
    }

    @Test func forwardedRequestFromServeAccepted() throws {
        let rig = try WebRig()
        let token = try rig.signIn()
        let r = try rig.post("/api/logout", token: token, headers: [
            WebRig.json, "Origin: https://mac.example.ts.net",
            "X-Forwarded-Proto: https", "X-Forwarded-Host: mac.example.ts.net",
            "X-Forwarded-For: 100.64.0.7",
        ])
        #expect(r.status == 204)
    }

    @Test func mismatchedForwardedOriginRefused() throws {
        let rig = try WebRig()
        let token = try rig.signIn()
        for (origin, host) in [("https://evil.example", "mac.example.ts.net"),
                               ("http://mac.example.ts.net", "mac.example.ts.net"),          // scheme differs
                               ("https://mac.example.ts.net", "mac.example.ts.net:8443")] {  // port differs
            let r = try rig.post("/api/logout", token: token, headers: [
                WebRig.json, "Origin: \(origin)", "X-Forwarded-Proto: https", "X-Forwarded-Host: \(host)",
            ])
            #expect(r.status == 403, "\(origin) vs \(host)")
        }
        // Only one forwarded header: the Host comparison applies, and the tailnet origin does not match it.
        let half = try rig.post("/api/logout", token: token, headers: [
            WebRig.json, "Origin: https://mac.example.ts.net", "X-Forwarded-Host: mac.example.ts.net",
        ])
        #expect(half.status == 403)
        #expect(try rig.get("/api/status", token: token).status == 200)
    }

    @Test func forwardedHeadersIgnoredFromANonLoopbackPeer() {
        let req = HTTPRequest(method: "POST", target: "/api/logout", headers: [
            HTTPHeader(name: "content-type", value: "application/json"),
            HTTPHeader(name: "host", value: "192.168.1.10:8420"),
            HTTPHeader(name: "origin", value: "https://mac.example.ts.net"),
            HTTPHeader(name: "x-forwarded-proto", value: "https"),
            HTTPHeader(name: "x-forwarded-host", value: "mac.example.ts.net"),
        ], body: Data())
        #expect(WebServer.csrfRefusal(req, peerIsLoopback: false)?.status == 403)
        #expect(WebServer.csrfRefusal(req, peerIsLoopback: true) == nil)
        #expect(WebServer.isLoopback("127.0.0.1") && WebServer.isLoopback("::1") && WebServer.isLoopback("::ffff:127.0.0.1"))
        #expect(!WebServer.isLoopback("192.168.1.10") && !WebServer.isLoopback("100.64.0.1"))
    }
}
