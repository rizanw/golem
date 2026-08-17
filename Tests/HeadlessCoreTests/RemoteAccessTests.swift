import Foundation
import Testing
@testable import HeadlessCore

private func randomFacts(_ g: inout SeededRandom) -> TailscaleFacts {
    let backends: [TailscaleFacts.Backend?] = [.running, .needsLogin, .stopped, nil]
    let serves: [TailscaleFacts.Serve?] = [.ours, .absent, .foreign, nil]
    return TailscaleFacts(
        installed: Bool.random(using: &g),
        backend: backends.randomElement(using: &g)!,
        dnsName: (["mac.tail1234.ts.net", nil] as [String?]).randomElement(using: &g)!,
        serve: serves.randomElement(using: &g)!
    )
}

private let connected = TailscaleFacts(installed: true, backend: .running, dnsName: "mac.tail1234.ts.net", serve: .ours)

@Suite("Missing items are named exactly")
struct RemoteMissingItemsTests {
    @Test(arguments: propertySeeds)
    func followsMapping(seed: UInt64) {
        var g = SeededRandom(seed: seed)
        for _ in 0..<propertyIterations {
            let f = randomFacts(&g)
            let gaps = missingItems(f)
            #expect(gaps.isEmpty == (f.installed && f.backend == .running && f.dnsName != nil))
            if !f.installed {
                #expect(gaps == [.tailscaleNotInstalled])
                continue
            }
            var expected: [RemoteGap] = []
            if f.backend == .needsLogin { expected.append(.notSignedIn) }
            if f.backend == .stopped || f.backend == nil || f.backend == .needsLogin || f.dnsName == nil {
                expected.append(.notConnected)
            }
            #expect(gaps == expected)
            // Gaps come in `RemoteGap.allCases` order.
            #expect(gaps == RemoteGap.allCases.filter(gaps.contains))
        }
    }

    @Test func examples() {
        #expect(missingItems(TailscaleFacts(installed: false, backend: .running, dnsName: "x", serve: .ours))
            == [.tailscaleNotInstalled])
        #expect(missingItems(TailscaleFacts(installed: true, backend: .needsLogin, dnsName: nil, serve: nil))
            == [.notSignedIn, .notConnected])
        #expect(missingItems(TailscaleFacts(installed: true, backend: .stopped, dnsName: "x", serve: .absent))
            == [.notConnected])
        #expect(missingItems(TailscaleFacts(installed: true, backend: .running, dnsName: nil, serve: .absent))
            == [.notConnected])
        #expect(missingItems(connected).isEmpty)
    }

    @Test func wireNamesAndHints() {
        #expect(RemoteGap.allCases.map(\.rawValue) == ["tailscale_not_installed", "not_signed_in", "not_connected"])
        #expect(RemoteGap.notConnected.nextStep == "run `tailscale up`")
        #expect(RemoteGap.notSignedIn.nextStep == "run `tailscale up` and open the printed link on another device")
        #expect(RemoteGap.tailscaleNotInstalled.nextStep.contains("brew install tailscale"))
        #expect(RemoteGap.tailscaleNotInstalled.nextStep.contains("sudo tailscaled install-system-daemon"))
    }
}

