import Foundation
import GolemCore
import Testing
@testable import golemd

/// Records each question and answers when told to.
final class FakeFrontPages: FrontPageAsking, @unchecked Sendable {
    private let lock = NSLock()
    private var asked: [UInt16] = []
    private var waiting: [(port: UInt16, done: @Sendable (Bool) -> Void)] = []

    /// Every port asked so far, in order.
    var ports: [UInt16] { lock.withLock { asked } }
    /// Ports asked and not answered yet.
    var open: [UInt16] { lock.withLock { waiting.map(\.port) } }

    func ask(port: UInt16, done: @escaping @Sendable (Bool) -> Void) {
        lock.withLock { asked.append(port); waiting.append((port, done)) }
    }

    func answer(_ port: UInt16, _ web: Bool) {
        let done = lock.withLock { () -> (@Sendable (Bool) -> Void)? in
            guard let i = waiting.firstIndex(where: { $0.port == port }) else { return nil }
            return waiting.remove(at: i).done
        }
        done?(web)
    }
}

/// A checker on its own queue with a fake client and clock.
private final class Rig {
    let pages = FakeFrontPages()
    let clock = SharedClock()
    let queue = DispatchQueue(label: "test.web-apps")
    let checker: WebAppChecker

    init() { checker = WebAppChecker(client: pages, queue: queue, clock: { [clock] in clock.now }) }

    func check(_ rows: [PortRow]) { queue.sync { checker.check(rows) } }
    /// Lists the ports again once new ones may be asked.
    func settle(_ rows: [PortRow]) { clock.advance(WebAppChecker.settleFor); check(rows) }
    func known(_ row: PortRow) -> Bool? { queue.sync { checker.answer(for: row) } }
    func answer(_ port: UInt16, _ web: Bool) { pages.answer(port, web); queue.sync {} }
}

private func row(_ port: UInt16, _ proto: PortProtocol = .tcp, reach: PortReach? = .network, pid: Int32? = 100) -> PortRow {
    PortRow(port: port, proto: proto, reach: reach, holderName: "app", holderKind: .process, pid: pid, startedAt: nil)
}

