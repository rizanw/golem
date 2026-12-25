import Foundation
import Testing

/// A one-thread HTTP listener on 127.0.0.1, or on ::1 only, that records each request head and answers with a script.
final class Listener: @unchecked Sendable {
    enum Reply { case status(Int, extra: [String] = []), raw(String), hang }

    let fd: Int32
    let port: UInt16
    private let lock = NSLock()
    private var _requests: [String] = []
    private var _bodies: [Data] = []
    private var held: [Int32] = []
    private var stopped = false
    private let reply: Reply

    var requests: [String] { lock.withLock { _requests } }

    init(_ reply: Reply, ipv6: Bool = false) throws {
        self.reply = reply
        if ipv6 {
            (fd, port) = try Self.listenIPv6()
            Thread.detachNewThread { [self] in loop() }
            return
        }
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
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

    private static func listenIPv6() throws -> (Int32, UInt16) {
        let fd = socket(AF_INET6, SOCK_STREAM, 0)
        var addr = sockaddr_in6()
        addr.sin6_family = sa_family_t(AF_INET6)
        addr.sin6_addr = in6addr_loopback
        var len = socklen_t(MemoryLayout<sockaddr_in6>.size)
        let rc = withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { a -> Int32 in
                guard bind(fd, a, len) == 0, Darwin.listen(fd, 8) == 0 else { return -1 }
                return getsockname(fd, a, &len)
            }
        }
        try #require(rc == 0)
        return (fd, UInt16(bigEndian: addr.sin6_port))
    }

    /// Stops accepting. The accept thread then closes the listener and any held connections itself.
    func stop() { lock.withLock { stopped = true } }

    private func loop() {
        while true {
            guard let c = acceptOne(fd, stopped: { self.lock.withLock { self.stopped } }) else {
                close(fd)
                for c in lock.withLock({ held }) { close(c) }
                return
            }
            var one: Int32 = 1
            setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            var got = Data()
            var buf = [UInt8](repeating: 0, count: 4096)
            while got.range(of: Data("\r\n\r\n".utf8)) == nil {
                let n = read(c, &buf, buf.count)
                if n <= 0 { break }
                got.append(contentsOf: buf[0..<n])
            }
            let head = got.range(of: Data("\r\n\r\n".utf8)).map { String(decoding: got[..<$0.lowerBound], as: UTF8.self) } ?? ""
            let body = got.range(of: Data("\r\n\r\n".utf8)).map { Data(got[$0.upperBound...]) } ?? Data()
            lock.withLock {
                _requests.append(head)
                _bodies.append(body)
            }
            switch reply {
            case .hang:
                lock.withLock { held.append(c) }
            case .raw(let text):
                _ = text.withCString { write(c, $0, strlen($0)) }
                close(c)
            case .status(let code, let extra):
                let text = (["HTTP/1.1 \(code) X", "Content-Length: 0", "Connection: close"] + extra)
                    .joined(separator: "\r\n") + "\r\n\r\n"
                _ = text.withCString { write(c, $0, strlen($0)) }
                close(c)
            }
        }
    }
}

/// Waits for the next connection, checking `stopped` every 50 ms. Returns nil once stopped.
func acceptOne(_ fd: Int32, stopped: () -> Bool) -> Int32? {
    while !stopped() {
        var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        guard poll(&p, 1, 50) > 0 else { continue }
        let c = accept(fd, nil, nil)
        if c >= 0 { return c }
    }
    return nil
}
