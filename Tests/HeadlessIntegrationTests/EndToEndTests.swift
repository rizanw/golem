import Foundation
import Testing
import HeadlessCore
import HeadlessSystem
@testable import headlessd
@testable import headless

/// The Owner's whole path through a real Daemon (fake power settings): set the password
/// with the CLI, sign in and control over HTTP, then lose the session.
@Suite("Daemon, CLI and Web_Console end to end", .serialized)
struct EndToEndTests {
    private final class Rig {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("e2e-\(UUID().uuidString)")
        let sock = "/tmp/hm-e2e-\(UUID().uuidString.prefix(8)).sock"
        let queue = DispatchQueue(label: "test.e2e")
        let power = FakePowerControl()
        let store: StateStore
        let daemon: Daemon

        init() throws {
            store = StateStore(directory: dir)
            try store.saveOwner(uid: getuid())
            power.lid = .closed
            daemon = Daemon(store: StateStore(directory: dir), power: power, source: FakePowerSource(.mains),
                            wake: FakeWake(), socketPath: sock, queue: queue, webPort: 0,
                            tailscale: FakeTailscale(), filter: FakePacketFilter(), log: { _ in })
            try queue.sync {
                try daemon.start()
                daemon.controller.passwordRounds = 1_000
                daemon.controller.localHostName = { "studio-mac" }
            }
        }

        deinit {
            queue.sync { daemon.stop() }
            try? FileManager.default.removeItem(at: dir)
        }

        var port: UInt16? { queue.sync { daemon.web.boundPort } }

        /// Runs the CLI in-process; `stdin` is the one line read when stdin is not a terminal.
        func cli(_ args: String..., stdin: String? = nil) -> (code: Int32, out: String, err: String) {
            var out: [String] = [], err: [String] = []
            var env = CLIEnv(socketPath: sock, out: { out.append($0) }, err: { err.append($0) },
                             timeZone: TimeZone(identifier: "UTC")!)
            env.ask = { _ in stdin }
            let code = CLI.run(args, env: env)
            return (code, out.joined(separator: "\n"), err.joined(separator: "\n"))
        }
    }

    private static let json = "Content-Type: application/json"

    private func login(_ port: UInt16, _ password: String) throws -> HTTPReply {
        let body = String(decoding: try JSONEncoder().encode(["password": password]), as: UTF8.self)
        return try RawHTTP.request(port, "POST", "/api/login", headers: [Self.json], body: body)
    }

    private func command(_ port: UInt16, _ cookie: String, _ body: String) throws -> (Int, [String: Any]) {
        let r = try RawHTTP.request(port, "POST", "/api/command", headers: [Self.json, "Cookie: \(cookie)"], body: body)
        return (r.status, jsonObject(r.body))
    }

    private func status(_ obj: [String: Any]) -> [String: Any] { obj["status"] as? [String: Any] ?? [:] }

    @Test func ownerJourneyFromPasswordToSignOut() throws {
        let rig = try Rig()
        let password = "correct horse battery"

        // No owner password, no web console.
        #expect(rig.port == nil)

        // A short password is refused and still nothing listens.
        let short = rig.cli("password", stdin: "too short")
        #expect(short.code == 2)
        #expect(short.err == "password too short: at least 12 characters")
        #expect(rig.port == nil)

        // Set over a non-terminal session; the address is shown and the console starts.
        let set = rig.cli("password", stdin: password)
        #expect(set.code == 0)
        #expect(set.out.contains("Web console: http://studio-mac.local:8420/"))
        let port = try #require(rig.port)

        // No session, no status report and no control action.
        #expect(try RawHTTP.request(port, "GET", "/api/status").status == 401)
        let anon = try RawHTTP.request(port, "POST", "/api/command", headers: [Self.json],
                                       body: #"{"type":"command","command":"set_mode","on":true}"#)
        #expect(anon.status == 401)
        #expect(rig.queue.sync { rig.daemon.controller.state.headlessMode } == false)

        // The right password gives a session and the status report.
        #expect(try login(port, "wrong password here").status == 401)
        let signedIn = try login(port, password)
        #expect(signedIn.status == 204)
        let cookie = String(try #require(signedIn.headers["set-cookie"]).prefix { $0 != ";" })
        let st = try RawHTTP.request(port, "GET", "/api/status", headers: ["Cookie: \(cookie)"])
        #expect(st.status == 200)
        #expect(status(jsonObject(st.body))["headless_mode"] as? Bool == false)

        // Control from the web is the same state the CLI sees.
        #expect(try command(port, cookie, #"{"type":"command","command":"set_mode","on":true}"#).0 == 200)
        #expect(try command(port, cookie, #"{"type":"command","command":"set_protection","protection":"mic","enabled":false}"#).0 == 200)
        let (thCode, thObj) = try command(port, cookie, #"{"type":"command","command":"set_threshold","percent":30}"#)
        #expect(thCode == 200)
        #expect(status(thObj)["low_battery_threshold"] as? Int == 30)
        let cliStatus = rig.cli("status", "--json")
        #expect(cliStatus.code == 0)
        let report = jsonObject(Data(cliStatus.out.utf8))
        #expect(report["headless_mode"] as? Bool == true)
        #expect(report["low_battery_threshold"] as? Int == 30)
        #expect(rig.power.sleepDisabledValue)

        // A refused action shows the reason and the unchanged state.
        let (badCode, badObj) = try command(port, cookie, #"{"type":"command","command":"set_threshold","percent":99}"#)
        #expect(badCode == 422)
        #expect((badObj["error"] as? String)?.isEmpty == false)
        #expect(status(badObj)["low_battery_threshold"] as? Int == 30)

        // Off with the lid closed warns and needs confirmation.
        let off = #"{"type":"command","command":"set_mode","on":false,"confirm":false}"#
        let (warnCode, warnObj) = try command(port, cookie, off)
        #expect(warnCode == 409)
        #expect(warnObj["warning"] as? String == sleepWarning)
        #expect(rig.queue.sync { rig.daemon.controller.state.headlessMode })
        let confirmed = off.replacingOccurrences(of: #""confirm":false"#, with: #""confirm":true"#)
        #expect(try command(port, cookie, confirmed).0 == 200)
        #expect(rig.queue.sync { rig.daemon.controller.state.headlessMode } == false)

        // A password change from the CLI ends the session; the new password signs in.
        let changed = rig.cli("password", stdin: "another long password")
        #expect(changed.code == 0)
        #expect(try RawHTTP.request(port, "GET", "/api/status", headers: ["Cookie: \(cookie)"]).status == 401)
        #expect(try login(port, password).status == 401)
        let again = try login(port, "another long password")
        #expect(again.status == 204)

        // Signing out ends the session.
        let cookie2 = String(try #require(again.headers["set-cookie"]).prefix { $0 != ";" })
        #expect(try RawHTTP.request(port, "POST", "/api/logout", headers: [Self.json, "Cookie: \(cookie2)"],
                                    body: "{}").status == 204)
        #expect(try RawHTTP.request(port, "GET", "/api/status", headers: ["Cookie: \(cookie2)"]).status == 401)
    }
}
