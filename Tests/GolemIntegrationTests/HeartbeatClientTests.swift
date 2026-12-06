import Foundation
import Testing
import GolemSystem

private final class Box: @unchecked Sendable {
    private let lock = NSLock()
    private var _v: [HeartbeatOutcome] = []
    var values: [HeartbeatOutcome] { lock.withLock { _v } }
    func add(_ o: HeartbeatOutcome) { lock.withLock { _v.append(o) } }
}

private func run(_ client: HeartbeatClient, _ url: String, timeout: TimeInterval = 5,
                 cancelAfter: TimeInterval? = nil) -> (HeartbeatOutcome, TimeInterval) {
    let start = Date()
    let box = Box()
    let sem = DispatchSemaphore(value: 0)
    let task = client.send(url, timeout: timeout) { o in
        box.add(o)
        sem.signal()
    }
    if let cancelAfter {
        Thread.sleep(forTimeInterval: cancelAfter)
        task.cancel()
    }
    _ = sem.wait(timeout: .now() + timeout + 5)
    Thread.sleep(forTimeInterval: 0.1)   // a second `done` would land here
    #expect(box.values.count == 1, "done called \(box.values.count) times")
    return (box.values.first ?? .failed("no reply"), Date().timeIntervalSince(start))
}

/// Answers the first request on each connection with 200 and keeps the connection open, then ignores
/// anything else sent on it.
private final class KeepAliveListener: @unchecked Sendable {
    private let fd: Int32
    let port: UInt16
    private let lock = NSLock()
    private var held: [Int32] = []
    private var stopped = false
    private var _connections = 0
    var connections: Int { lock.withLock { _connections } }

    init() throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        try #require(rc == 0)
        try #require(listen(fd, 8) == 0)
        var bound = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &bound) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) }
        }
        self.fd = fd
        port = UInt16(bigEndian: bound.sin_port)
        Thread.detachNewThread { [self] in loop() }
    }

    /// Stops accepting and shuts each open connection down; their threads close them.
    func stop() {
        lock.withLock {
            stopped = true
            for c in held { shutdown(c, SHUT_RDWR) }
        }
    }

    /// Removes a connection from `held` and closes it under one lock.
    private func release(_ c: Int32) {
        lock.withLock {
            held.removeAll { $0 == c }
            close(c)
        }
    }

    private func loop() {
        while true {
            guard let c = acceptOne(fd, stopped: { self.lock.withLock { self.stopped } }) else {
                close(fd)
                return
            }
            var one: Int32 = 1
            setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            let late = lock.withLock { () -> Bool in
                _connections += 1
                held.append(c)
                return stopped
            }
            if late { shutdown(c, SHUT_RDWR) }
            Thread.detachNewThread {
                defer { self.release(c) }
                var got = Data()
                var buf = [UInt8](repeating: 0, count: 4096)
                while got.range(of: Data("\r\n\r\n".utf8)) == nil {
                    let n = read(c, &buf, buf.count)
                    if n <= 0 { return }
                    got.append(contentsOf: buf[0..<n])
                }
                let text = "HTTP/1.1 200 OK\r\nContent-Length: 0\r\nConnection: keep-alive\r\n\r\n"
                _ = text.withCString { write(c, $0, strlen($0)) }
                // Read the rest and never reply.
                while read(c, &buf, buf.count) > 0 {}
            }
        }
    }
}

@Suite("HeartbeatClient", .serialized)
struct HeartbeatClientTests {
    @Test func sendsOneGetToTheExactPathAndQueryAndCounts2xxAsSuccess() throws {
        let l = try Listener(.status(200))
        defer { l.stop() }
        let path = "/api/push/AbC-123?status=up&msg=OK%20now&ping="
        let (o, _) = run(HeartbeatClient(), "http://127.0.0.1:\(l.port)\(path)")
        #expect(o == .success(200))
        #expect(l.requests.count == 1)
        let head = try #require(l.requests.first)
        #expect(head.components(separatedBy: "\r\n").first == "GET \(path) HTTP/1.1")
        let lower = head.lowercased()
        #expect(!lower.contains("cookie:"))
        #expect(!lower.contains("authorization:"))
        #expect(!lower.contains("content-length:") || lower.contains("content-length: 0"))
    }

    @Test(arguments: [204, 299])
    func any2xxIsSuccess(code: Int) throws {
        let l = try Listener(.status(code))
        defer { l.stop() }
        let (o, _) = run(HeartbeatClient(), "http://127.0.0.1:\(l.port)/ping")
        #expect(o == .success(code))
    }

    @Test(arguments: [404, 500])
    func otherStatusesAreNotSuccess(code: Int) throws {
        let l = try Listener(.status(code))
        defer { l.stop() }
        let (o, _) = run(HeartbeatClient(), "http://127.0.0.1:\(l.port)/ping")
        #expect(o == .httpStatus(code))
        #expect(l.requests.count == 1)
    }

    @Test func redirectIsNotFollowed() throws {
        let target = try Listener(.status(200))
        defer { target.stop() }
        let l = try Listener(.status(302, extra: ["Location: http://127.0.0.1:\(target.port)/elsewhere"]))
        defer { l.stop() }
        let (o, _) = run(HeartbeatClient(), "http://127.0.0.1:\(l.port)/ping")
        #expect(o == .redirectRefused(302))
        #expect(l.requests.count == 1)
        #expect(target.requests.isEmpty)
    }

    @Test func hangPastTheLimitTimesOut() throws {
        let l = try Listener(.hang)
        defer { l.stop() }
        let (o, elapsed) = run(HeartbeatClient(), "http://127.0.0.1:\(l.port)/ping", timeout: 1)
        #expect(o == .timedOut)
        #expect(elapsed >= 0.9 && elapsed < 4, "took \(elapsed) s")
        #expect(l.requests.count == 1)
    }

    @Test func cancelReportsCancelled() throws {
        let l = try Listener(.hang)
        defer { l.stop() }
        let (o, elapsed) = run(HeartbeatClient(), "http://127.0.0.1:\(l.port)/ping", timeout: 5, cancelAfter: 0.3)
        #expect(o == .cancelled)
        #expect(elapsed < 3)
    }

    /// A server that stops answering on a kept-open connection must not stall later sends.
    @Test func eachSendOpensItsOwnConnection() throws {
        let l = try KeepAliveListener()
        defer { l.stop() }
        let client = HeartbeatClient()
        let url = "http://127.0.0.1:\(l.port)/ping"
        for i in 1...3 {
            let (o, _) = run(client, url, timeout: 5)
            #expect(o == .success(200), "send \(i): \(o)")
        }
        #expect(l.connections == 3)
    }

    @Test func refusedConnectionFails() throws {
        let l = try Listener(.status(200))
        let port = l.port
        l.stop()   // nothing listens there now
        let (o, _) = run(HeartbeatClient(), "http://127.0.0.1:\(port)/ping")
        guard case .failed(let detail) = o else { Issue.record("got \(o)"); return }
        #expect(!detail.contains("/ping"))
    }
}
