import Foundation
import HeadlessCore

/// JSON bodies of the API replies. `warning` and `error` are omitted when nil.
struct APIStatus: Encodable {
    var status: StatusReport
    var at: Date
    var warning: String?
    var error: String?
    /// Only on a 422 `remote_access_blocked`: each missing item and its next step.
    var missing: [APIMissing]?
}

/// `{"item":"not_signed_in","next_step":"…"}`.
struct APIMissing: Encodable, Equatable {
    var item: RemoteGap
    var nextStep: String
    enum CodingKeys: String, CodingKey { case item, nextStep = "next_step" }
}

struct APIRetry: Encodable {
    var retryAt: Date
    enum CodingKeys: String, CodingKey { case retryAt = "retry_at" }
}

struct APIError: Encodable {
    var error: String
}

private struct LoginBody: Decodable {
    var password: String
}

/// The JSON routes. Everything runs on `queue` except the PBKDF2 `verify`.
extension WebServer {
    static func json<T: Encodable>(_ status: Int, _ value: T) -> HTTPResponse {
        let body = (try? WireJSON.encoder().encode(value)) ?? Data("{}".utf8)
        return HTTPResponse(status: status, headers: [("Content-Type", "application/json")], body: body)
    }

    static func badRequest(_ reason: String) -> HTTPResponse { json(400, APIError(error: reason)) }

    // MARK: /api/login

    /// `POST /api/login {"password":"…"}` → 204 + cookie | 401 | 429 `{"retry_at":…}`.
    /// A locked device, or one with a login already being verified, gets 429 before the password is checked.
    func login(_ req: HTTPRequest, device: String, respond: @escaping (HTTPResponse) -> Void) {
        guard req.method == "POST" else { return respond(.empty(405)) }
        let now = clock()
        if let until = throttle.check(device, now: now) {
            return respond(Self.json(429, APIRetry(retryAt: until)))
        }
        if loginsInFlight.contains(device) {
            return respond(Self.json(429, APIRetry(retryAt: now)))
        }
        guard let body = try? JSONDecoder().decode(LoginBody.self, from: req.body) else {
            return respond(Self.badRequest("expected {\"password\": \"…\"}"))
        }
        guard let record else { return respond(.empty(401)) }
        loginsInFlight.insert(device)
        let verify = self.verify
        let password = body.password
        nonisolated(unsafe) let respond = respond
        DispatchQueue.global(qos: .utility).async { [self] in
            let ok = verify(password, record)
            queue.async { [self] in
                loginsInFlight.remove(device)
                let now = clock()
                throttle.record(device, success: ok, now: now)
                guard ok else { return respond(.empty(401)) }
                let token = sessions.create(generation: record.generation, now: now, token: WebSessions.newToken())
                respond(HTTPResponse(status: 204, headers: [("Set-Cookie", Self.sessionCookieHeader(token))]))
            }
        }
    }

    static func sessionCookieHeader(_ token: String) -> String {
        "\(sessionCookie)=\(token); HttpOnly; SameSite=Strict; Path=/"
    }

    // MARK: Signed-in routes

    /// Routes that passed the session check. Only `.status`, `.command`, `.setHeartbeatURL` and the
    /// Heartbeat test ever reach the Controller; `heartbeat_settings` has no route here.
    func authorised(_ req: HTTPRequest, token: String) -> HTTPResponse {
        switch req.path {
        case "/api/logout":
            guard req.method == "POST" else { return .empty(405) }
            sessions.end(token)
            return HTTPResponse(status: 204, headers: [("Set-Cookie", "\(Self.sessionCookie)=; HttpOnly; SameSite=Strict; Path=/; Max-Age=0")])
        case "/api/status":
            guard req.method == "GET" else { return .empty(405) }
            return statusResponse(200)
        default:
            return .empty(404)
        }
    }

    // MARK: /api/processes, /api/ports

    static func activityList(_ path: String) -> ActivityList? {
        switch path {
        case "/api/processes": .processes
        case "/api/ports": .ports
        default: nil
        }
    }

    /// `GET /api/processes` | `GET /api/ports` → 200 with the list, or 503 `{"error": "…"}`.
    /// Reached only after the session check; the list is read off `queue`, by the sampler, and the
    /// session is checked again before the reply in case it ended meanwhile. Read-only: any
    /// other method is 405.
    func activity(_ list: ActivityList, _ req: HTTPRequest, token: String, respond: @escaping (HTTPResponse) -> Void) {
        guard req.method == "GET" else { return respond(.empty(405)) }
        nonisolated(unsafe) let respond = respond
        let q = queue
        sampler.reply(list) { [weak self] r in
            q.async {
                guard let self, self.sessionStillValid(token) else { return respond(.empty(401)) }
                respond(r)
            }
        }
    }

    /// The second session check, for a reply that was gathered off `queue`.
    func sessionStillValid(_ token: String) -> Bool {
        guard let record else { return false }
        return sessions.touch(token, generation: record.generation, now: clock())
    }