@Suite("Web app checker")
struct WebAppCheckerTests {
    @Test func somePortsAreNeverAsked() {
        let r = Rig()
        let never = [22, 445, 548, 5900, 1433, 1521, 3306, 5432, 5672, 6379, 9092, 11211, 27017, WebServer.port].map { row($0) }
            + [row(8000, .udp), row(8001, reach: nil)]
        r.check(never + [row(8096), row(5000, reach: .local)])
        #expect(Set(r.pages.ports) == [8096, 5000])
        for n in never { #expect(r.known(n) == nil) }
    }

    @Test func aWebAppIsAskedOnce() {
        let r = Rig()
        r.check([row(8096)])
        #expect(r.known(row(8096)) == nil)
        r.answer(8096, true)
        #expect(r.known(row(8096)) == true)
        for _ in 0..<20 { r.clock.advance(30); r.check([row(8096)]) }
        #expect(r.pages.ports == [8096])
        #expect(r.known(row(8096)) == true)
    }

    @Test func othersAreAskedAgainAfterLongerWaits() {
        let r = Rig()
        r.check([row(9000)])
        for wait in [5, 10, 20, 40, 60, 60, 60] as [TimeInterval] {
            r.answer(9000, false)
            #expect(r.known(row(9000)) == false)
            let before = r.pages.ports.count
            r.clock.advance(wait - 1); r.check([row(9000)])
            #expect(r.pages.ports.count == before, "asked before \(wait) s")
            r.clock.advance(1); r.check([row(9000)])
            #expect(r.pages.ports.count == before + 1, "not asked after \(wait) s")
        }
        // An app that has started by now gets its link.
        r.answer(9000, true)
        #expect(r.known(row(9000)) == true)
    }

    @Test func aNewHolderIsAskedAfresh() {
        let r = Rig()
        r.check([row(8096)])
        r.answer(8096, true)
        #expect(r.known(row(8096, pid: 200)) == nil)
        r.check([row(8096, pid: 200)])
        r.settle([row(8096, pid: 200)])
        #expect(r.pages.ports == [8096, 8096])
        r.answer(8096, false)
        #expect(r.known(row(8096, pid: 200)) == false)
    }

    @Test func anAnswerForAnEarlierHolderIsDropped() {
        let r = Rig()
        r.check([row(8096)])
        r.check([row(8096, pid: 200)])
        r.settle([row(8096, pid: 200)])
        #expect(r.pages.ports == [8096])   // one at a time, even for a new holder
        r.answer(8096, true)
        #expect(r.known(row(8096, pid: 200)) == nil)
        r.check([row(8096, pid: 200)])
        #expect(r.pages.ports == [8096, 8096])
    }

    @Test func aPortThatLeftTheListIsForgotten() {
        let r = Rig()
        r.check([row(8096)])
        r.answer(8096, true)
        r.check([])
        r.check([row(8096)])
        #expect(r.known(row(8096)) == nil)
        r.settle([row(8096)])
        #expect(r.pages.ports == [8096, 8096])
    }

    /// Coming back to the list keeps every link in place while the ports are asked again.
    @Test func portsAreAskedAgainAfterALongPause() {
        let r = Rig()
        r.check([row(8096)])
        r.answer(8096, true)
        r.clock.advance(60)
        r.check([row(8096)])
        #expect(r.pages.ports == [8096])
        r.clock.advance(61)
        #expect(r.pages.ports == [8096])   // time alone asks nothing
        r.check([row(8096)])
        #expect(r.pages.ports == [8096, 8096])
        #expect(r.known(row(8096)) == true)
        r.answer(8096, false)
        #expect(r.known(row(8096)) == false)
    }

    /// A test run's temporary port is gone before anything is sent to it.
    @Test func aPortThatJustOpenedIsLeftAloneAtFirst() {
        let r = Rig()
        r.check([row(8096)])
        for _ in 0..<5 {
            r.check([row(8096), row(52001)])
            r.clock.advance(0.5)
        }
        r.check([row(8096)])
        #expect(r.pages.ports == [8096])

        r.check([row(8096), row(3000)])
        r.clock.advance(WebAppChecker.settleFor - 0.1); r.check([row(8096), row(3000)])
        #expect(r.pages.ports == [8096])
        r.clock.advance(0.1); r.check([row(8096), row(3000)])
        #expect(r.pages.ports == [8096, 3000])
    }

    @Test func atMostEightAtATime() {
        let r = Rig()
        let rows = (8001...8020).map { row(UInt16($0)) }
        r.check(rows)
        r.check(rows)
        #expect(r.pages.open.count == 8)
        for p in r.pages.open { r.answer(p, true) }
        r.check(rows)
        #expect(Set(r.pages.ports) == Set(8001...8016))
    }

    /// For any order of lists, answers and clock steps, the limits hold.
    @Test(arguments: [1, 42, 0xDEAD_BEEF] as [UInt64])
    func limitsHold(seed: UInt64) {
        var g = SplitMix(seed)
        let ports: [UInt16] = [22, 3306, 6379, WebServer.port] + (8001...8014)
        for _ in 0..<60 {
            let r = Rig()
            // What was answered "no", and how often in a row.
            var noAt: [UInt16: Date] = [:]
            var misses: [UInt16: Int] = [:]
            var listedAt = r.clock.now
            var round = 0                    // counts the long pauses
            var askedIn: [UInt16: Int] = [:]
            for _ in 0..<60 {
                switch Int.random(in: 0...3, using: &g) {
                case 0: r.clock.advance(Double(Int.random(in: 0...30, using: &g)))
                case 1:
                    guard let p = r.pages.open.randomElement(using: &g) else { continue }
                    let web = Bool.random(using: &g)
                    r.answer(p, web)
                    // An answer to a question from before a long pause is dropped.
                    let late = askedIn[p] != round
                    if !late, !web {
                        noAt[p] = r.clock.now
                        misses[p, default: 0] += 1
                    }
                default:
                    if r.clock.now.timeIntervalSince(listedAt) > WebAppChecker.recheckAfter { noAt = [:]; misses = [:]; round += 1 }
                    listedAt = r.clock.now
                    let before = r.pages.ports.count
                    r.check(ports.map { row($0) })
                    let open = r.pages.open
                    #expect(open.count <= WebAppChecker.maxRunning && Set(open).count == open.count)
                    for p in r.pages.ports.dropFirst(before) {
                        askedIn[p] = round
                        #expect(p > 8000 && p != WebServer.port)
                        if let t = noAt[p] {
                            let wait = WebAppChecker.waits[min(misses[p]!, WebAppChecker.waits.count) - 1]
                            #expect(r.clock.now.timeIntervalSince(t) >= wait, "\(p) asked before \(wait) s")
                        }
                    }
                }
            }
        }
    }
}
