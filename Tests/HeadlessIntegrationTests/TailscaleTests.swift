import Foundation
import Testing
import HeadlessCore
@testable import HeadlessSystem

/// `tailscale status --json` recorded 2026-12-20 on the Mac (app build 1.106.4), trimmed; names,
/// keys and addresses replaced, `Peer` dropped.
private let statusRunning = """
{
  "Version": "1.106.4-t88274021a-g0d21e28df",
  "TUN": true,
  "BackendState": "Running",
  "HaveNodeKey": true,
  "AuthURL": "",
  "TailscaleIPs": ["100.64.0.10", "fd7a:115c:a1e0::10"],
  "Self": {
    "ID": "nEXAMPLE11CNTRL",
    "HostName": "Example MacBook Pro",
    "DNSName": "example-mac.tail0000.ts.net.",
    "OS": "macOS",
    "TailscaleIPs": ["100.64.0.10", "fd7a:115c:a1e0::10"],
    "Online": true
  },
  "Health": [],
  "MagicDNSSuffix": "tail0000.ts.net",
  "CertDomains": ["example-mac.tail0000.ts.net"]
}
"""

private let statusNeedsLogin = """
{"Version":"1.106.4","BackendState":"NeedsLogin","AuthURL":"","Self":{"DNSName":"","OS":"macOS"},"Health":[]}
"""

/// `tailscale serve status --json` recorded 2026-12-20 on the Mac: :443 proxies to a local port.
private let serveRecorded = """
{
  "TCP": {
    "443": {
      "HTTPS": true
    }
  },
  "Web": {
    "example-mac.tail0000.ts.net:443": {
      "Handlers": {
        "/": {
          "Proxy": "http://127.0.0.1:7890"
        }
      }
    }
  }
}
"""

@Suite("Tailscale adapter")
struct TailscaleTests {
    // MARK: status

    @Test func statusRunningDropsTrailingDot() {
        let s = TailscaleParse.status(statusRunning)
        #expect(s.backend == .running)
        #expect(s.dnsName == "example-mac.tail0000.ts.net")
    }

    @Test func statusNeedsLoginHasNoName() {
        let s = TailscaleParse.status(statusNeedsLogin)
        #expect(s.backend == .needsLogin)
        #expect(s.dnsName == nil)
    }

    @Test func statusOtherStates() {
        #expect(TailscaleParse.status(#"{"BackendState":"Stopped"}"#).backend == .stopped)
        #expect(TailscaleParse.status(#"{"BackendState":"Starting"}"#).backend == nil)
        #expect(TailscaleParse.status(#"{"BackendState":"NeedsMachineAuth"}"#).backend == nil)
        let garbage = TailscaleParse.status("failed to connect to local tailscaled")
        #expect(garbage.backend == nil && garbage.dnsName == nil)
    }

    // MARK: serve

    @Test func serveRecordedIsOursOnlyForOurPort() {
        #expect(TailscaleParse.serve(serveRecorded, webPort: 7890) == .ours)
        #expect(TailscaleParse.serve(serveRecorded, webPort: 8420) == .foreign)
    }

    @Test func serveEmptyIsAbsent() {
        #expect(TailscaleParse.serve("{}", webPort: 8420) == .absent)
        #expect(TailscaleParse.serve("\n", webPort: 8420) == .absent)
        // Another port is served, nothing on :443.
        let other = #"{"TCP":{"8443":{"HTTPS":true}},"Web":{"h.ts.net:8443":{"Handlers":{"/":{"Proxy":"http://127.0.0.1:9"}}}}}"#
        #expect(TailscaleParse.serve(other, webPort: 8420) == .absent)
    }

