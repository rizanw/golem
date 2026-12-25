import Foundation

/// What the daemon learned from `tailscale status --json` and `tailscale serve status --json`.
public struct TailscaleFacts: Equatable, Sendable {
    /// Tailscale's `BackendState`, reduced to the three states the rules care about.
    public enum Backend: String, Equatable, Sendable {
        case running, needsLogin, stopped
    }

    /// Who owns the HTTPS handler on :443 of this Mac's tailnet name.
    public enum Serve: String, Equatable, Sendable {
        /// Our proxy to the web console.
        case ours
        /// No handler on :443.
        case absent
        /// Something else is served on :443; it is left alone.
        case foreign
    }

    public var installed: Bool
    /// nil when the state could not be read.
    public var backend: Backend?
    /// `Self.DNSName` without the trailing dot; nil when not known.
    public var dnsName: String?
    /// nil when the serve status could not be read.
    public var serve: Serve?
    /// The first `status` or `serve status` read that failed or timed out; nil when both answered.
    /// It does not change `missingItems`; the daemon's controller and remote access service check it first.
    public var readFailure: String?

    public init(installed: Bool, backend: Backend?, dnsName: String?, serve: Serve?, readFailure: String? = nil) {
        self.installed = installed
        self.backend = backend
        self.dnsName = dnsName
        self.serve = serve
        self.readFailure = readFailure
    }
}

/// A blocking gap that keeps remote access from turning on. Case order is the order gaps are reported in.
public enum RemoteGap: String, Codable, CaseIterable, Equatable, Sendable {
    case tailscaleNotInstalled = "tailscale_not_installed"
    case notSignedIn = "not_signed_in"
    case notConnected = "not_connected"

    /// The owner's next step for this gap. Every step can be done over SSH.
    public var nextStep: String {
        switch self {
        case .tailscaleNotInstalled:
            return "install Tailscale (`brew install tailscale`, then `sudo tailscaled install-system-daemon`), "
                + "or the app; the app needs Screen Sharing once to approve its system extension"
        case .notSignedIn:
            return "run `tailscale up` and open the printed link on another device"
        case .notConnected:
            return "run `tailscale up`"
        }
    }
}

/// Remote access as shown in the status report and web console.
public struct RemoteAccessStatus: Equatable, Sendable {
    public var on: Bool
    public var sshReachable: Bool
    public var webReachable: Bool
    public var reason: String?
    public var webConsoleURL: String?
    public var sshHost: String?

    public init(on: Bool, sshReachable: Bool, webReachable: Bool,
                reason: String?, webConsoleURL: String?, sshHost: String?) {
        self.on = on
        self.sshReachable = sshReachable
        self.webReachable = webReachable
        self.reason = reason
        self.webConsoleURL = webConsoleURL
        self.sshHost = sshHost
    }
}

/// The port the web console listens on, and the one `tailscale serve` forwards to.
public let webConsolePort: UInt16 = 8420

public enum RemoteReason {
    public static let serveUnreadable = "could not read Tailscale serve status"
    public static let serveForeign = "port 443 on this Mac's tailnet name already serves something else"
    public static let noOwnerPassword = "Web console is off; set a password with `golem password`"
    public static let serveNotPublished = "Web console address is not published yet; retrying"
}

/// The items that keep remote access from working, in `RemoteGap` case order.
/// Not installed yields only `tailscale_not_installed`.
public func missingItems(_ f: TailscaleFacts) -> [RemoteGap] {
    guard f.installed else { return [.tailscaleNotInstalled] }
    var gaps: [RemoteGap] = []
    if f.backend == .needsLogin { gaps.append(.notSignedIn) }
    if f.backend != .running || f.dnsName == nil { gaps.append(.notConnected) }
    return gaps
}

