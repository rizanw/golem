import Foundation
import Network

/// Asks a port of this Mac whether a web app holds it.
protocol FrontPageAsking: Sendable {
    /// Calls `done` exactly once, on an arbitrary queue.
    func ask(port: UInt16, done: @escaping @Sendable (Bool) -> Void)
}

/// Whether a reply comes from something worth opening in a browser: a redirect, or an HTML page of any
/// status, since an app may want a sign-in or live below its front page. APIs and AirPlay answer HTTP too,
/// but not with a page.
func isWebApp(status: Int, contentType: String?) -> Bool {
    if (300..<400).contains(status) { return true }
    let media = (contentType ?? "").prefix { $0 != ";" }.trimmingCharacters(in: .whitespaces).lowercased()
    return media == "text/html" || media == "application/xhtml+xml"
}

/// The real client: one `GET /` over loopback, closed once the headers are in. It writes the request itself
/// because `URLSession` adds the user's language, and an app must learn nothing about the owner.
final class FrontPageClient: FrontPageAsking {
    /// The limit for one port, both addresses together.
    static let timeout: TimeInterval = 2
    static let maxHead = 32 * 1024

    private let queue = DispatchQueue(label: "golemd.front-page", qos: .utility)
    private let timeout: TimeInterval

    init(timeout: TimeInterval = FrontPageClient.timeout) { self.timeout = timeout }

    static func request(port: UInt16) -> Data {
        Data("GET / HTTP/1.1\r\nHost: localhost:\(port)\r\nUser-Agent: golem\r\nAccept: text/html\r\nConnection: close\r\n\r\n".utf8)
    }

    /// The status and `Content-Type` of a reply head; `nil` when it is not HTTP/1.
    static func parse(_ head: Data) -> (status: Int, contentType: String?)? {
        let lines = String(decoding: head, as: UTF8.self).split(whereSeparator: \.isNewline)
        guard let first = lines.first, first.hasPrefix("HTTP/1.") else { return nil }
        let parts = first.split(separator: " ", maxSplits: 2)
        guard parts.count >= 2, parts[1].utf8.count == 3, let status = Int(parts[1]) else { return nil }
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":"), line[..<colon].lowercased() == "content-type" else { continue }
            return (status, line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces))
        }
        return (status, nil)
    }

    func ask(port: UInt16, done: @escaping @Sendable (Bool) -> Void) {
        let exchange = Exchange(port: port, queue: queue, done: done)
        queue.async { exchange.start(.ipv4(.loopback)) }
        queue.asyncAfter(deadline: .now() + timeout) { exchange.finish(false) }
    }

    /// One question to one port. Used only on `queue`; the connection's handlers keep it alive until `finish`.
    private final class Exchange: @unchecked Sendable {
        private let port: UInt16
        private let queue: DispatchQueue
        private var done: (@Sendable (Bool) -> Void)?
        private var conn: NWConnection?
        private var got = Data()

        init(port: UInt16, queue: DispatchQueue, done: @escaping @Sendable (Bool) -> Void) {
            self.port = port
            self.queue = queue
            self.done = done
        }

        func start(_ host: NWEndpoint.Host) {
            guard done != nil, let p = NWEndpoint.Port(rawValue: port) else { return finish(false) }
            let params = NWParameters.tcp
            params.preferNoProxies = true
            let c = NWConnection(host: host, port: p, using: params)
            conn = c
            c.stateUpdateHandler = { [self] state in
                guard conn === c else { return }
                switch state {
                case .ready:
                    c.send(content: FrontPageClient.request(port: port), completion: .contentProcessed { _ in })
                    receive(c)
                // A refused connection waits for the network to change rather than failing.
                case .waiting, .failed: refused(host)
                default: break
                }
            }
            c.start(queue: queue)
        }

        /// Nothing listens on this address: an app may listen on IPv6 only.
        private func refused(_ host: NWEndpoint.Host) {
            drop()
            if host == .ipv4(.loopback) { start(.ipv6(.loopback)) } else { finish(false) }
        }

        private func receive(_ c: NWConnection) {
            c.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [self] data, _, ended, error in
                guard conn === c, done != nil else { return }
                got.append(data ?? Data())
                if let end = got.range(of: Data("\r\n\r\n".utf8)) {
                    let reply = FrontPageClient.parse(got[..<end.lowerBound])
                    return finish(reply.map { isWebApp(status: $0.status, contentType: $0.contentType) } ?? false)
                }
                // Another protocol, a cut-off reply or endless headers.
                let http = Data("HTTP/1.".utf8)
                if ended || error != nil || got.count > FrontPageClient.maxHead || got.prefix(http.count) != http.prefix(got.count) {
                    return finish(false)
                }
                receive(c)
            }
        }

        private func drop() {
            conn?.stateUpdateHandler = nil
            conn?.cancel()
            conn = nil
        }

        func finish(_ web: Bool) {
            drop()
            let d = done
            done = nil
            d?(web)
        }
    }
}
