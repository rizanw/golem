import Foundation
import Testing
@testable import golemd

@Suite("Only a page or a redirect is a web app")
struct WebAppRuleTests {
    @Test func everyStatusAndMediaType() {
        let pages = ["text/html", "Text/HTML; charset=utf-8", " text/html ;charset=UTF-8", "application/xhtml+xml"]
        let others = [nil, "", "application/json", "text/plain; charset=utf-8", "text/htmlx", "application/xml; note=text/html"]
        for status in 100...599 {
            for type in pages { #expect(isWebApp(status: status, contentType: type)) }
            for type in others { #expect(isWebApp(status: status, contentType: type) == (300...399).contains(status), "\(status) \(type ?? "-")") }
        }
    }
}

/// Real requests to a listener in this process.
@Suite("Front page request")
struct FrontPageClientTests {
    private func ask(_ port: UInt16, timeout: TimeInterval = 5) async -> Bool {
        await withCheckedContinuation { c in FrontPageClient(timeout: timeout).ask(port: port) { c.resume(returning: $0) } }
    }

    private static let html = "Content-Type: text/html; charset=utf-8"

    static let replies: [(Listener.Reply, Bool)] = [
        (.status(200, extra: [html]), true),
        (.status(404, extra: [html]), true),
        (.status(401, extra: ["content-type:TEXT/HTML"]), true),
        (.status(302, extra: ["Location: /login"]), true),
        (.status(200, extra: ["Content-Type: application/json"]), false),
        (.status(403), false),   // AirPlay
        (.raw("-ERR unknown command 'GET'\r\n\r\n"), false),
        (.raw("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n"), false),   // cut off
        (.raw(""), false),
    ]

    @Test(arguments: replies.indices)
    func judgesTheReply(index: Int) async throws {
        let (reply, web) = Self.replies[index]
        let l = try Listener(reply)
        defer { l.stop() }
        #expect(await ask(l.port) == web, "\(reply)")
        #expect(l.requests.count == 1)   // the redirect was not followed
    }

    /// Nothing about the owner: no cookie, sign-in or language.
    @Test func sendsExactlyTheseHeaders() async throws {
        let l = try Listener(.status(200, extra: [Self.html]))
        defer { l.stop() }
        #expect(await ask(l.port))
        #expect(l.requests == ["GET / HTTP/1.1\r\nHost: localhost:\(l.port)\r\nUser-Agent: golem\r\nAccept: text/html\r\nConnection: close"])
    }

    @Test func findsAnAppOnIPv6Only() async throws {
        let l = try Listener(.status(200, extra: [Self.html]), ipv6: true)
        defer { l.stop() }
        #expect(await ask(l.port))
    }

    @Test func aSilentPortIsGivenUpOn() async throws {
        let l = try Listener(.hang)
        defer { l.stop() }
        #expect(await ask(l.port, timeout: 0.3) == false)
    }

    @Test func aClosedPortIsNoWebApp() async throws {
        let s = try openSocket(SOCK_STREAM, listen: false)
        close(s.fd)
        #expect(await ask(s.port) == false)
    }

    @Test func endlessHeadersAreGivenUpOn() async throws {
        let l = try Listener(.raw("HTTP/1.1 200 OK\r\n" + String(repeating: "X-Filler: aaaaaaaaaaaaaaaa\r\n", count: 3000) + Self.html + "\r\n\r\n"))
        defer { l.stop() }
        #expect(await ask(l.port) == false)
    }
}
