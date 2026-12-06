import Darwin
import Foundation
import GolemCore

/// Raw facts about every process and open socket. No decisions are made here.
///
/// A process's command-line arguments and environment are never read: `KERN_PROCARGS2` is never
/// called, and `RawProcess` has no field for them.
public protocol ProcessReading: AnyObject, Sendable {
    /// Every running process. Throws when the process number list itself cannot be read.
    func processes() throws -> [RawProcess]
    /// The open TCP and UDP sockets of one process; `nil` when they cannot be read.
    func sockets(of pid: Int32) -> [RawSocket]?
    /// The kernel's listening ports, with no holder. Throws when a kernel table cannot be read.
    func openPorts() throws -> Set<PortKey>
}

public enum ProcessReaderError: Error, Equatable, CustomStringConvertible {
    case pidList(errno: Int32)
    case kernelTable(name: String, errno: Int32)

    public var description: String {
        switch self {
        case .pidList(let e): "cannot list processes: \(String(cString: strerror(e)))"
        case .kernelTable(let name, let e): "cannot read \(name): \(String(cString: strerror(e)))"
        }
    }
}

/// The real reader: libproc and the `pcblist64` sysctls.
public final class ProcessReader: ProcessReading {
    /// Mach ticks to nanoseconds (1/1 on Intel, 125/3 on Apple silicon).
    private let timebase: (numer: UInt64, denom: UInt64)

    public init() {
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        timebase = tb.denom == 0 ? (1, 1) : (UInt64(tb.numer), UInt64(tb.denom))
    }

    func nanoseconds(fromTicks ticks: UInt64) -> UInt64 {
        timebase.numer == timebase.denom ? ticks
            : UInt64((Double(ticks) * Double(timebase.numer) / Double(timebase.denom)).rounded())
    }

    // MARK: Processes

    public func processes() throws -> [RawProcess] {
        let pids = try allPids()
        var users: [UInt32: String?] = [:]
        var out: [RawProcess] = []
        out.reserveCapacity(pids.count)
        for pid in pids {
            guard let base = bsdInfo(pid) else { continue }  // ended during the read
            let user: String?
            if let cached = users[base.uid] { user = cached } else {
                user = userName(base.uid)
                users[base.uid] = user
            }
            let path = pid == 0 ? nil : self.path(pid)
            let usage = rusage(pid)
            // A failed read drops the process only when it has really ended; otherwise it stays, with that field nil.
            if (pid != 0 && path == nil) || usage == nil, ended(pid, startedAt: base.startedAt) { continue }
            out.append(RawProcess(
                pid: pid, parentPid: base.parentPid, uid: base.uid, user: user,
                hasTerminal: base.hasTerminal, startedAt: base.startedAt, path: path,
                bsdName: pid == 0 ? "kernel_task" : base.name,
                cpuTimeNs: usage.map { nanoseconds(fromTicks: $0.ri_user_time &+ $0.ri_system_time) },
                memoryBytes: usage?.ri_phys_footprint))
        }
        return out
    }

    private func allPids() throws -> [Int32] {
        let n = proc_listallpids(nil, 0)
        guard n > 0 else { throw ProcessReaderError.pidList(errno: errno) }
        // Room for processes started between the two calls.
        var buf = [Int32](repeating: 0, count: Int(n) + 64)
        let got = buf.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
        guard got > 0 else { throw ProcessReaderError.pidList(errno: errno) }
        return Array(buf.prefix(Int(got)))
    }

    private struct Base {
        var parentPid: Int32, uid: UInt32, hasTerminal: Bool, startedAt: Date, name: String
    }