    @Test func serveOtherConfigsAreForeign() {
        let tcpForward = #"{"TCP":{"443":{"TCPForward":"127.0.0.1:8420"}}}"#
        let tcpOnly = #"{"TCP":{"443":{"HTTPS":true}}}"#
        let extraPath = #"{"TCP":{"443":{"HTTPS":true}},"Web":{"h.ts.net:443":{"Handlers":{"/":{"Proxy":"http://127.0.0.1:8420"},"/x":{"Proxy":"http://127.0.0.1:9"}}}}}"#
        let otherRoot = #"{"TCP":{"443":{"HTTPS":true}},"Web":{"h.ts.net:443":{"Handlers":{"/":{"Path":"/tmp"}}}}}"#
        let funnel = #"{"TCP":{"443":{"HTTPS":true}},"Web":{"h.ts.net:443":{"Handlers":{"/":{"Proxy":"http://127.0.0.1:8420"}}}},"AllowFunnel":{"h.ts.net:443":true}}"#
        for text in [tcpForward, tcpOnly, extraPath, otherRoot, funnel] {
            #expect(TailscaleParse.serve(text, webPort: 8420) == .foreign, "\(text)")
        }
    }

    @Test func serveUnreadableIsNil() {
        #expect(TailscaleParse.serve("Access denied: serve config", webPort: 8420) == nil)
        #expect(TailscaleParse.serve("[]", webPort: 8420) == nil)
    }

    // MARK: adapter

    private let app = Tailscale.binaries[0]
    private let brew = Tailscale.binaries[1]

    private func adapter(found: Set<String>, owner: UInt32? = 501, run: @escaping Tailscale.Runner) -> Tailscale {
        Tailscale(ownerUID: owner, webPort: 8420, isExecutable: { found.contains($0) }, run: run)
    }

    @Test func notInstalled() {
        let t = adapter(found: []) { _, _, _ in Issue.record("must not run"); return .notStarted }
        #expect(t.facts() == TailscaleFacts(installed: false, backend: nil, dnsName: nil, serve: nil))
        #expect(throws: TailscaleError.notInstalled) { try t.openServe(toLocalPort: 8420) }
        #expect(throws: TailscaleError.notInstalled) { try t.closeServe() }
    }

    @Test func appBuildPreferredOverCLIBuild() {
        #expect(adapter(found: [app, brew]) { _, _, _ in .notStarted }.binary() == app)
        #expect(adapter(found: [brew]) { _, _, _ in .notStarted }.binary() == brew)
        #expect(adapter(found: ["/usr/local/bin/tailscale"]) { _, _, _ in .notStarted }.binary() == "/usr/local/bin/tailscale")
    }

