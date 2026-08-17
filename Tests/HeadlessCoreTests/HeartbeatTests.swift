import Foundation
import Testing
@testable import HeadlessCore

private let hostChars = Array("abcdefghijklmnopqrstuvwxyz")
/// Disjoint from `hostChars`, so no other part can contain the host by chance.
private let partChars = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
private let urlChars = Array("abcXYZ019-._~:/?#[]@!$&'()*+,;=% \t") + ["é", "🙂"]

private func word(_ chars: [Character], _ n: ClosedRange<Int>, _ g: inout SeededRandom) -> String {
    String((0..<Int.random(in: n, using: &g)).map { _ in chars.randomElement(using: &g)! })
}

private func randomHost(_ g: inout SeededRandom) -> String {
    (0..<Int.random(in: 1...3, using: &g)).map { _ in word(hostChars, 1...8, &g) }.joined(separator: ".")
}

private func randomScheme(_ g: inout SeededRandom) -> String {
    ["http", "HTTP", "Https", "https", "ftp", "file", "ws", "mailto", "", "htp", "httpx"].randomElement(using: &g)!
}

/// Mostly well-formed URLs with random schemes, plus noise, with optional surrounding whitespace.
private func randomInput(_ g: inout SeededRandom) -> String {
    let pad = [" ", "\n", "\t", ""]
    let core: String = switch Int.random(in: 0..<3, using: &g) {
    case 0: word(urlChars, 0...30, &g)
    case 1: "\(randomScheme(&g))://\(randomHost(&g))/\(word(urlChars, 0...12, &g))"
    default: "\(randomScheme(&g))://\(Bool.random(using: &g) ? randomHost(&g) : "")\(word(urlChars, 0...6, &g))"
    }
    return pad.randomElement(using: &g)! + core + pad.randomElement(using: &g)!
}

private let refusals: Set<CommandError> = [.heartbeatNotHTTP, .heartbeatNoHost, .heartbeatHasSpaces, .heartbeatNotRoundTrip]

@Suite("Accepted URLs are sent unchanged")
struct HeartbeatAcceptedTests {
    @Test(arguments: propertySeeds)
    func acceptedEqualsTrimmedInputAndRoundTrips(seed: UInt64) {
        var g = SeededRandom(seed: seed)
        var accepted = 0
        for _ in 0..<propertyIterations {
            let raw = randomInput(&g)
            switch HeartbeatURL.validate(raw) {
            case .success(let stored):
                accepted += 1
                #expect(stored == raw.trimmingCharacters(in: .whitespacesAndNewlines))
                #expect(URL(string: stored)!.absoluteString == stored)
            case .failure(let e):
                #expect(refusals.contains(e))
            }
        }
        #expect(accepted > 0)
    }

    @Test(arguments: ["https://hc-ping.com/0f6c2d1e-uuid", "http://kuma.lan:3001/api/push/AbC?status=up&msg=OK",
                      "HTTPS://Example.COM/path", "  https://hc-ping.com/x\n", "http://[::1]:8080/p", "http://h"])
    func acceptsValidURLs(raw: String) {
        #expect(HeartbeatURL.validate(raw) == .success(raw.trimmingCharacters(in: .whitespacesAndNewlines)))
    }
}

@Suite("Only http and https pass")
struct HeartbeatRefusalTests {
    @Test(arguments: propertySeeds)
    func nonHTTPOrHostlessIsRefusedWithItsFixedText(seed: UInt64) {
        var g = SeededRandom(seed: seed)
        for _ in 0..<propertyIterations {
            let scheme = randomScheme(&g)
            let host = Bool.random(using: &g) ? randomHost(&g) : ""
            let raw = "\(scheme)://\(host)/\(word(partChars, 0...8, &g))"
            let isHTTP = ["http", "https"].contains(scheme.lowercased())
            guard !isHTTP || host.isEmpty else { continue }
            guard case .failure(let e) = HeartbeatURL.validate(raw) else {
                Issue.record("accepted \(raw)")
                continue
            }
            #expect(refusals.contains(e))
            #expect(e == (isHTTP ? .heartbeatNoHost : .heartbeatNotHTTP))
            #expect(e.heartbeatReason == Self.table[e])
            #expect(!(e.heartbeatMessage ?? "").contains(raw))
        }
    }

    static let table: [CommandError: String] = [
        .heartbeatNotHTTP: "must start with http:// or https://",
        .heartbeatNoHost: "must include a host name",
        .heartbeatHasSpaces: "must not contain spaces",
        .heartbeatNotRoundTrip: "is not a valid URL",
        .heartbeatOff: "Heartbeat is off",
    ]

