import Foundation
import Testing
import GolemCore
import GolemSystem
@testable import golemd

let samplerT0 = Date(timeIntervalSince1970: 1_800_000_000)

func rawProc(_ pid: Int32, parent: Int32 = 1, path: String?, uid: UInt32 = 501, tty: Bool = false,
             started: Date = samplerT0.addingTimeInterval(-3600), cpu: UInt64? = 1_000_000, mem: UInt64? = 4096) -> RawProcess {
    RawProcess(pid: pid, parentPid: parent, uid: uid, user: uid == 0 ? "root" : "owner", hasTerminal: tty,
               startedAt: started, path: path, bsdName: path.map { String($0.split(separator: "/").last ?? "") } ?? "kernel_task",
               cpuTimeNs: cpu, memoryBytes: mem)
}

func listenTCP(_ port: UInt16, so: UInt64, loopback: Bool = false) -> RawSocket {
    RawSocket(soiSo: so, proto: .tcp, localPort: port, remotePort: 0, listening: true, loopback: loopback)
}

func udpSocket(_ port: UInt16, so: UInt64, loopback: Bool = false) -> RawSocket {
    RawSocket(soiSo: so, proto: .udp, localPort: port, remotePort: 0, listening: false, loopback: loopback)
}

/// A small machine: kernel_task, launchd, a service, Safari and a helper inside it, a shell tool.
func sampleMachine() -> FakeProcessReader {
    let procs = [
        rawProc(0, parent: 0, path: nil, uid: 0, cpu: nil, mem: nil),
        rawProc(1, parent: 0, path: "/sbin/launchd", uid: 0),
        rawProc(140, path: "/usr/sbin/sshd", uid: 0),
        rawProc(300, path: "/usr/local/bin/plex", uid: 501),
        rawProc(812, path: "/Applications/Safari.app/Contents/MacOS/Safari"),
        rawProc(813, parent: 812, path: "/Applications/Safari.app/Contents/XPCServices/WebContent.xpc/Contents/MacOS/WebContent"),
        rawProc(900, parent: 140, path: "/usr/local/bin/node", tty: true),
    ]
    return FakeProcessReader(procs, sockets: [
        1: [listenTCP(22, so: 0xA), udpSocket(5353, so: 0xB)],
        140: [listenTCP(22, so: 0xA)],
        300: [listenTCP(32400, so: 0xC)],
        812: [],
        813: [],
        // 900's sockets cannot be read
        0: [],
    ], ports: [PortKey(proto: .tcp, port: 22), PortKey(proto: .udp, port: 5353),
               PortKey(proto: .tcp, port: 32400), PortKey(proto: .tcp, port: 49152)])
}

struct ReadFailed: Error, CustomStringConvertible { var description: String { "operation not permitted" } }

/// Calls `reply` and awaits its answer, without blocking a test thread.
func ask(_ s: ActivitySampler, _ list: ActivityList) async -> HTTPResponse {
    await withCheckedContinuation { c in s.reply(list) { c.resume(returning: $0) } }
}

func decode<T: Decodable>(_ t: T.Type, _ r: HTTPResponse) throws -> T {
    try WireJSON.decoder().decode(T.self, from: r.body)
}

@Suite("Activity sampler")
struct ActivitySamplerTests {
    let clock = SharedClock()

    func sampler(_ reader: FakeProcessReader = sampleMachine(),
                 labels: [Int32: String] = [140: "com.openssh.sshd", 300: "com.plexapp.plexmediaserver"]) -> (ActivitySampler, FakeLaunchdCatalog) {
        let cat = FakeLaunchdCatalog(labels)
        return (ActivitySampler(reader: reader, catalog: cat, clock: { [clock] in clock.now }, cores: 8), cat)
    }

