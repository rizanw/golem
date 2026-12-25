import Foundation
import GolemCore
import Network

/// One HTTP reply; `WebServer` adds `Content-Length` and `Connection: close`.
struct HTTPResponse: Equatable, Sendable {
    var status: Int
    var headers: [(String, String)] = []
    var body = Data()

    static func == (a: HTTPResponse, b: HTTPResponse) -> Bool {
        a.status == b.status && a.body == b.body && a.headers.elementsEqual(b.headers, by: { $0 == $1 })
    }

    static func empty(_ status: Int) -> HTTPResponse { HTTPResponse(status: status) }

    func serialised() -> Data {
        var head = "HTTP/1.1 \(status) \(Self.reason(status))\r\n"
        for (name, value) in headers { head += "\(name): \(value)\r\n" }
        head += "Content-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        return Data(head.utf8) + body
    }

    static func reason(_ status: Int) -> String {
        switch status {
        case 200: "OK"
        case 204: "No Content"
        case 400: "Bad Request"
        case 401: "Unauthorized"
        case 403: "Forbidden"
        case 404: "Not Found"
        case 405: "Method Not Allowed"
        case 409: "Conflict"
        case 411: "Length Required"
        case 413: "Content Too Large"
        case 422: "Unprocessable Content"
        case 429: "Too Many Requests"
        case 431: "Request Header Fields Too Large"
        case 500: "Internal Server Error"
        case 503: "Service Unavailable"
        default: "Status"
        }
    }
}

enum WebServerError: Error, CustomStringConvertible, Equatable {
    case bind(String)
    var description: String {
        switch self { case .bind(let m): m }
    }
}

/// The web console listener and auth gate.
/// Connections and every piece of state live on `queue`, the controller's serial queue; only the
/// listener's own state callbacks run on a private queue, so `start` can wait for the bind result.
final class WebServer: @unchecked Sendable {
    static let port: UInt16 = webConsolePort
    static let maxConnections = 32
    static let readTimeout: TimeInterval = 10

    let controller: Controller
    /// Gathers the process and listening-port lists, on its own queue.
    let sampler: ActivitySampler
    let queue: DispatchQueue
    let clock: () -> Date
    let port: UInt16
    let readTimeout: TimeInterval
    let maxConnections: Int
    let log: (String) -> Void

    /// The current owner password record; nil until `start`.
    private(set) var record: PasswordRecord?
    var sessions = WebSessions()
    var throttle = LoginThrottle()
    /// Devices with a `/api/login` still being verified; a second attempt from one of them gets 429.
    var loginsInFlight: Set<String> = []
    /// Checks a password against the stored record. Runs on `verifyQueue`, never on `queue`.
    var verify: @Sendable (String, PasswordRecord) -> Bool = { OwnerPassword.verify($0, $1) }
    /// The queue `verify` runs on. Low priority by default, so a slow hash stays out of the daemon's way.
    var verifyQueue: DispatchQueue = .global(qos: .utility)

    private var listener: NWListener?
    private let listenerQueue = DispatchQueue(label: "golemd.web.listener")
    private var clients: [ObjectIdentifier: Client] = [:]
    private(set) var boundPort: UInt16?

    var openConnections: Int { clients.count }

    final class Client: @unchecked Sendable {
        let conn: NWConnection
        let device: String
        var buffer = Data()
        var timeout: DispatchWorkItem?
        var answered = false
        init(_ conn: NWConnection) {
            self.conn = conn
            device = Client.device(of: conn.endpoint)
        }

        /// The client IP, without a scope suffix (the device is the IP, never a cookie).
        static func device(of e: NWEndpoint) -> String {
            guard case .hostPort(let host, _) = e else { return "\(e)" }
            let s: String
            switch host {
            case .ipv4(let a): s = "\(a)"
            case .ipv6(let a): s = "\(a)"
            case .name(let n, _): s = n
            @unknown default: s = "\(host)"
            }
            return String(s.prefix { $0 != "%" })
        }
    }