    @Test(arguments: [
        ("ftp://example.com/x", CommandError.heartbeatNotHTTP), ("hc-ping.com/abc", .heartbeatNotHTTP),
        ("", .heartbeatNotHTTP), ("http:example.com", .heartbeatNotHTTP), ("httpx://h.com", .heartbeatNotHTTP),
        ("http://", .heartbeatNoHost), ("https:///path", .heartbeatNoHost), ("http://:80/x", .heartbeatNoHost),
        ("http://a b.com/x", .heartbeatHasSpaces), ("https://h.com/a\tb", .heartbeatHasSpaces),
        ("https://h.com/ä", .heartbeatNotRoundTrip), ("https://h.com/%zz", .heartbeatNotRoundTrip),
    ])
    func examples(raw: String, expected: CommandError) {
        #expect(HeartbeatURL.validate(raw) == .failure(expected))
    }

    @Test func wireNamesAndTexts() throws {
        let wire: [CommandError: String] = [
            .heartbeatNotHTTP: "heartbeat_not_http", .heartbeatNoHost: "heartbeat_no_host",
            .heartbeatHasSpaces: "heartbeat_has_spaces", .heartbeatNotRoundTrip: "heartbeat_not_round_trip",
            .heartbeatOff: "heartbeat_off",
        ]
        for (e, name) in wire {
            #expect(e.rawValue == name)
            #expect(e.heartbeatReason == Self.table[e])
            let line = try WireJSON.encoder().encode(Response.error(.command(e)))
            #expect(try WireJSON.decode(Response.self, from: line) == .error(.command(e)))
        }
        #expect(CommandError.heartbeatNoHost.heartbeatMessage == "Heartbeat URL must include a host name")
        #expect(CommandError.heartbeatOff.heartbeatMessage == "Heartbeat is off")
        #expect(CommandError.thresholdOutOfRange.heartbeatReason == nil)
    }
}

@Suite("The mask hides everything but the host")
struct HeartbeatMaskTests {
    @Test(arguments: propertySeeds)
    func maskIsExactlyTheHost(seed: UInt64) {
        var g = SeededRandom(seed: seed)
        for _ in 0..<propertyIterations {
            let host = randomHost(&g)
            let user = word(partChars, 1...8, &g), pass = word(partChars, 0...8, &g)
            let port = String(Int.random(in: 1...65535, using: &g))
            let path = word(partChars, 0...10, &g), query = word(partChars, 1...10, &g)
            let fragment = word(partChars, 1...10, &g)
            var url = Bool.random(using: &g) ? "https://" : "http://"
            let parts: [String?] = [
                Bool.random(using: &g) ? user + (pass.isEmpty ? "" : ":" + pass) + "@" : nil,
                host,
                Bool.random(using: &g) ? ":" + port : nil,
                Bool.random(using: &g) ? "/" + path : nil,
                Bool.random(using: &g) ? "?" + query : nil,
                Bool.random(using: &g) ? "#" + fragment : nil,
            ]
            url += parts.compactMap { $0 }.joined()
            let masked = HeartbeatURL.mask(url)
            #expect(masked == host)
            for secret in [user, pass, path, query, fragment] where !secret.isEmpty {
                #expect(!masked.contains(secret))
            }
            #expect(!masked.contains(":") && !masked.contains("/"))
        }
    }

    @Test(arguments: [
        ("https://hc-ping.com/0f6c2d1e", "hc-ping.com"), ("http://u:secret@kuma.lan:3001/api/push/X?s=up#f", "kuma.lan"),
        ("", "(hidden)"), ("not a url", "(hidden)"), ("http://", "(hidden)"), ("hc-ping.com/abc", "(hidden)"),
    ])
    func examples(url: String, expected: String) {
        #expect(HeartbeatURL.mask(url) == expected)
    }
}

@Suite("Heartbeat test result text")
struct HeartbeatTestResultTextTests {
    @Test func everyOutcomeHasItsFixedText() {
        #expect(HeartbeatTestResult.success(status: 200).message == "Heartbeat sent: the service answered 200")
        #expect(HeartbeatTestResult.httpStatus(404).message == "HTTP 404")
        #expect(HeartbeatTestResult.redirectRefused(status: 302).message == "redirect not followed (HTTP 302)")
        #expect(HeartbeatTestResult.timedOut.message == "timed out after 30 s")
        #expect(HeartbeatTestResult.failed.message == "could not reach the service")
        #expect(HeartbeatTestResult.abandoned.message == "the Heartbeat_URL changed or was cleared; test abandoned")
        #expect(HeartbeatTestResult.success(status: 204).succeeded)
        #expect(!HeartbeatTestResult.httpStatus(500).succeeded)
    }
}