@Suite("Status is consistent")
struct RemoteStatusTests {
    @Test(arguments: propertySeeds)
    func consistent(seed: UInt64) {
        var g = SeededRandom(seed: seed)
        for _ in 0..<propertyIterations {
            let on = Bool.random(using: &g)
            let f = randomFacts(&g)
            let web = Bool.random(using: &g)
            let failure = (["pfctl: timed out after 5 s", nil] as [String?]).randomElement(using: &g)!
            let s = remoteStatus(on: on, facts: f, webConsoleEnabled: web, failure: failure)
            let missing = missingItems(f)

            #expect(s.on == on)
            if s.sshReachable { #expect(on && missing.isEmpty && failure == nil) }
            if s.webReachable { #expect(s.sshReachable && web && f.serve == .ours) }
            #expect(s.sshReachable == (on && missing.isEmpty && failure == nil))
            #expect(s.webReachable == (s.sshReachable && web && f.serve == .ours))
            #expect((s.sshHost != nil) == s.sshReachable)
            #expect((s.webConsoleURL != nil) == s.webReachable)
            if s.sshReachable { #expect(s.sshHost == f.dnsName) }
            if s.webReachable { #expect(s.webConsoleURL == "https://\(f.dnsName!)/") }

            if on && !(s.sshReachable && s.webReachable) { #expect(s.reason != nil) }
            if !on && failure == nil { #expect(s.reason == nil) }
            if let failure { #expect(s.reason == failure) }
            if on && failure == nil, let first = missing.first { #expect(s.reason == first.nextStep) }
        }
    }

    @Test func reachable() {
        let s = remoteStatus(on: true, facts: connected, webConsoleEnabled: true, failure: nil)
        #expect(s == RemoteAccessStatus(on: true, sshReachable: true, webReachable: true, reason: nil,
                                        webConsoleURL: "https://mac.tail1234.ts.net/", sshHost: "mac.tail1234.ts.net"))
    }

    @Test func offIsQuiet() {
        let s = remoteStatus(on: false, facts: connected, webConsoleEnabled: true, failure: nil)
        #expect(s == RemoteAccessStatus(on: false, sshReachable: false, webReachable: false, reason: nil,
                                        webConsoleURL: nil, sshHost: nil))
        let notInstalled = TailscaleFacts(installed: false, backend: nil, dnsName: nil, serve: nil)
        #expect(remoteStatus(on: false, facts: notInstalled, webConsoleEnabled: false, failure: nil).reason == nil)
    }

    @Test func failureShowsEvenWhenOff() {
        let msg = "remote login over Tailscale may not be blocked"
        #expect(remoteStatus(on: false, facts: connected, webConsoleEnabled: true, failure: msg).reason == msg)
    }

    @Test func reasonOrderFirstWins() {
        func reason(_ f: TailscaleFacts, web: Bool = true, failure: String? = nil) -> String? {
            remoteStatus(on: true, facts: f, webConsoleEnabled: web, failure: failure).reason
        }
        var f = connected
        // Failure beats everything.
        f.backend = .needsLogin
        #expect(reason(f, failure: "tailscale: timed out") == "tailscale: timed out")
        // First missing item next.
        #expect(reason(f) == RemoteGap.notSignedIn.nextStep)
        f.backend = .running
        // Unreadable serve beats foreign, password and absent.
        f.serve = nil
        #expect(reason(f, web: false) == "could not read Tailscale serve status")
        f.serve = .foreign
        #expect(reason(f, web: false) == "port 443 on this Mac's tailnet name already serves something else")
        f.serve = .absent
        #expect(reason(f, web: false) == "Web_Console is off; set a password with `headless password`")
        #expect(reason(f) == "Web_Console address is not published yet; retrying")
        f.serve = .ours
        #expect(reason(f, web: false) == "Web_Console is off; set a password with `headless password`")
    }

    @Test func foreignServeKeepsSSHReachable() {
        var f = connected
        f.serve = .foreign
        let s = remoteStatus(on: true, facts: f, webConsoleEnabled: true, failure: nil)
        #expect(s.sshReachable && !s.webReachable)
        #expect(s.sshHost == "mac.tail1234.ts.net")
        #expect(s.webConsoleURL == nil)
    }
}

/// Applies steps to the facts the way the real Tailscale would.
private func applied(_ steps: [TunnelStep], to f: TailscaleFacts) -> TailscaleFacts {
    var f = f
    for step in steps {
        switch step {
        case .loadRules: break
        case .openServe: if f.serve == .absent { f.serve = .ours }
        case .closeServe: if f.serve == .ours { f.serve = .absent }
        }
    }
    return f
}

@Suite("Off never opens anything")
struct RemotePlanOffTests {
    @Test(arguments: propertySeeds)
    func offNeverOpens(seed: UInt64) {
        var g = SeededRandom(seed: seed)
        for _ in 0..<propertyIterations {
            let f = randomFacts(&g)
            let plan = remotePlan(desired: false, facts: f, webConsoleEnabled: Bool.random(using: &g))
            #expect(plan.contains(.loadRules(open: false)))
            #expect(!plan.contains(.loadRules(open: true)))
            #expect(!plan.contains(.openServe))
            #expect(plan.contains(.closeServe) == (f.serve == .ours))
        }
    }
}

@Suite("Reconcile converges")
struct RemotePlanConvergesTests {
    @Test(arguments: propertySeeds)
    func converges(seed: UInt64) {
        var g = SeededRandom(seed: seed)
        for _ in 0..<propertyIterations {
            let desired = Bool.random(using: &g)
            let web = Bool.random(using: &g)
            let f = randomFacts(&g)
            let first = remotePlan(desired: desired, facts: f, webConsoleEnabled: web)
            guard case .loadRules(let open) = first.first else {
                Issue.record("plan must start with loadRules: \(first)")
                continue
            }
            let after = applied(first, to: f)
            #expect(remotePlan(desired: desired, facts: after, webConsoleEnabled: web) == [.loadRules(open: open)])
            if f.serve == .foreign || f.serve == nil { #expect(after.serve == f.serve) }
        }
    }
}

@Suite("remotePlan examples and pf rules")
struct RemotePlanExampleTests {
    private func facts(_ serve: TailscaleFacts.Serve?) -> TailscaleFacts {
        TailscaleFacts(installed: true, backend: .running, dnsName: "mac.tail1234.ts.net", serve: serve)
    }

    @Test func onWithWebConsole() {
        #expect(remotePlan(desired: true, facts: facts(.ours), webConsoleEnabled: true) == [.loadRules(open: true)])
        #expect(remotePlan(desired: true, facts: facts(.absent), webConsoleEnabled: true)
            == [.loadRules(open: true), .openServe])
        #expect(remotePlan(desired: true, facts: facts(.foreign), webConsoleEnabled: true) == [.loadRules(open: true)])
        #expect(remotePlan(desired: true, facts: facts(nil), webConsoleEnabled: true) == [.loadRules(open: true)])
    }

    @Test func onWithWebConsoleDisabled() {
        #expect(remotePlan(desired: true, facts: facts(.ours), webConsoleEnabled: false)
            == [.loadRules(open: true), .closeServe])
        #expect(remotePlan(desired: true, facts: facts(.absent), webConsoleEnabled: false) == [.loadRules(open: true)])
        #expect(remotePlan(desired: true, facts: facts(.foreign), webConsoleEnabled: false) == [.loadRules(open: true)])
        #expect(remotePlan(desired: true, facts: facts(nil), webConsoleEnabled: false) == [.loadRules(open: true)])
    }

    @Test func off() {
        #expect(remotePlan(desired: false, facts: facts(.ours), webConsoleEnabled: true)
            == [.loadRules(open: false), .closeServe])
        #expect(remotePlan(desired: false, facts: facts(.absent), webConsoleEnabled: true) == [.loadRules(open: false)])
        #expect(remotePlan(desired: false, facts: facts(.foreign), webConsoleEnabled: true) == [.loadRules(open: false)])
        #expect(remotePlan(desired: false, facts: facts(nil), webConsoleEnabled: true) == [.loadRules(open: false)])
    }

    @Test func onWithMissingItemsStaysClosed() {
        var f = facts(.ours)
        f.backend = .needsLogin
        #expect(remotePlan(desired: true, facts: f, webConsoleEnabled: true) == [.loadRules(open: false), .closeServe])
        let notInstalled = TailscaleFacts(installed: false, backend: nil, dnsName: nil, serve: nil)
        #expect(remotePlan(desired: true, facts: notInstalled, webConsoleEnabled: true) == [.loadRules(open: false)])
    }

    @Test func rules() {
        #expect(pfRules(open: true) == "")
        #expect(pfRules(open: false)
            == "block in quick proto tcp from { 100.64.0.0/10, fd7a:115c:a1e0::/48 } to any port 22 flags S/SA\n")
        #expect(pfAnchor == "com.apple/250.HeadlessMac")
    }
}

private func ntop(_ bytes: [UInt8]) -> String {
    var buf = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
    let family = bytes.count == 4 ? AF_INET : AF_INET6
    bytes.withUnsafeBytes { _ = inet_ntop(family, $0.baseAddress, &buf, socklen_t(buf.count)) }
    return String(cString: buf)
}

@Suite("Tailnet peers never reach the plain listener")
struct TailnetAddressTests {
    @Test(arguments: propertySeeds)
    func ipv4(seed: UInt64) {
        var g = SeededRandom(seed: seed)
        for _ in 0..<propertyIterations {
            var b = (0..<4).map { _ in UInt8.random(in: 0...255, using: &g) }
            // Bias half the samples towards the 100.x range so both sides of the /10 edge are hit.
            if Bool.random(using: &g) { b[0] = 100 }
            let inside = b[0] == 100 && (64...127).contains(b[1])
            let text = ntop(b)
            #expect(isTailnetAddress(text) == inside, "\(text)")
            #expect(isTailnetAddress("::ffff:\(text)") == inside, "::ffff:\(text)")
        }
    }