    init(controller: Controller, sampler: ActivitySampler, queue: DispatchQueue, clock: @escaping () -> Date = Date.init,
         port: UInt16 = WebServer.port, readTimeout: TimeInterval = WebServer.readTimeout,
         maxConnections: Int = WebServer.maxConnections,
         log: @escaping (String) -> Void = { FileHandle.standardError.write(Data(("golemd: " + $0 + "\n").utf8)) }) {
        self.controller = controller
        self.sampler = sampler
        self.queue = queue
        self.clock = clock
        self.port = port
        self.readTimeout = readTimeout
        self.maxConnections = maxConnections
        self.log = log
    }

    // MARK: Lifecycle

    /// Binds every interface. Must be called on `queue`; throws when the bind fails.
    func start(record: PasswordRecord) throws {
        dispatchPrecondition(condition: .onQueue(queue))
        self.record = record
        if listener == nil { try listen() }
    }

    /// A new owner password: every session ends, and the listener starts if it was stopped.
    func passwordChanged(_ r: PasswordRecord) throws {
        dispatchPrecondition(condition: .onQueue(queue))
        record = r
        sessions.endAll()
        if listener == nil { try listen() }
    }

    func stop() {
        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel()
        listener = nil
        boundPort = nil
        for c in clients.values { close(c) }
    }

