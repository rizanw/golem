import Darwin
import Foundation
import Testing
import HeadlessCore
@testable import HeadlessSystem

/// The real reader against this test process itself.
@Suite("Process reader", .serialized)
struct ProcessReaderTests {
    let reader = ProcessReader()

    @Test func findsTheTestProcessItself() throws {
        let me = getpid()
        let list = try reader.processes()
        let p = try #require(list.first { $0.pid == me })
        #expect(p.parentPid == getppid())
        #expect(p.uid == getuid())
        #expect(p.user == String(cString: getpwuid(getuid()).pointee.pw_name))
        #expect(p.path?.hasPrefix("/") == true)
        #expect(!p.name.isEmpty)
        #expect(p.startedAt <= Date())
        #expect(p.startedAt > Date().addingTimeInterval(-24 * 3600))
        #expect((p.memoryBytes ?? 0) > 0)
        #expect((p.cpuTimeNs ?? 0) > 0)
        // Mach ticks are converted: this process has not run for longer than it has existed.
        #expect(Double(p.cpuTimeNs ?? 0) / 1e9 < Date().timeIntervalSince(p.startedAt) * Double(ProcessInfo.processInfo.activeProcessorCount) + 1)
        #expect(list.contains { $0.pid == 1 })
        #expect(Set(list.map(\.pid)).count == list.count)
    }

    @Test func cpuTimeGrowsWithWork() throws {
        let me = getpid()
        let before = try #require(try reader.processes().first { $0.pid == me }?.cpuTimeNs)
        var x = 0.0
        let end = Date().addingTimeInterval(0.2)
        while Date() < end { for i in 0..<10_000 { x += sin(Double(i)) } }
        #expect(x != 1)
        let after = try #require(try reader.processes().first { $0.pid == me }?.cpuTimeNs)
        // About 0.2 s of work, in nanoseconds; generous bounds.
        #expect(after - before > 50_000_000)
        #expect(after - before < 5_000_000_000)
    }

    @Test func readsAListeningTCPAndAUDPPortItOpens() throws {
        let tcp = try openSocket(SOCK_STREAM, listen: true)
        defer { close(tcp.fd) }
        let udp = try openSocket(SOCK_DGRAM, listen: false)
        defer { close(udp.fd) }

        let mine = try #require(reader.sockets(of: getpid()))
        let t = try #require(mine.first { $0.proto == .tcp && $0.localPort == tcp.port })
        #expect(t.listening && t.isListening && t.loopback && t.soiSo != 0)
        let u = try #require(mine.first { $0.proto == .udp && $0.localPort == udp.port })
        #expect(u.isListening && u.loopback && u.remotePort == 0)
        #expect(listeningPorts(mine).contains(PortRef(port: tcp.port, proto: .tcp)))

        let kernel = try reader.openPorts()
        #expect(kernel.contains(PortKey(proto: .tcp, port: tcp.port)))
        #expect(kernel.contains(PortKey(proto: .udp, port: udp.port)))
    }

    @Test func aConnectedTCPSocketIsNotListening() throws {
        let server = try openSocket(SOCK_STREAM, listen: true)
        defer { close(server.fd) }
        let client = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(client) }
        var addr = loopback(port: server.port)
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(client, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        try #require(rc == 0)
        let mine = try #require(reader.sockets(of: getpid()))
        let c = try #require(mine.first { $0.proto == .tcp && $0.remotePort == server.port })
        #expect(!c.listening && !c.isListening)
    }

    @Test func aProcessThatIsGoneHasNoSockets() {
        #expect(reader.sockets(of: 99_999) == nil)
    }

    @Test func kernelTaskIsNamedAndHasNoPath() throws {
        // Reading pid 0 needs root; when it is listed, it is named explicitly.
        if let k = try reader.processes().first(where: { $0.pid == 0 }) {
            #expect(k.path == nil)
            #expect(k.name == "kernel_task")
        }
    }

    @Test func parsesAnEmptyTable() {
        let gen = MemoryLayout<xinpgen>.size
        var data = [UInt8](repeating: 0, count: gen * 2)
        data[0] = UInt8(gen)
        data[gen] = UInt8(gen)
        #expect(ProcessReader.parsePcbList(data, proto: .tcp).isEmpty)
        #expect(ProcessReader.parsePcbList([], proto: .udp).isEmpty)
    }

    @Test func ticksAreConverted() {
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        let ns = reader.nanoseconds(fromTicks: 24_000_000)
        #expect(ns == UInt64(Double(24_000_000) * Double(tb.numer) / Double(tb.denom)))
    }
}

private func loopback(port: UInt16) -> sockaddr_in {
    var a = sockaddr_in()
    a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    a.sin_family = sa_family_t(AF_INET)
    a.sin_port = port.bigEndian
    a.sin_addr.s_addr = UInt32(0x7f00_0001).bigEndian
    return a
}

private struct OpenSocketError: Error { let step: String; let errno: Int32 }

func openSocket(_ type: Int32, listen doListen: Bool) throws -> (fd: Int32, port: UInt16) {
    let fd = socket(AF_INET, type, 0)
    guard fd >= 0 else { throw OpenSocketError(step: "socket", errno: errno) }
    var addr = loopback(port: 0)
    let bound = withUnsafePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
    }
    guard bound == 0 else { close(fd); throw OpenSocketError(step: "bind", errno: errno) }
    if doListen, listen(fd, 4) != 0 { close(fd); throw OpenSocketError(step: "listen", errno: errno) }
    var got = sockaddr_in()
    var len = socklen_t(MemoryLayout<sockaddr_in>.size)
    _ = withUnsafeMutablePointer(to: &got) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) }
    }
    return (fd, UInt16(bigEndian: got.sin_port))
}