    /// `POST /api/command` with the IPC wire shape. Only `.command` is accepted;
    /// anything else is 400 and never reaches the Controller. `set_remote_access` goes to the
    /// Controller's async `handleRemoteAccess`; every other command through the synchronous `run`.
    /// `respond` is called once, on `queue`.
    func command(_ body: Data, respond: @escaping (HTTPResponse) -> Void) {
        let request: Request
        do {
            request = try WireJSON.decode(Request.self, from: body)
        } catch {
            let isJSON = (try? JSONSerialization.jsonObject(with: body)) != nil
            return respond(Self.badRequest(isJSON ? "not a valid command" : "malformed JSON"))
        }
        guard case .command(let c, let confirm) = request else {
            return respond(Self.badRequest("only commands are accepted"))
        }
        if case .setRemoteAccess(let on) = c {
            nonisolated(unsafe) let respond = respond
            return controller.handleRemoteAccess(on: on, confirm: confirm, peer: .root) { [weak self] reply in
                guard let self else { return respond(.empty(503)) }
                respond(self.commandResponse(reply))
            }
        }
        respond(commandResponse(controller.handle(request, peer: .root)))
    }

    // MARK: /api/heartbeat, /api/heartbeat/test

    /// `POST /api/heartbeat {"url":"…"|null}` → 200 with the StatusReport (only the masked host), or 422 with the
    /// refusal or save-failure text next to the unchanged status. The URL is never echoed back.
    func heartbeatURL(_ body: Data) -> HTTPResponse {
        guard let obj = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any], let value = obj["url"],
              value is String || value is NSNull else {
            return Self.badRequest("expected {\"url\": \"…\" or null}")
        }
        return commandResponse(controller.handle(.setHeartbeatURL(value as? String), peer: .root))
    }

    /// `POST /api/heartbeat/test` → 200 with a `HeartbeatTestResult` for every send that ran, or 422 when Heartbeat
    /// is off. The send runs off `queue`, so the session is checked again before the reply.
    func heartbeatTest(token: String, respond: @escaping (HTTPResponse) -> Void) {
        nonisolated(unsafe) let respond = respond
        controller.handleHeartbeatTest(peer: .root) { [weak self] reply in
            guard let self, self.sessionStillValid(token) else { return respond(.empty(401)) }
            respond(self.commandResponse(reply))
        }
    }

    /// The HTTP reply for a command's `Response`.
    private func commandResponse(_ reply: Response) -> HTTPResponse {
        switch reply {
        case .ok(let report):
            return Self.json(200, APIStatus(status: report, at: clock()))
        case .error(.confirmationRequired(let warning)):
            // The page asks, then resends the same body with "confirm": true.
            return statusResponse(409, warning: warning)
        case .error(.remoteAccessBlocked(let gaps)):
            // Remote access stays off; each missing item comes with a step that works over SSH.
            return statusResponse(422, error: webMessage(.remoteAccessBlocked(gaps)),
                                  missing: gaps.map { APIMissing(item: $0, nextStep: $0.nextStep) })
        case .error(let e):
            // The reason next to the unchanged state.
            return statusResponse(422, error: webMessage(e))
        case .heartbeatTest(let result):
            // The outcome only; it carries no URL text.
            return Self.json(200, result)
        case .readiness, .desired, .webConsole, .heartbeatSettings:
            // `heartbeat_settings` carries the full URL and is for the CLI only; it never reaches here.
            return Self.json(500, APIError(error: "unexpected reply from the daemon"))
        }
    }

    /// The Owner-facing message for a refused command.
    private func webMessage(_ e: IPCError) -> String {
        switch e {
        case .command(.thresholdOutOfRange):
            "The low-battery threshold must be between \(State.thresholdRange.lowerBound) and \(State.thresholdRange.upperBound) %."
        case .command(let c) where c.heartbeatMessage != nil:
            c.heartbeatMessage! + "."
        case .command(let c) where c.hardwareMessage != nil:
            // "This Mac has no battery." — sentence case for the page.
            c.hardwareMessage!.prefix(1).uppercased() + c.hardwareMessage!.dropFirst() + "."
        case .system(let reason):
            "The Mac could not make the change: \(reason)"
        case .remoteAccessBlocked:
            "Remote access stays off until Tailscale is ready."
        default:
            "The command was refused."
        }
    }

    /// A fresh `status` reply wrapped with its time (the same JSON as `headless status --json`).
    func statusResponse(_ code: Int, warning: String? = nil, error: String? = nil,
                        missing: [APIMissing]? = nil) -> HTTPResponse {
        guard case .ok(let report) = controller.handle(.status, peer: .root) else {
            return Self.json(500, APIError(error: "status unavailable"))
        }
        return Self.json(code, APIStatus(status: report, at: clock(), warning: warning, error: error, missing: missing))
    }
}