    @Test func factsFromBothReads() {
        let calls = Recorder()
        let t = adapter(found: [brew]) { path, args, _ in
            calls.add(path, args)
            return .exited(status: 0, stdout: args == ["status", "--json"] ? statusRunning : "{}", stderr: "")
        }
        #expect(t.facts() == TailscaleFacts(installed: true, backend: .running,
                                            dnsName: "example-mac.tail0000.ts.net", serve: .absent))
        #expect(calls.all.map(\.1) == [["status", "--json"], ["serve", "status", "--json"]])
        #expect(calls.all.allSatisfy { $0.0 == brew })
    }

    @Test func failedReadsAreNil() {
        let t = adapter(found: [brew]) { _, _, _ in .exited(status: 1, stdout: "", stderr: "boom") }
        #expect(t.facts() == TailscaleFacts(installed: true, backend: nil, dnsName: nil, serve: nil,
                                            readFailure: "`tailscale status --json` failed: boom"))
        let slow = adapter(found: [brew]) { _, _, _ in .timedOut }
        #expect(slow.facts() == TailscaleFacts(installed: true, backend: nil, dnsName: nil, serve: nil,
                                               readFailure: "`tailscale status --json` did not answer within 5 s"))
        // Only the serve read fails: the status facts stay, the failure names the serve read.
        let half = adapter(found: [brew]) { _, args, _ in
            args.contains("serve") ? .timedOut : .exited(status: 0, stdout: statusRunning, stderr: "")
        }
        #expect(half.facts() == TailscaleFacts(installed: true, backend: .running, dnsName: "example-mac.tail0000.ts.net",
                                               serve: nil, readFailure: "`tailscale serve status --json` did not answer within 5 s"))
    }

    @Test func openAndCloseServeCommands() throws {
        let calls = Recorder()
        let t = adapter(found: [app]) { path, args, _ in calls.add(path, args); return .exited(status: 0, stdout: "", stderr: "") }
        try t.openServe(toLocalPort: 8420)
        try t.closeServe()
        #expect(calls.all.map(\.1) == [["serve", "--bg", "--https=443", "http://127.0.0.1:8420"],
                                       ["serve", "--https=443", "off"]])
    }

    @Test func accessErrorRetriedAsOwnerWithinOneDeadline() throws {
        let calls = Recorder()
        let deadlines = Recorder()
        let t = adapter(found: [app]) { path, args, deadline in
            calls.add(path, args)
            deadlines.add("", [String(deadline.timeIntervalSince1970)])
            if path == "/bin/launchctl" { return .exited(status: 0, stdout: "{}", stderr: "") }
            return .exited(status: 1, stdout: "", stderr: "Access denied: serve config denied")
        }
        #expect(TailscaleParse.serve(try t.call(app, ["serve", "status", "--json"]), webPort: 8420) == .absent)
        #expect(calls.all.map(\.0) == [app, "/bin/launchctl"])
        #expect(calls.all[1].1 == ["asuser", "501", app, "serve", "status", "--json"])
        // One time limit covers both attempts.
        #expect(Set(deadlines.all.map(\.1)).count == 1)
    }

    @Test func otherFailureNotRetried() {
        let calls = Recorder()
        let t = adapter(found: [app]) { path, args, _ in
            calls.add(path, args)
            return .exited(status: 1, stdout: "", stderr: "invalid argument\n")
        }
        #expect(throws: TailscaleError.failed(command: "serve --https=443 off", message: "invalid argument")) {
            try t.closeServe()
        }
        #expect(calls.all.count == 1)
    }

    @Test func noOwnerNoRetry() {
        let calls = Recorder()
        let t = adapter(found: [app], owner: nil) { path, args, _ in
            calls.add(path, args)
            return .exited(status: 1, stdout: "", stderr: "permission denied")
        }
        #expect(throws: TailscaleError.self) { try t.closeServe() }
        #expect(calls.all.count == 1)
    }

    @Test func timeoutIsAFailure() {
        let t = adapter(found: [app]) { _, _, _ in .timedOut }
        #expect(throws: TailscaleError.timedOut(command: "serve --bg --https=443 http://127.0.0.1:8420")) {
            try t.openServe(toLocalPort: 8420)
        }
        #expect(TailscaleError.timedOut(command: "serve --https=443 off").description
                == "`tailscale serve --https=443 off` did not answer within 5 s")
    }

    // MARK: real runner

    /// Read-only check against the Tailscale installed on this Mac; run with `HEADLESS_LIVE_TAILSCALE=1`.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["HEADLESS_LIVE_TAILSCALE"] == "1"))
    func liveFacts() {
        let f = Tailscale(ownerUID: getuid(), webPort: 8420).facts()
        print("live facts: \(f)")
        #expect(f.installed)
        #expect(f.backend != nil)
        #expect(f.serve != nil)
    }

    @Test func runToolCapturesOutputAndStatus() {
        let far = Date().addingTimeInterval(5)
        #expect(Tailscale.runTool("/bin/sh", ["-c", "echo out; echo err >&2; exit 3"], far)
                == .exited(status: 3, stdout: "out\n", stderr: "err\n"))
        #expect(Tailscale.runTool("/bin/sleep", ["5"], Date().addingTimeInterval(0.2)) == .timedOut)
        #expect(Tailscale.runTool("/nonexistent/tailscale", [], far) == .notStarted)
    }

    @Test func runToolMakesTheAppBinaryActAsCLI() {
        let r = Tailscale.runTool("/bin/sh", ["-c", "printf %s \"$TAILSCALE_BE_CLI\""], Date().addingTimeInterval(5))
        #expect(r == .exited(status: 0, stdout: "1", stderr: ""))
    }
}

/// Thread-safe call log for runner closures.
private final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var calls: [(String, [String])] = []
    func add(_ path: String, _ args: [String]) { lock.lock(); calls.append((path, args)); lock.unlock() }
    var all: [(String, [String])] { lock.lock(); defer { lock.unlock() }; return calls }
}