    @Test func processesAreGroupedAndMarkedSystem() async throws {
        let (s, cat) = sampler()
        let r = await ask(s, .processes)
        #expect(r.status == 200)
        let reply = try decode(ProcessListReply.self, r)
        #expect(reply.at == samplerT0)
        let byPid = Dictionary(uniqueKeysWithValues: reply.processes.map { ($0.pid, $0) })
        #expect(reply.processes.map(\.pid) == [0, 1, 140, 300, 812, 813, 900])

        let safari = ProcessGroupRef(key: "app:/Applications/Safari.app", name: "Safari", kind: .app)
        #expect(byPid[812]?.group == safari)
        #expect(byPid[813]?.group == safari)
        #expect(byPid[300]?.group == ProcessGroupRef(key: "service:com.plexapp.plexmediaserver",
                                                     name: "com.plexapp.plexmediaserver", kind: .service))
        #expect(byPid[900]?.group == nil)  // started by hand with a terminal

        #expect(byPid[0]?.system == true && byPid[0]?.name == "kernel_task")
        #expect(byPid[1]?.system == true)
        #expect(byPid[300]?.system == false)
        #expect(byPid[812]?.system == false)

        #expect(byPid[300]?.ports == [PortRef(port: 32400, proto: .tcp)])
        #expect(byPid[1]?.ports == [PortRef(port: 22, proto: .tcp), PortRef(port: 5353, proto: .udp)])
        #expect(byPid[812]?.ports == [])
        #expect(byPid[900]?.ports == nil)  // sockets cannot be read

        // The launchd catalogue was asked about every user that owns a process.
        #expect(cat.asked == [[0, 501]])
    }

    @Test func aFailedFigureIsUnknownAndTheProcessStays() async throws {
        let (s, _) = sampler()
        let reply = try decode(ProcessListReply.self, await ask(s, .processes))
        let k = try #require(reply.processes.first { $0.pid == 0 })
        #expect(k.cpuState == .unknown && k.cpuPercent == nil && k.memoryBytes == nil)
    }

    @Test func portsComeFromTheSameRules() async throws {
        let (s, _) = sampler()
        let r = await ask(s, .ports)
        #expect(r.status == 200)
        let rows = try decode(PortListReply.self, r).ports
        let key = { (r: PortRow) in "\(r.proto.rawValue)/\(r.port)" }
        let byKey = Dictionary(grouping: rows, by: key)
        // sshd shares launchd's socket, so only the service holds 22.
        #expect(byKey["tcp/22"]?.map(\.holderName) == ["com.openssh.sshd"])
        #expect(byKey["tcp/22"]?.first?.pid == 140)
        #expect(byKey["udp/5353"]?.first?.holderKind == .serviceManager)
        #expect(byKey["tcp/32400"]?.first?.holderName == "com.plexapp.plexmediaserver")
        #expect(byKey["tcp/49152"]?.first?.holderKind == .unknown)
    }

    @Test func aFailedProcessListIs503ForBothLists() async throws {
        let reader = sampleMachine()
        reader.failProcesses = ReadFailed()
        let (s, _) = sampler(reader)
        for list in [ActivityList.processes, .ports] {
            let r = await ask(s, list)
            #expect(r.status == 503)
            let body = try #require(try JSONSerialization.jsonObject(with: r.body) as? [String: String])
            #expect(body == ["error": "Cannot read the list of processes: operation not permitted"])
        }
    }

    @Test func aFailedKernelTableIs503ForPortsOnly() async throws {
        let reader = sampleMachine()
        reader.failPorts = ReadFailed()
        let (s, _) = sampler(reader)
        #expect(await ask(s, .processes).status == 200)
        let r = await ask(s, .ports)
        #expect(r.status == 503)
        let body = try #require(try JSONSerialization.jsonObject(with: r.body) as? [String: String])
        #expect(body["error"] == "Cannot read the kernel's port table: operation not permitted")
    }

    @Test func noLabelsMeansOnlyAppsAreGrouped() async throws {
        let (s, _) = sampler(labels: [:])
        let reply = try decode(ProcessListReply.self, await ask(s, .processes))
        #expect(reply.processes.compactMap(\.group).allSatisfy { $0.kind == .app })
    }

    @Test func nothingIsReadWithoutARequest() async throws {
        let reader = sampleMachine()
        let (s, _) = sampler(reader)
        try await Task.sleep(for: .milliseconds(50))
        #expect(reader.processReads == 0)
        _ = await ask(s, .processes)
        #expect(reader.processReads == 1)
    }

    @Test func repliesComeOnTheSamplersOwnQueue() async {
        let (s, _) = sampler()
        let q = s.queue
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            s.reply(.ports) { _ in
                dispatchPrecondition(condition: .onQueue(q))
                c.resume()
            }
        }
    }

    // MARK: Reuse and shared reads

    @Test func aSampleUnderOneAndAHalfSecondsIsReusedWithItsAge() async throws {
        let reader = sampleMachine()
        let (s, _) = sampler(reader)
        let first = try decode(ProcessListReply.self, await ask(s, .processes))
        #expect(first.ageMs == 0)
        clock.advance(1.2)
        let again = try decode(ProcessListReply.self, await ask(s, .processes))
        let ports = try decode(PortListReply.self, await ask(s, .ports))
        #expect(reader.processReads == 1)
        #expect(again.at == first.at && again.ageMs == 1200 && ports.ageMs == 1200)
        #expect(again.processes == first.processes)
        clock.advance(0.3)
        _ = await ask(s, .processes)
        #expect(reader.processReads == 2)
    }

    @Test func theSplicedBodyMatchesTheEncodedReply() async throws {
        let (s, _) = sampler()
        clock.advance(0)
        let r = await ask(s, .processes)
        let reply = try decode(ProcessListReply.self, r)
        #expect(r.body == (try WireJSON.encoder().encode(reply)))
        #expect(r.headers.first { $0.0 == "Content-Type" }?.1 == "application/json")
        let p = await ask(s, .ports)
        #expect(p.body == (try WireJSON.encoder().encode(try decode(PortListReply.self, p))))
    }

    @Test func requestsWaitingDuringAReadShareIt() async throws {
        let reader = sampleMachine()
        let (s, _) = sampler(reader)
        // Hold the queue as a long read would, then send many requests; the clock moves past
        // the reuse window while they wait.
        let gate = DispatchSemaphore(value: 0)
        s.queue.async { gate.wait() }
        let statuses = StatusBox()
        let all = DispatchGroup()
        for i in 0..<20 {
            all.enter()
            s.reply(i.isMultiple(of: 2) ? .processes : .ports) { r in statuses.add(r.status); all.leave() }
        }
        clock.advance(3)
        gate.signal()
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            all.notify(queue: .global()) { c.resume() }
        }
        #expect(reader.processReads == 1)
        #expect(statuses.all == Array(repeating: 200, count: 20))
    }

    // MARK: Processor use

    @Test func processorUseIsTimeSpentOverElapsedTimesCores() async throws {
        let reader = FakeProcessReader([rawProc(10, path: "/usr/local/bin/a", cpu: 1_000_000_000)])
        let (s, _) = sampler(reader)
        let first = try decode(ProcessListReply.self, await ask(s, .processes))
        #expect(first.processes[0].cpuState == .measuring && first.processes[0].cpuPercent == nil)
        // 2 s of processor time over 2 s on 8 cores = 12.5 % of the whole Mac.
        reader.procs = [rawProc(10, path: "/usr/local/bin/a", cpu: 3_000_000_000)]
        clock.advance(2)
        let second = try decode(ProcessListReply.self, await ask(s, .processes))
        #expect(second.processes[0].cpuState == .measured)
        #expect(second.processes[0].cpuPercent == 12.5)
    }

    @Test func aReusedNumberWithANewStartTimeIsMeasuring() async throws {
        let reader = FakeProcessReader([rawProc(10, path: "/usr/local/bin/a", cpu: 1_000_000)])
        let (s, _) = sampler(reader)
        _ = await ask(s, .processes)
        reader.procs = [rawProc(10, path: "/usr/local/bin/b", started: samplerT0.addingTimeInterval(1), cpu: 2_000_000)]
        clock.advance(2)
        let r = try decode(ProcessListReply.self, await ask(s, .processes))
        #expect(r.processes[0].cpuState == .measuring && r.processes[0].cpuPercent == nil)
    }

    @Test func aCounterOverTenSecondsOldIsMeasuring() async throws {
        let reader = FakeProcessReader([rawProc(10, path: "/usr/local/bin/a", cpu: 1_000_000)])
        let (s, _) = sampler(reader)
        _ = await ask(s, .processes)
        clock.advance(10.5)
        reader.procs = [rawProc(10, path: "/usr/local/bin/a", cpu: 2_000_000)]
        let r = try decode(ProcessListReply.self, await ask(s, .processes))
        #expect(r.processes[0].cpuState == .measuring)
        // The next sample, within 10 s, measures from this one.
        clock.advance(2)
        let next = try decode(ProcessListReply.self, await ask(s, .processes))
        #expect(next.processes[0].cpuState == .measured && next.processes[0].cpuPercent == 0)
    }

    @Test func anUnreadableTimeIsUnknown() async throws {
        let reader = FakeProcessReader([rawProc(10, path: "/usr/local/bin/a", cpu: nil)])
        let (s, _) = sampler(reader)
        _ = await ask(s, .processes)
        clock.advance(2)
        let r = try decode(ProcessListReply.self, await ask(s, .processes))
        #expect(r.processes[0].cpuState == .unknown && r.processes[0].cpuPercent == nil)
    }

    /// Over random pairs of samples, a figure is shown only for a process the previous sample read
    /// (same pid and start time), and it always lies between 0 and 100 %.
    @Test("processor use is never invented") func processorUseIsNeverInvented() async throws {
        var g = SystemRandomNumberGenerator()
        for _ in 0..<200 {
            let clock = SharedClock()
            let reader = FakeProcessReader()
            let s = ActivitySampler(reader: reader, catalog: FakeLaunchdCatalog(), clock: { clock.now },
                                    cores: Int.random(in: 1...16, using: &g))
            func randomProcs() -> [RawProcess] {
                (0..<Int.random(in: 0...12, using: &g)).map { _ in
                    rawProc(Int32.random(in: 1...8, using: &g), path: "/usr/local/bin/x",
                            started: samplerT0.addingTimeInterval(-Double(Int.random(in: 0...2, using: &g))),
                            cpu: Bool.random(using: &g) ? nil : UInt64.random(in: 0...50_000_000_000, using: &g))
                }
            }
            func unique(_ p: [RawProcess]) -> [RawProcess] {
                var seen: Set<Int32> = []
                return p.filter { seen.insert($0.pid).inserted }
            }
            let before = unique(randomProcs())
            reader.procs = before
            _ = await ask(s, .processes)
            clock.advance(Double.random(in: 1.5...12, using: &g))
            reader.procs = unique(randomProcs())
            let reply = try decode(ProcessListReply.self, await ask(s, .processes))
            let earlier = Set(before.filter { $0.cpuTimeNs != nil }.map { "\($0.pid)@\($0.startedAt.timeIntervalSince1970)" })
            for row in reply.processes {
                let known = earlier.contains("\(row.pid)@\(row.startedAt.timeIntervalSince1970)")
                if !known { #expect(row.cpuState != .measured) }
                if row.cpuState == .measured {
                    let v = try #require(row.cpuPercent)
                    #expect(v >= 0 && v <= 100)
                } else {
                    #expect(row.cpuPercent == nil)
                }
            }
        }
    }
}

final class StatusBox: @unchecked Sendable {
    private let lock = NSLock()
    private var s: [Int] = []
    func add(_ v: Int) { lock.lock(); s.append(v); lock.unlock() }
    var all: [Int] { lock.lock(); defer { lock.unlock() }; return s }
}