    private func bsdInfo(_ pid: Int32) -> Base? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        if proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size {
            var name = cString(info.pbi_name)
            if name.isEmpty { name = cString(info.pbi_comm) }
            return Base(parentPid: Int32(bitPattern: info.pbi_ppid), uid: info.pbi_uid,
                        hasTerminal: info.pbi_flags & UInt32(PROC_FLAG_CONTROLT) != 0,
                        startedAt: date(sec: Int(info.pbi_start_tvsec), usec: Int(info.pbi_start_tvusec)),
                        name: name)
        }
        // Not allowed (or gone): the same facts from `kern.proc.pid`, which needs no privilege.
        var kp = kinfo_proc()
        var size2 = MemoryLayout<kinfo_proc>.size
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &kp, &size2, nil, 0) == 0, size2 == MemoryLayout<kinfo_proc>.size,
              kp.kp_proc.p_pid == pid else { return nil }
        let tv = kp.kp_proc.p_starttime
        return Base(parentPid: kp.kp_eproc.e_ppid, uid: kp.kp_eproc.e_ucred.cr_uid,
                    hasTerminal: kp.kp_proc.p_flag & P_CONTROLT != 0,
                    startedAt: date(sec: tv.tv_sec, usec: Int(tv.tv_usec)),
                    name: cString(kp.kp_proc.p_comm))
    }

    private func path(_ pid: Int32) -> String? {
        var buf = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let n = proc_pidpath(pid, &buf, UInt32(buf.count))
        guard n > 0 else { return nil }
        let bytes = buf.prefix(Int(n)).prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }

    private func rusage(_ pid: Int32) -> rusage_info_v4? {
        var info = rusage_info_v4()
        let rc = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
            }
        }
        return rc == 0 ? info : nil
    }

    /// True when `pid` no longer exists, or the pid now belongs to a different process.
    private func ended(_ pid: Int32, startedAt: Date) -> Bool {
        if kill(pid, 0) == -1 && errno == ESRCH { return true }
        guard let again = bsdInfo(pid) else { return true }
        return again.startedAt != startedAt
    }

    private func userName(_ uid: UInt32) -> String? {
        var pw = passwd()
        var result: UnsafeMutablePointer<passwd>?
        var buf = [CChar](repeating: 0, count: 1024)
        guard getpwuid_r(uid, &pw, &buf, buf.count, &result) == 0, let r = result else { return nil }
        return String(cString: r.pointee.pw_name)
    }

    // MARK: Sockets

    public func sockets(of pid: Int32) -> [RawSocket]? {
        let needed = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        if needed <= 0 {
            // 0 also comes back for a process that is gone; only a live one has no sockets.
            let alive = kill(pid, 0) == 0 || errno == EPERM
            return needed == 0 && alive ? [] : nil
        }
        let stride = MemoryLayout<proc_fdinfo>.stride
        // Room for descriptors opened between the two calls.
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(needed) / stride + 32)
        let got = fds.withUnsafeMutableBytes { proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count)) }
        guard got >= 0 else { return nil }
        var out: [RawSocket] = []
        for fd in fds.prefix(Int(got) / stride) where fd.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
            var si = socket_fdinfo()
            let size = Int32(MemoryLayout<socket_fdinfo>.size)
            // A descriptor closed during the read is skipped.
            guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &si, size) == size else { continue }
            if let s = Self.rawSocket(si.psi) { out.append(s) }
        }
        return out
    }

    static func rawSocket(_ s: socket_info) -> RawSocket? {
        guard s.soi_family == AF_INET || s.soi_family == AF_INET6 else { return nil }
        let ini: in_sockinfo
        let proto: PortProtocol
        var listening = false
        switch (Int32(s.soi_kind), s.soi_protocol) {
        case (Int32(SOCKINFO_TCP), IPPROTO_TCP):
            ini = s.soi_proto.pri_tcp.tcpsi_ini
            proto = .tcp
            listening = s.soi_proto.pri_tcp.tcpsi_state == TSI_S_LISTEN
        case (Int32(SOCKINFO_IN), IPPROTO_UDP):
            ini = s.soi_proto.pri_in
            proto = .udp
        default:
            return nil
        }
        return RawSocket(
            soiSo: s.soi_so, proto: proto,
            localPort: UInt16(bigEndian: UInt16(truncatingIfNeeded: ini.insi_lport)),
            remotePort: UInt16(bigEndian: UInt16(truncatingIfNeeded: ini.insi_fport)),
            listening: listening,
            loopback: isLoopback(vflag: ini.insi_vflag, v4: ini.insi_laddr.ina_46.i46a_addr4, v6: ini.insi_laddr.ina_6))
    }

    // MARK: Kernel table

    public func openPorts() throws -> Set<PortKey> {
        var ports: Set<PortKey> = []
        for (name, proto) in [("net.inet.tcp.pcblist64", PortProtocol.tcp), ("net.inet.udp.pcblist64", .udp)] {
            let data = try readSysctl(name)
            ports.formUnion(Self.parsePcbList(data, proto: proto))
        }
        return ports
    }

    private func readSysctl(_ name: String) throws -> [UInt8] {
        // The table can grow between the size query and the read; retry a few times.
        for _ in 0..<4 {
            var size = 0
            guard sysctlbyname(name, nil, &size, nil, 0) == 0 else {
                throw ProcessReaderError.kernelTable(name: name, errno: errno)
            }
            size += size / 4 + 4096
            var buf = [UInt8](repeating: 0, count: size)
            if sysctlbyname(name, &buf, &size, nil, 0) == 0 { return Array(buf.prefix(size)) }
            if errno != ENOMEM { throw ProcessReaderError.kernelTable(name: name, errno: errno) }
        }
        throw ProcessReaderError.kernelTable(name: name, errno: ENOMEM)
    }

    /// Listening ports in a `pcblist64` reply: an `xinpgen`, records each starting with their
    /// length (`xtcpcb64` for TCP, `xinpcb64` for UDP), then a closing `xinpgen`.
    static func parsePcbList(_ data: [UInt8], proto: PortProtocol) -> Set<PortKey> {
        let genSize = MemoryLayout<xinpgen>.size
        let inpOffset = proto == .tcp ? MemoryLayout<xtcpcb64>.offset(of: \xtcpcb64.xt_inpcb)! : 0
        let recordSize = proto == .tcp ? MemoryLayout<xtcpcb64>.size : MemoryLayout<xinpcb64>.size
        let inpSize = MemoryLayout<xinpcb64>.size
        var ports: Set<PortKey> = []
        data.withUnsafeBytes { raw in
            guard raw.count >= genSize else { return }
            var off = Int(raw.loadUnaligned(as: UInt32.self))
            off = (off + 7) & ~7
            while off + 4 <= raw.count {
                let len = Int(raw.loadUnaligned(fromByteOffset: off, as: UInt32.self))
                if len <= genSize || off + len > raw.count { break }  // closing xinpgen
                guard len >= min(recordSize, inpOffset + inpSize) else { break }
                let inp = raw.loadUnaligned(fromByteOffset: off + inpOffset, as: xinpcb64.self)
                let lport = UInt16(bigEndian: inp.inp_lport)
                let fport = UInt16(bigEndian: inp.inp_fport)
                let listening: Bool
                if proto == .tcp {
                    let state = raw.loadUnaligned(
                        fromByteOffset: off + MemoryLayout<xtcpcb64>.offset(of: \xtcpcb64.t_state)!, as: Int32.self)
                    listening = state == TCPS_LISTEN
                } else {
                    listening = fport == 0
                }
                if lport != 0 && listening { ports.insert(PortKey(proto: proto, port: lport)) }
                off += (len + 7) & ~7
            }
        }
        return ports
    }
}

// MARK: - Helpers

private func cString<T>(_ tuple: T) -> String {
    withUnsafeBytes(of: tuple) { raw in
        let bytes = raw.prefix { $0 != 0 }
        return String(decoding: bytes, as: UTF8.self)
    }
}

private func date(sec: Int, usec: Int) -> Date {
    Date(timeIntervalSince1970: TimeInterval(sec) + TimeInterval(usec) / 1_000_000)
}

private func isLoopback(vflag: UInt8, v4: in_addr, v6: in6_addr) -> Bool {
    if vflag & UInt8(INI_IPV4) != 0 {
        return UInt32(bigEndian: v4.s_addr) >> 24 == 127
    }
    var loop = in6addr_loopback
    var addr = v6
    return memcmp(&addr, &loop, MemoryLayout<in6_addr>.size) == 0
}
