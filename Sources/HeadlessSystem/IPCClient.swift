import Foundation
import HeadlessCore

public enum IPCClientError: Error, Equatable, CustomStringConvertible {
    case connect(String)
    case closed
    case io(String)

    public var description: String {
        switch self {
        case .connect(let m): "cannot reach headlessd: \(m)"
        case .closed: "headlessd closed the connection"
        case .io(let m): "socket error: \(m)"
        }
    }
}

/// Fills a `sockaddr_un` for `path`; nil when the path is too long.
public func unixAddress(_ path: String) -> sockaddr_un? {
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8)
    let cap = MemoryLayout.size(ofValue: addr.sun_path)
    guard bytes.count < cap else { return nil }
    withUnsafeMutableBytes(of: &addr.sun_path) { buf in
        buf.copyBytes(from: bytes)
        buf[bytes.count] = 0
    }
    addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    return addr
}

/// One blocking connection to headlessd speaking JSON lines.
/// A request connection gets one reply per `send`; after `subscribe`, `receive` yields each pushed `Desired`.
public final class IPCClient {
    public static let defaultPath = "/var/run/headless-mac/headlessd.sock"

    private let fd: Int32
    private var buffer = Data()

    public init(path: String = IPCClient.defaultPath) throws {
        guard var addr = unixAddress(path) else { throw IPCClientError.connect("socket path too long") }
        fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw IPCClientError.connect(String(cString: strerror(errno))) }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        let r = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard r == 0 else {
            let m = String(cString: strerror(errno))
            // No close here: every stored property is set, so `deinit` runs on this throw and closes `fd`.
            // Closing it twice could close an unrelated descriptor that reused the number in between.
            throw IPCClientError.connect(m)
        }
    }

    deinit { close(fd) }

    /// Ends the connection both ways, waking a thread blocked in `receive` with `.closed`.
    public func shutdown() {
        _ = Darwin.shutdown(fd, SHUT_RDWR)
    }

    /// Sends one request and waits for its reply.
    public func send(_ request: Request) throws -> Response {
        try write(request)
        return try receive()
    }

    /// Sends `subscribe` and returns the first pushed `Desired` (the current one).
    public func subscribe() throws -> Response {
        try send(.subscribe)
    }

    public func write(_ request: Request) throws {
        let data = try WireJSON.line(request)
        try data.withUnsafeBytes { buf in
            var off = 0
            while off < buf.count {
                let n = Darwin.write(fd, buf.baseAddress! + off, buf.count - off)
                if n < 0 {
                    if errno == EINTR { continue }
                    throw IPCClientError.io(String(cString: strerror(errno)))
                }
                off += n
            }
        }
    }

    /// Blocks until the next response line arrives.
    public func receive() throws -> Response {
        while true {
            if let nl = buffer.firstIndex(of: 0x0A) {
                let line = buffer[buffer.startIndex..<nl]
                buffer.removeSubrange(buffer.startIndex...nl)
                return try WireJSON.decode(Response.self, from: Data(line))
            }
            var chunk = [UInt8](repeating: 0, count: 4096)
            let n = read(fd, &chunk, chunk.count)
            if n < 0 {
                if errno == EINTR { continue }
                throw IPCClientError.io(String(cString: strerror(errno)))
            }
            if n == 0 { throw IPCClientError.closed }
            buffer.append(contentsOf: chunk[0..<n])
        }
    }
}
