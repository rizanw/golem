import Foundation
import HeadlessCore
import HeadlessSystem

/// Reads the peer's user id from a connected Unix socket (`LOCAL_PEERCRED`).
func peerIdentity(_ fd: Int32) -> PeerIdentity? {
    var cred = xucred()
    var len = socklen_t(MemoryLayout<xucred>.size)
    guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERCRED, &cred, &len) == 0,
          cred.cr_version == XUCRED_VERSION else { return nil }
    return PeerIdentity(uid: cred.cr_uid)
}

/// The daemon's Unix socket: JSON lines, one reply per request, or pushed `Desired` after `subscribe`.
/// Every callback runs on `queue`, which is also the Controller's serial queue.
final class IPCServer: AgentPushing, @unchecked Sendable {
    static let defaultPath = IPCClient.defaultPath
    /// Longest accepted request line; longer input closes the connection.
    static let maxLine = 64 * 1024

    let path: String
    let queue: DispatchQueue
    var controller: Controller?
    let log: (String) -> Void

    private var listenFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    private var connections: [Int32: Connection] = [:]

    private final class Connection {
        let fd: Int32
        let peer: PeerIdentity
        var source: DispatchSourceRead?
        var buffer = Data()
        var subscribed = false
        init(fd: Int32, peer: PeerIdentity) {
            self.fd = fd
            self.peer = peer
        }
    }

    init(path: String = IPCServer.defaultPath, queue: DispatchQueue,
         log: @escaping (String) -> Void = { FileHandle.standardError.write(Data(("headlessd: " + $0 + "\n").utf8)) }) {
        self.path = path
        self.queue = queue
        self.log = log
    }

    var agentConnected: Bool { connections.values.contains(where: \.subscribed) }

    /// Binds and listens. The socket is mode 0666: any local user may connect; the Controller authorises
    /// each request by the peer's user id. The directory is created if needed.
    func start() throws {
        let dir = (path as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o755])
        unlink(path)
        guard var addr = unixAddress(path) else { throw IPCClientError.connect("socket path too long") }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw IPCClientError.io(String(cString: strerror(errno))) }
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0, chmod(path, 0o666) == 0, listen(fd, 16) == 0 else {
            let m = String(cString: strerror(errno))
            close(fd)
            throw IPCClientError.io("cannot listen on \(path): \(m)")
        }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        listenFD = fd
        let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        src.setEventHandler { [weak self] in self?.acceptAll() }
        src.resume()
        acceptSource = src
    }

    func stop() {
        acceptSource?.cancel()
        acceptSource = nil
        for c in connections.values { drop(c) }
        if listenFD >= 0 { close(listenFD); listenFD = -1 }
        unlink(path)
    }

    private func acceptAll() {
        while true {
            let fd = accept(listenFD, nil, nil)
            guard fd >= 0 else { return }
            var one: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            // Non-blocking, so a peer that stops reading can never stall the Controller's queue.
            _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
            guard let peer = peerIdentity(fd) else { close(fd); continue }
            let c = Connection(fd: fd, peer: peer)
            let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
            src.setEventHandler { [weak self, weak c] in
                guard let self, let c else { return }
                self.readable(c)
            }
            src.setCancelHandler { close(fd) }
            c.source = src
            connections[fd] = c
            src.resume()
        }
    }

    private func readable(_ c: Connection) {
        var chunk = [UInt8](repeating: 0, count: 4096)
        let n = read(c.fd, &chunk, chunk.count)
        if n <= 0 {
            if n < 0, errno == EINTR || errno == EAGAIN { return }
            drop(c)
            return
        }
        c.buffer.append(contentsOf: chunk[0..<n])
        while let nl = c.buffer.firstIndex(of: 0x0A) {
            let line = Data(c.buffer[c.buffer.startIndex..<nl])
            c.buffer.removeSubrange(c.buffer.startIndex...nl)
            handleLine(line, on: c)
            if connections[c.fd] == nil { return }
        }
        if c.buffer.count > Self.maxLine { drop(c) }
    }

    private func handleLine(_ line: Data, on c: Connection) {
        guard !line.isEmpty else { return }
        let request: Request
        do {
            request = try WireJSON.decode(Request.self, from: line)
        } catch {
            send(.error(.system("bad request: \(error)")), to: c)
            return
        }
        // A subscribe connection carries only pushed `Desired`.
        if c.subscribed { return }
        guard let controller else {
            send(.error(.system("daemon not ready")), to: c)
            return
        }
        if case .setPassword(let p) = request {
            // Answered later, on `queue`; the connection may be gone by then.
            controller.handleSetPassword(p, peer: c.peer) { [weak self, weak c] reply in
                guard let self, let c, self.connections[c.fd] === c else { return }
                self.send(reply, to: c)
            }
            return
        }
        if case .testHeartbeat = request {
            // Answered once the send finishes (up to the 30 s limit); other requests are served meanwhile.
            controller.handleHeartbeatTest(peer: c.peer) { [weak self, weak c] reply in
                guard let self, let c, self.connections[c.fd] === c else { return }
                self.send(reply, to: c)
            }
            return
        }
        if case .command(.setRemoteAccess(let on), let confirm) = request {
            controller.handleRemoteAccess(on: on, confirm: confirm, peer: c.peer) { [weak self, weak c] reply in
                guard let self, let c, self.connections[c.fd] === c else { return }
                self.send(reply, to: c)
            }
            return
        }
        let reply = controller.handle(request, peer: c.peer)
        // The reply to `subscribe` is the current `Desired`; later ones are pushed.
        if case .subscribe = request, case .desired = reply { c.subscribed = true }
        send(reply, to: c)
    }

    /// AgentPushing: every subscriber gets the new `Desired`.
    func push(_ d: Desired) {
        for c in connections.values where c.subscribed {
            send(.desired(d), to: c)
        }
    }

    private func send(_ r: Response, to c: Connection) {
        guard let data = try? WireJSON.line(r) else { return }
        let ok = data.withUnsafeBytes { buf -> Bool in
            var off = 0
            while off < buf.count {
                let n = write(c.fd, buf.baseAddress! + off, buf.count - off)
                if n < 0 {
                    if errno == EINTR { continue }
                    // EAGAIN: the peer is not reading. Drop it rather than wait; an agent reconnects.
                    return false
                }
                off += n
            }
            return true
        }
        if !ok { drop(c) }
    }

    /// The fd is closed by the read source's cancel handler, after the source stops using it.
    private func drop(_ c: Connection) {
        connections[c.fd] = nil
        c.source?.cancel()
        c.source = nil
    }
}