    @Test(arguments: propertySeeds)
    func ipv6(seed: UInt64) {
        var g = SeededRandom(seed: seed)
        let tailnet: [UInt8] = [0xfd, 0x7a, 0x11, 0x5c, 0xa1, 0xe0]
        for _ in 0..<propertyIterations {
            var b = (0..<16).map { _ in UInt8.random(in: 0...255, using: &g) }
            switch Int.random(in: 0..<3, using: &g) {
            case 0: // near the tailnet /48, sometimes off by one byte
                b.replaceSubrange(0..<6, with: tailnet)
                if Bool.random(using: &g) { b[Int.random(in: 0..<6, using: &g)] ^= 1 }
            case 1: // IPv4-mapped
                b.replaceSubrange(0..<12, with: [UInt8](repeating: 0, count: 10) + [0xff, 0xff])
                if Bool.random(using: &g) { b[12] = 100 }
            default: break
            }
            let isUlaTailnet = Array(b[0..<6]) == tailnet
            let isMapped = b[0..<10].allSatisfy { $0 == 0 } && b[10] == 0xff && b[11] == 0xff
            let inside = isUlaTailnet || (isMapped && b[12] == 100 && (64...127).contains(b[13]))
            let text = ntop(b)
            #expect(isTailnetAddress(text) == inside, "\(text)")
        }
    }

    @Test(arguments: [
        ("100.64.0.0", true), ("100.127.255.255", true), ("100.100.100.100", true),
        ("100.63.255.255", false), ("100.128.0.0", false),
        ("::ffff:100.64.0.1", true), ("::ffff:100.63.255.255", false), ("::ffff:100.128.0.0", false),
        ("fd7a:115c:a1e0::1", true), ("fd7a:115c:a1e0:ffff:ffff:ffff:ffff:ffff", true),
        ("[fd7a:115c:a1e0::1]", true), ("fd7a:115c:a1e0::1%utun4", true),
        ("fd7a:115c:a1e1::1", false), ("fd7a:115c:a1df:ffff::1", false),
        ("127.0.0.1", false), ("::1", false), ("::ffff:127.0.0.1", false),
        ("192.168.1.10", false), ("10.0.0.5", false), ("fe80::1%en0", false), ("::ffff:192.168.1.10", false),
        ("", false), ("not-an-ip", false), ("100.64.0", false),
    ])
    func edges(address: String, expected: Bool) {
        #expect(isTailnetAddress(address) == expected)
    }
}