    private func listen() throws {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = false
        let endpointPort: NWEndpoint.Port = port == 0 ? .any : NWEndpoint.Port(rawValue: port)!
        let l: NWListener
        do {
            l = try NWListener(using: params, on: endpointPort)
        } catch {
            throw WebServerError.bind(Self.describe(error, port: port))
        }
        let outcome = BindOutcome()
        l.stateUpdateHandler = { state in
            switch state {
            case .ready: outcome.set(.success(l.port?.rawValue ?? 0))
            case .failed(let e): outcome.set(.failure(e))
            case .waiting(let e):
                // Port in use is a real failure. Any other wait (no network yet, early at boot) keeps the
                // listener; it goes `.ready` once an interface comes up.
                if case .posix(.EADDRINUSE) = e { outcome.set(.failure(e)) } else { outcome.set(.success(nil)) }
            case .cancelled: outcome.set(.failure(NWError.posix(.ECANCELED)))
            default: break
            }
        }
        let q = queue
        l.newConnectionHandler = { [weak self] conn in
            guard let self else { conn.cancel(); return }
            q.async { self.accept(conn) }
        }
        l.start(queue: listenerQueue)
        switch outcome.wait(seconds: 5) {
        case .success(let p)?:
            l.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    let bound = l.port?.rawValue
                    q.async { if self.listener === l { self.boundPort = bound } }
                case .failed(let e):
                    q.async { self.listenerFailed(l, e) }
                default: break
                }
            }
            listener = l
            if let p {
                boundPort = p
            } else {
                boundPort = port == 0 ? nil : port
                log("web console waiting for the network on port \(port)")
            }
        case .failure(let e)?:
            l.stateUpdateHandler = nil
            l.cancel()
            throw WebServerError.bind(Self.describe(e, port: port))
        case nil:
            l.stateUpdateHandler = nil
            l.cancel()
            throw WebServerError.bind("port \(port): no answer from the network stack")
        }
    }

    private func listenerFailed(_ l: NWListener, _ e: NWError) {
        log("web console listener failed: \(e)")
        guard listener === l else { return }
        l.cancel()
        listener = nil
        boundPort = nil
    }

    static func describe(_ e: Error, port: UInt16) -> String {
        if case NWError.posix(.EADDRINUSE) = e { return "port \(port) in use" }
        if let p = e as? POSIXError, p.code == .EADDRINUSE { return "port \(port) in use" }
        return "cannot listen on port \(port): \(e)"
    }

    /// The first bind result, handed from the listener's queue to the waiting caller.
    private final class BindOutcome: @unchecked Sendable {
        private let lock = NSLock()
        private let sem = DispatchSemaphore(value: 0)
        private var result: Result<UInt16?, Error>?
        func set(_ r: Result<UInt16?, Error>) {
            lock.lock()
            defer { lock.unlock() }
            guard result == nil else { return }
            result = r
            sem.signal()
        }
        func wait(seconds: Double) -> Result<UInt16?, Error>? {
            _ = sem.wait(timeout: .now() + seconds)
            lock.lock()
            defer { lock.unlock() }
            return result
        }
    }

    // MARK: Connections

    /// Must be called on `queue`. A tailnet peer is closed before a byte is read, whatever the
    /// remote access setting: over Tailscale the web console is reached only through `tailscale serve`,
    /// which connects from loopback.
    func accept(_ conn: NWConnection) {
        guard listener != nil, clients.count < maxConnections, !isTailnetAddress(Client.device(of: conn.endpoint)) else {
            conn.cancel()
            return
        }
        let c = Client(conn)
        clients[ObjectIdentifier(c)] = c
        conn.stateUpdateHandler = { [weak self, weak c] state in
            switch state {
            case .failed, .cancelled:
                guard let self, let c else { return }
                self.forget(c)
            default: break
            }
        }
        // Read timeout: the request must be complete within `readTimeout`, else close with no response.
        let t = DispatchWorkItem { [weak self, weak c] in
            guard let self, let c, !c.answered else { return }
            self.close(c)
        }
        c.timeout = t
        queue.asyncAfter(deadline: .now() + readTimeout, execute: t)
        conn.start(queue: queue)
        receive(c)
    }

    private func receive(_ c: Client) {
        c.conn.receive(minimumIncompleteLength: 1, maximumLength: HTTPMessage.maxMessageBytes) {
            [weak self, weak c] data, _, isComplete, error in
            guard let self, let c, !c.answered else { return }
            if let data { c.buffer.append(data) }
            switch HTTPMessage.parse(c.buffer) {
            case .needMoreBytes:
                if isComplete || error != nil { self.close(c) } else { self.receive(c) }
            case .error(let e):
                self.respond(c, HTTPResponse(status: e.status, headers: [("Cache-Control", "no-store")]))
            case .request(let r):
                c.timeout?.cancel()
                self.route(r, device: c.device) { [weak self, weak c] response in
                    guard let self, let c else { return }
                    self.respond(c, response)
                }
            }
        }
    }

    /// Sends `r`, then closes; every reply ends the connection (`Connection: close`).
    private func respond(_ c: Client, _ r: HTTPResponse) {
        guard !c.answered, clients[ObjectIdentifier(c)] === c else { return }
        c.answered = true
        c.timeout?.cancel()
        let conn = c.conn
        conn.send(content: r.serialised(), contentContext: .finalMessage, isComplete: true,
                  completion: .contentProcessed { _ in conn.cancel() })
    }

    private func close(_ c: Client) {
        c.answered = true
        c.timeout?.cancel()
        c.conn.cancel()
        forget(c)
    }

    private func forget(_ c: Client) {
        if clients[ObjectIdentifier(c)] === c { clients[ObjectIdentifier(c)] = nil }
    }

    // MARK: Router

    /// Check order after the size limits: session (401), then CSRF (403), then decode (400).
    /// `respond` is called once, on `queue`.
    func route(_ req: HTTPRequest, device: String, respond: @escaping (HTTPResponse) -> Void) {
        let path = req.path
        guard path.hasPrefix("/api/") else {
            if path == "/" && req.method == "GET" { return respond(Self.page) }
            if path == "/apple-touch-icon.png" && req.method == "GET" { return respond(Self.touchIcon) }
            return respond(.empty(404))
        }
        let loopback = Self.isLoopback(device)
        let api: (HTTPResponse) -> Void = { r in
            var r = r
            r.headers.append(("Cache-Control", "no-store"))
            respond(r)
        }
        if path == "/api/login" {
            // No session to check here; a forged login never reaches the throttle or the password check.
            if let refused = Self.csrfRefusal(req, peerIsLoopback: loopback) { return api(refused) }
            return login(req, device: device, respond: api)
        }
        // Every other API route needs a valid session; nothing reaches the controller without one.
        guard let token = validSession(req) else { return api(.empty(401)) }
        if let refused = Self.csrfRefusal(req, peerIsLoopback: loopback) { return api(refused) }
        if let list = Self.activityList(path) {
            return activity(list, req, token: token, respond: api)
        }
        if path == "/api/command" {
            guard req.method == "POST" else { return api(.empty(405)) }
            return command(req.body, respond: api)
        }
        if path == "/api/heartbeat" {
            guard req.method == "POST" else { return api(.empty(405)) }
            return api(heartbeatURL(req.body))
        }
        if path == "/api/heartbeat/test" {
            guard req.method == "POST" else { return api(.empty(405)) }
            return heartbeatTest(token: token, respond: api)
        }
        api(authorised(req, token: token))
    }

    /// CSRF: a POST needs `Content-Type: application/json`, and an `Origin`, when present,
    /// must name the same host:port as `Host`. A missing `Origin` is allowed. 403 otherwise.
    /// A loopback peer sending both `X-Forwarded-Proto` and `X-Forwarded-Host` is `tailscale serve`:
    /// `Origin` is compared with `{X-Forwarded-Proto}://{X-Forwarded-Host}` instead.
    static func csrfRefusal(_ req: HTTPRequest, peerIsLoopback: Bool) -> HTTPResponse? {
        guard req.method == "POST" else { return nil }
        let mediaType = req.header("content-type")?
            .split(separator: ";", maxSplits: 1).first?
            .trimmingCharacters(in: .whitespaces).lowercased()
        guard mediaType == "application/json" else { return json(403, APIError(error: "Content-Type must be application/json")) }
        if let origin = req.header("origin") {
            let expected: String?
            if peerIsLoopback, let proto = req.header("x-forwarded-proto"), let fwdHost = req.header("x-forwarded-host") {
                expected = originHostPort("\(proto)://\(fwdHost)")
            } else {
                expected = req.header("host").flatMap(hostHeaderHostPort)
            }
            guard let o = originHostPort(origin), let h = expected, o == h else {
                return json(403, APIError(error: "cross-origin request refused"))
            }
        }
        return nil
    }

    /// 127.0.0.0/8, `::1` or `::ffff:127.x.x.x`: the peer is this Mac.
    static func isLoopback(_ ip: String) -> Bool {
        let host = ip.hasPrefix("::ffff:") ? String(ip.dropFirst(7)) : ip
        return host == "::1" || host.hasPrefix("127.")
    }

    /// `http://Mac.local:8420` → `mac.local:8420`; the scheme's default port when none is given.
    static func originHostPort(_ origin: String) -> String? {
        guard let u = URLComponents(string: origin), let scheme = u.scheme?.lowercased(),
              let host = u.host?.lowercased(), !host.isEmpty, u.path.isEmpty || u.path == "/" else { return nil }
        let port = u.port ?? (scheme == "https" ? 443 : scheme == "http" ? 80 : -1)
        guard port > 0 else { return nil }
        return "\(host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))):\(port)"
    }

    /// `Mac.local:8420` → `mac.local:8420`; port 80 when none is given (plain HTTP).
    static func hostHeaderHostPort(_ host: String) -> String? {
        guard let u = URLComponents(string: "http://" + host), let h = u.host?.lowercased(), !h.isEmpty,
              u.path.isEmpty, u.query == nil, u.user == nil else { return nil }
        return "\(h.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))):\(u.port ?? 80)"
    }

    /// The session token from the `Authorization` header when `WebSessions.touch` accepts it.
    func validSession(_ req: HTTPRequest) -> String? {
        guard let record, let token = Self.bearerToken(in: req) else { return nil }
        return sessions.touch(token, generation: record.generation, now: clock()) ? token : nil
    }

    /// The token of `Authorization: Bearer <token>`. The scheme name is matched in any case, as HTTP asks.
    static func bearerToken(in req: HTTPRequest) -> String? {
        guard let value = req.header("authorization") else { return nil }
        let parts = value.split(separator: " ", maxSplits: 1)
        guard parts.count == 2, parts[0].lowercased() == "bearer" else { return nil }
        return parts[1].trimmingCharacters(in: .whitespaces)
    }

    /// `GET /` without a session: the page shell, which embeds no status. The page is
    /// `Web/index.html`, compiled into the binary with `.embedInCode`. No page may show it in a frame:
    /// an app on another port could otherwise trick the Owner into clicking the signed-in console.
    static let page = HTTPResponse(
        status: 200,
        headers: [
            ("Content-Type", "text/html; charset=utf-8"), ("Cache-Control", "no-store"),
            ("Content-Security-Policy", "frame-ancestors 'none'"),
        ],
        body: Data(PackageResources.index_html))

    /// The home screen icon a phone uses when the console is saved to it. It is public, like the page
    /// shell: it carries no status, and iOS fetches it without the session token.
    static let touchIcon = HTTPResponse(
        status: 200,
        headers: [("Content-Type", "image/png"), ("Cache-Control", "public, max-age=86400")],
        body: Data(PackageResources.apple_touch_icon_png))
}