/// The status shown for remote access. `webConsoleEnabled` is false while
/// the web console has no owner password; `failure` is the last `tailscale` or `pfctl` error.
public func remoteStatus(on: Bool, facts: TailscaleFacts, webConsoleEnabled: Bool,
                         failure: String?) -> RemoteAccessStatus {
    let missing = missingItems(facts)
    let sshReachable = on && missing.isEmpty && failure == nil
    let webReachable = sshReachable && webConsoleEnabled && facts.serve == .ours
    let host = sshReachable ? facts.dnsName : nil
    let url = webReachable ? facts.dnsName.map { "https://\($0)/" } : nil

    var reason: String?
    if let failure {
        reason = failure
    } else if on && !(sshReachable && webReachable) {
        if let first = missing.first {
            reason = first.nextStep
        } else if facts.serve == nil {
            reason = RemoteReason.serveUnreadable
        } else if facts.serve == .foreign {
            reason = RemoteReason.serveForeign
        } else if !webConsoleEnabled {
            reason = RemoteReason.noOwnerPassword
        } else {
            reason = RemoteReason.serveNotPublished
        }
    }
    return RemoteAccessStatus(on: on, sshReachable: sshReachable, webReachable: webReachable,
                              reason: reason, webConsoleURL: url, sshHost: host)
}

/// One step the daemon takes to bring the pf anchor and Tailscale serve in line with the remote access setting.
public enum TunnelStep: Equatable, Sendable {
    /// Load `pfRules(open:)` into the Golem pf anchor.
    case loadRules(open: Bool)
    /// Publish the web console on :443 of this Mac's tailnet name.
    case openServe
    /// Remove our :443 handler.
    case closeServe
}

/// The steps that make the pf anchor and Tailscale serve match `desired`. Rules are always loaded,
/// whatever the missing items, so a later Tailscale install starts closed. A `.foreign` or nil serve is
/// never touched.
public func remotePlan(desired: Bool, facts: TailscaleFacts, webConsoleEnabled: Bool) -> [TunnelStep] {
    if desired && missingItems(facts).isEmpty {
        var steps: [TunnelStep] = [.loadRules(open: true)]
        if webConsoleEnabled && facts.serve == .absent { steps.append(.openServe) }
        if !webConsoleEnabled && facts.serve == .ours { steps.append(.closeServe) }
        return steps
    }
    var steps: [TunnelStep] = [.loadRules(open: false)]
    if facts.serve == .ours { steps.append(.closeServe) }
    return steps
}

/// The pf anchor under `com.apple/*`, which the stock `/etc/pf.conf` already evaluates.
public let pfAnchor = "com.apple/250.Golem"

/// The anchor's rules. Closed refuses new remote-login connections from tailnet
/// addresses; established sessions are not cut. Open is an empty anchor.
public func pfRules(open: Bool) -> String {
    open ? "" : "block in quick proto tcp from { 100.64.0.0/10, fd7a:115c:a1e0::/48 } to any port 22 flags S/SA\n"
}

/// True for a Tailscale peer address: 100.64.0.0/10, its IPv4-mapped form `::ffff:100.64.0.0/106`, or
/// fd7a:115c:a1e0::/48. Accepts brackets and a `%zone` suffix; anything that does
/// not parse is not a tailnet address.
public func isTailnetAddress(_ ip: String) -> Bool {
    var text = Substring(ip)
    if text.hasPrefix("["), text.hasSuffix("]") { text = text.dropFirst().dropLast() }
    if let zone = text.firstIndex(of: "%") { text = text[..<zone] }
    let host = String(text)

    var v4 = in_addr()
    if inet_pton(AF_INET, host, &v4) == 1 {
        return withUnsafeBytes(of: &v4) { isCGNAT($0[0], $0[1]) }
    }
    var v6 = in6_addr()
    guard inet_pton(AF_INET6, host, &v6) == 1 else { return false }
    return withUnsafeBytes(of: &v6) { b in
        if b[0] == 0xfd, b[1] == 0x7a, b[2] == 0x11, b[3] == 0x5c, b[4] == 0xa1, b[5] == 0xe0 { return true }
        let mapped = (0..<10).allSatisfy { b[$0] == 0 } && b[10] == 0xff && b[11] == 0xff
        return mapped && isCGNAT(b[12], b[13])
    }
}

/// 100.64.0.0/10: first octet 100, top two bits of the second octet `01`.
private func isCGNAT(_ a: UInt8, _ b: UInt8) -> Bool {
    a == 100 && b & 0xC0 == 0x40
}
