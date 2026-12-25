import Foundation
import JavaScriptCore
import Testing
import GolemCore
@testable import golemd

// The web console's list logic, run in JavaScriptCore straight from the bundled `index.html`, so the
// tests cover the code the browser gets.

/// The `list-logic` block of the bundled page, loaded into a fresh JavaScript context.
struct ListLogic {
    let context: JSContext

    /// The text between the `list-logic start` and `list-logic end` comments of the page.
    static func block() throws -> String {
        let page = String(decoding: PackageResources.index_html, as: UTF8.self)
        let start = try #require(page.range(of: "// list-logic start"), "no list-logic start marker")
        let end = try #require(page.range(of: "// list-logic end"), "no list-logic end marker")
        try #require(start.upperBound <= end.lowerBound, "markers out of order")
        return String(page[start.upperBound..<end.lowerBound])
    }

    init() throws {
        let context = try #require(JSContext())
        var failure: String?
        context.exceptionHandler = { _, value in failure = value?.toString() }
        context.evaluateScript("\"use strict\";\n" + (try Self.block()))
        try #require(failure == nil, "list-logic block threw: \(failure ?? "")")
        // Nothing in the block may reach for the page.
        let dom = context.evaluateScript("typeof document")?.toString()
        try #require(dom == "undefined")
        self.context = context
    }

    /// Runs `expression`, which must produce a JSON-serialisable value, and decodes it.
    func eval<T: Decodable>(_ expression: String, as: T.Type = T.self) throws -> T {
        var failure: String?
        context.exceptionHandler = { _, value in failure = value?.toString() }
        let json = context.evaluateScript("JSON.stringify(\(expression))")?.toString() ?? "null"
        try #require(failure == nil, "\(expression): \(failure ?? "")")
        return try JSONDecoder().decode(T.self, from: Data(json.utf8))
    }

    /// A JSON literal for use inside an expression.
    static func json<T: Encodable>(_ value: T) throws -> String {
        String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
    }
}

/// A process row as `/api/processes` sends it (only the fields the logic reads).
struct WireProcess: Codable, Equatable {
    var pid: Int32
    var started_at: String
    var name: String
    var path: String?
    var user: String?
    var cpu_percent: Double?
    var cpu_state: String
    var memory_bytes: UInt64?
    var system: Bool = false

    var key: String { "\(pid)@\(started_at)" }
}

private func iso(_ seconds: Int) -> String {
    ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: 1_800_000_000 + Double(seconds)))
}

private func proc(_ pid: Int32, _ name: String, cpu: Double? = nil, state: String = "measured",
                  mem: UInt64? = nil, user: String? = "owner", path: String? = nil, started: Int = 0) -> WireProcess {
    WireProcess(pid: pid, started_at: iso(started), name: name, path: path, user: user,
                cpu_percent: state == "measured" ? cpu : nil, cpu_state: state, memory_bytes: mem)
}

/// Sorts `rows` by `sort` in JavaScript and returns the process numbers in order.
private func sorted(_ js: ListLogic, _ rows: [WireProcess], _ sort: String) throws -> [Int32] {
    try js.eval("sortEntries(\(ListLogic.json(rows)).map(processEntry), \(ListLogic.json(sort))).map(e => e.pid)")
}

// MARK: - Worked examples

@Suite("List logic: sorting, search and held order")
struct ListLogicExampleTests {
    @Test func blockIsMarkedAndFreeOfTheDOM() throws {
        let block = try ListLogic.block()
        #expect(!block.contains("document."))
        #expect(!block.contains("window."))
        _ = try ListLogic()
    }

    @Test func processorUseSortsHighestFirstWithMeasuringAndUnknownLast() throws {
        let js = try ListLogic()
        let rows = [
            proc(1, "a", cpu: 5), proc(2, "b", state: "measuring"), proc(3, "c", cpu: 40),
            proc(4, "d", state: "unknown"), proc(5, "e", cpu: 0),
        ]
        #expect(try sorted(js, rows, "cpu") == [3, 1, 5, 2, 4])
    }

    @Test func memorySortsHighestFirstWithUnknownLast() throws {
        let js = try ListLogic()
        let rows = [proc(1, "a", mem: 10), proc(2, "b"), proc(3, "c", mem: 300), proc(4, "d", mem: 20)]
        #expect(try sorted(js, rows, "memory") == [3, 4, 1, 2])
    }

    @Test func runningTimeSortsLongestFirst() throws {
        let js = try ListLogic()
        let rows = [proc(1, "a", started: 50), proc(2, "b", started: -100), proc(3, "c", started: 10)]
        #expect(try sorted(js, rows, "time") == [2, 3, 1])
    }

    @Test func nameUserAndNumberSortAscending() throws {
        let js = try ListLogic()
        let rows = [
            proc(30, "safari", user: "root"), proc(4, "Finder", user: nil), proc(12, "bash", user: "owner"),
        ]
        #expect(try sorted(js, rows, "name") == [12, 4, 30])     // case ignored
        #expect(try sorted(js, rows, "pid") == [4, 12, 30])
        #expect(try sorted(js, rows, "user") == [12, 30, 4])     // unknown user last
    }

    @Test func tiesBreakByNameThenNumber() throws {
        let js = try ListLogic()
        let rows = [proc(9, "b", cpu: 1), proc(7, "a", cpu: 1), proc(3, "b", cpu: 1), proc(5, "x", state: "unknown")]
        #expect(try sorted(js, rows, "cpu") == [7, 3, 9, 5])
    }

    @Test func sortingLeavesTheInputAsItIs() throws {
        let js = try ListLogic()
        let rows = [proc(2, "b", cpu: 1), proc(1, "a", cpu: 9)]
        let input: [Int32] = try js.eval("""
            (() => { const l = \(ListLogic.json(rows)).map(processEntry); sortEntries(l, "cpu"); return l.map(e => e.pid); })()
            """)
        #expect(input == [2, 1])
    }

    @Test(arguments: [
        ("saf", true), ("SAFARI", true), ("4242", true), ("42", true), ("/applications", true),
        ("Safari.app/Contents", true), ("  safari  ", true), ("", true), ("chrome", false), ("4243", false),
    ])
    func searchMatchesNameNumberOrLocationIgnoringCase(text: String, matches: Bool) throws {
        let js = try ListLogic()
        let p = proc(4242, "Safari", path: "/Applications/Safari.app/Contents/MacOS/Safari")
        #expect(try js.eval("processMatches(\(ListLogic.json(p)), \(ListLogic.json(text)))") == matches)
    }

    @Test func searchCopesWithAnUnknownLocation() throws {
        let js = try ListLogic()
        let p = proc(0, "kernel_task", path: nil)
        #expect(try js.eval("processMatches(\(ListLogic.json(p)), \"kernel\")") == true)
        #expect(try js.eval("processMatches(\(ListLogic.json(p)), \"/usr\")") == false)
    }

    @Test func aHeldOrderKeepsPlacesMarksEndedAndAppendsNewcomers() throws {
        let js = try ListLogic()
        let shown = [proc(1, "a", cpu: 1), proc(2, "b", cpu: 50), proc(3, "c", cpu: 20)]
        let now = [proc(3, "c", cpu: 90), proc(1, "a", cpu: 80), proc(5, "e", cpu: 1), proc(4, "d", cpu: 70)]
        struct Out: Decodable { let pid: Int32; let ended: Bool; let cpu: Double? }
        let out: [Out] = try js.eval("""
            holdOrder(\(ListLogic.json(shown)).map(processEntry), \(ListLogic.json(now)).map(processEntry), "cpu")
              .map(e => ({ pid: e.pid, ended: e.ended, cpu: e.cpu }))
            """)
        #expect(out.map(\.pid) == [1, 2, 3, 4, 5])
        #expect(out.map(\.ended) == [false, true, false, false, false])
        #expect(out[0].cpu == 80)   // figures update in place
        #expect(out[2].cpu == 90)
    }

    @Test func aReusedNumberWithANewStartIsANewEntry() throws {
        let js = try ListLogic()
        let shown = [proc(7, "old", started: 0)]
        let now = [proc(7, "new", started: 30)]
        struct Out: Decodable { let name: String; let ended: Bool }
        let out: [Out] = try js.eval("""
            holdOrder(\(ListLogic.json(shown)).map(processEntry), \(ListLogic.json(now)).map(processEntry), "cpu")
              .map(e => ({ name: e.name, ended: e.ended }))
            """)
        #expect(out.map(\.name) == ["old", "new"])
        #expect(out.map(\.ended) == [true, false])
    }
}

// MARK: - Randomised checks over seeded inputs

private let seeds: [UInt64] = [1, 42, 0xDEAD_BEEF]
private let iterations = 150

/// Deterministic SplitMix64 generator.
private struct Seeded: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

private func randomRows(_ g: inout Seeded, count: Int, pidRange: ClosedRange<Int32> = 1...400) -> [WireProcess] {
    var pids = Set<Int32>()
    while pids.count < count { pids.insert(Int32.random(in: pidRange, using: &g)) }
    let names = ["a", "B", "b", "c", "Ab", "aB", "z"]
    return pids.shuffled(using: &g).map { pid in
        let state = ["measured", "measured", "measuring", "unknown"].randomElement(using: &g)!
        return proc(pid, names.randomElement(using: &g)!,
                    cpu: Double(Int.random(in: 0...4, using: &g)) * 12.5, state: state,
                    mem: Bool.random(using: &g) ? UInt64(Int.random(in: 0...3, using: &g)) * 1000 : nil,
                    user: [nil, "root", "owner", "_www"].randomElement(using: &g)!,
                    started: Int.random(in: 0...3, using: &g) * 60)
    }
}

/// The value `p` sorts on; nil for measuring or unknown.
private enum Key: Comparable { case num(Double), text(String) }

private func key(_ p: WireProcess, _ sort: String) -> Key? {
    switch sort {
    case "cpu": return p.cpu_state == "measured" ? p.cpu_percent.map { .num($0) } : nil
    case "memory": return p.memory_bytes.map { .num(Double($0)) }
    case "time": return .num(-(ISO8601DateFormatter().date(from: p.started_at)!.timeIntervalSince1970))
    case "name": return .text(p.name.lowercased())
    case "pid": return .num(Double(p.pid))
    case "user": return p.user.map { .text($0.lowercased()) }
    default: return nil
    }
}

private let descending: Set<String> = ["cpu", "memory", "time"]

@Suite("Sorting is complete and stable")
struct ListLogicSortPropertyTests {
    @Test(arguments: seeds)
    func sortIsAnOrderedPermutationWithUnknownLast(seed: UInt64) throws {
        let js = try ListLogic()
        var g = Seeded(state: seed)
        for _ in 0..<iterations {
            let rows = randomRows(&g, count: Int.random(in: 0...12, using: &g))
            let byPid = Dictionary(uniqueKeysWithValues: rows.map { ($0.pid, $0) })
            for sort in ["cpu", "memory", "time", "name", "pid", "user"] {
                let out = try sorted(js, rows, sort)
                #expect(out.sorted() == rows.map(\.pid).sorted(), "not a permutation for \(sort)")
                for (x, y) in zip(out, out.dropFirst()) {
                    let a = byPid[x]!, b = byPid[y]!
                    let ka = key(a, sort), kb = key(b, sort)
                    if ka == nil { #expect(kb == nil, "\(sort): unknown \(x) before known \(y)"); continue }
                    guard let ka, let kb else { continue }
                    if ka != kb {
                        #expect(descending.contains(sort) ? ka > kb : ka < kb, "\(sort): \(x) before \(y)")
                    } else if a.name.lowercased() != b.name.lowercased() {
                        #expect(a.name.lowercased() < b.name.lowercased(), "\(sort): tie not broken by name")
                    } else if a.name == b.name {
                        #expect(a.pid < b.pid, "\(sort): tie not broken by number")
                    }
                }
                // Sorting again gives the same result: the order depends only on the entries.
                let again = try sorted(js, rows.reversed(), sort)
                #expect(again == out, "\(sort): order depends on input order")
            }
        }
    }
}

@Suite("A held order does not move")
struct ListLogicHoldPropertyTests {
    @Test(arguments: seeds)
    func shownEntriesKeepTheirOrderAndNewOnesComeAfter(seed: UInt64) throws {
        let js = try ListLogic()
        var g = Seeded(state: seed)
        for _ in 0..<iterations {
            let shown = randomRows(&g, count: Int.random(in: 0...10, using: &g), pidRange: 1...30)
            // The new sample keeps some shown processes (with new figures), drops others, adds new ones.
            var now = shown.filter { _ in Int.random(in: 0..<4, using: &g) != 0 }.map { p -> WireProcess in
                var q = p
                q.cpu_percent = q.cpu_state == "measured" ? Double(Int.random(in: 0...100, using: &g)) : nil
                return q
            }
            let shownKeys = Set(shown.map(\.key))
            now += randomRows(&g, count: Int.random(in: 0...5, using: &g), pidRange: 31...60)
                .filter { !shownKeys.contains($0.key) }
            now.shuffle(using: &g)
            let sort = ["cpu", "memory", "time", "name", "pid", "user"].randomElement(using: &g)!

            struct Out: Decodable { let key: String; let ended: Bool }
            let out: [Out] = try js.eval("""
                holdOrder(\(ListLogic.json(shown)).map(processEntry), \(ListLogic.json(now)).map(processEntry), \(ListLogic.json(sort)))
                  .map(e => ({ key: e.key, ended: e.ended }))
                """)
            let nowKeys = Set(now.map(\.key))
            // Everything shown stays, in the same order, at the front.
            #expect(Array(out.prefix(shown.count)).map(\.key) == shown.map(\.key))
            // Ended means gone from the new sample.
            for o in out.prefix(shown.count) { #expect(o.ended == !nowKeys.contains(o.key)) }
            // Newcomers follow, each exactly once, none ended.
            let tail = out.dropFirst(shown.count)
            #expect(Set(tail.map(\.key)) == nowKeys.subtracting(shownKeys))
            #expect(tail.count == nowKeys.subtracting(shownKeys).count)
            #expect(tail.allSatisfy { !$0.ended })
        }
    }
}

// MARK: - Groups, hidden system processes and the port filter

struct WireGroup: Codable, Equatable { var key: String; var name: String; var kind: String }

/// A process row with a group and the system flag.
struct GroupedProcess: Codable, Equatable {
    var pid: Int32
    var started_at: String
    var name: String
    var path: String?
    var user: String?
    var cpu_percent: Double?
    var cpu_state: String
    var memory_bytes: UInt64?
    var group: WireGroup?
    var system: Bool
}

private func gp(_ pid: Int32, _ name: String, group: WireGroup? = nil, system: Bool = false,
                cpu: Double? = nil, state: String = "measured", mem: UInt64? = nil,
                user: String? = "owner", started: Int = 0, path: String? = nil) -> GroupedProcess {
    GroupedProcess(pid: pid, started_at: iso(started), name: name, path: path, user: user,
                   cpu_percent: state == "measured" ? cpu : nil, cpu_state: state, memory_bytes: mem,
                   group: group, system: system)
}

private let safari = WireGroup(key: "app:/Applications/Safari.app", name: "Safari", kind: "app")
private let sshd = WireGroup(key: "service:com.openssh.sshd", name: "com.openssh.sshd", kind: "service")

struct Built: Decodable {
    struct Entry: Decodable {
        let kind: String
        let key: String
        let name: String
        let pid: Int32
        let count: Int?
        let cpu: Double?
        let cpuState: String
        let cpuAtLeast: Bool?
        let mem: Double?
        let memAtLeast: Bool?
        let start: Double?
        let user: String?
        let severalUsers: Bool?
        let members: [Member]?
    }
    struct Member: Decodable { let pid: Int32 }
    struct Hidden: Decodable {
        let count: Int
        let keys: [String]
        let cpu: Double?
        let cpuState: String
        let cpuAtLeast: Bool
        let mem: Double?
        let memAtLeast: Bool
        let matches: Int
    }
    let entries: [Entry]
    let hidden: Hidden
}

private func build(_ js: ListLogic, _ rows: [GroupedProcess], search: String = "", grouped: Bool = true,
                   showSystem: Bool = false) throws -> Built {
    let opts = "{search: \(try ListLogic.json(search)), grouped: \(grouped), showSystem: \(showSystem)}"
    return try js.eval("""
        (() => { const r = buildProcessList(\(ListLogic.json(rows)), \(opts));
          return { hidden: r.hidden, entries: r.entries.map(e => Object.assign({}, e, {
            row: undefined, members: e.members && e.members.map(m => ({ pid: m.pid })) })) }; })()
        """)
}

@Suite("List logic: groups, hidden counts and ports")
struct ListLogicGroupTests {
    @Test func aGroupTotalsItsMembersWithCountEarliestStartAndUser() throws {
        let js = try ListLogic()
        let rows = [
            gp(10, "Safari", group: safari, cpu: 10, mem: 100, started: 0),
            gp(11, "WebContent", group: safari, cpu: 5, mem: 50, started: -300),
            gp(20, "zsh", cpu: 1, mem: 7),
        ]
        let out = try build(js, rows)
        #expect(out.entries.count == 2)
        let g = try #require(out.entries.first { $0.kind == "group" })
        #expect(g.name == "Safari" && g.count == 2 && g.cpu == 15 && g.mem == 150)
        #expect(g.cpuAtLeast == false && g.memAtLeast == false)
        #expect(g.members?.map(\.pid).sorted() == [10, 11])
        #expect(g.user == "owner" && g.severalUsers == false)
        #expect(g.start == Double(1_800_000_000 - 300) * 1000)
        #expect(out.entries.contains { $0.kind == "process" && $0.pid == 20 })
    }

    @Test func aGroupWithSeveralUsersSaysSo() throws {
        let js = try ListLogic()
        let rows = [gp(1, "a", group: sshd, user: "root"), gp(2, "b", group: sshd, user: "owner")]
        let g = try #require(try build(js, rows).entries.first)
        #expect(g.user == nil && g.severalUsers == true)
    }

    @Test func anUnknownOrMeasuringMemberMakesTheTotalAFloor() throws {
        let js = try ListLogic()
        let rows = [gp(1, "a", group: safari, cpu: 4, mem: 10), gp(2, "b", group: safari, state: "measuring")]
        let g = try #require(try build(js, rows).entries.first)
        #expect(g.cpu == 4 && g.cpuAtLeast == true)
        #expect(g.mem == 10 && g.memAtLeast == true)
        #expect(try js.eval("cpuText(4, 'measured', true)") == "at least 4.0 %")
        #expect(try js.eval("memText(10e6, true)") == "at least 10 MB")
    }

    @Test func aTotalWithNoKnownMemberIsMeasuringOrUnknown() throws {
        let js = try ListLogic()
        let measuring = try #require(try build(js, [gp(1, "a", group: safari, state: "measuring"),
                                                    gp(2, "b", group: safari, state: "unknown")]).entries.first)
        #expect(measuring.cpu == nil && measuring.cpuState == "measuring" && measuring.mem == nil)
        let unknown = try #require(try build(js, [gp(1, "a", group: safari, state: "unknown")]).entries.first)
        #expect(unknown.cpuState == "unknown")
        #expect(try js.eval("cpuText(null, 'measuring', false)") == "Measuring")
        #expect(try js.eval("cpuText(null, 'unknown', false)") == "Unknown")
        #expect(try js.eval("memText(null, false)") == "Unknown")
        #expect(try js.eval("[cpuText(0.44, 'measured', false), cpuText(12.6, 'measured', false), memText(1.25e9, false)]")
                == ["0.4 %", "13 %", "1.3 GB"])
    }

    @Test func groupSwitchOffShowsEveryProcessOnItsOwn() throws {
        let js = try ListLogic()
        let rows = [gp(1, "a", group: safari), gp(2, "b", group: safari), gp(3, "c")]
        let out = try build(js, rows, grouped: false)
        #expect(out.entries.map(\.kind) == ["process", "process", "process"])
        #expect(out.entries.map(\.pid).sorted() == [1, 2, 3])
    }

    @Test func hiddenSystemProcessesAreCountedAndNeverJoinAVisibleGroup() throws {
        let js = try ListLogic()
        let rows = [
            gp(1, "Safari", group: safari, cpu: 2, mem: 10),
            gp(2, "SafariHelper", group: safari, system: true, cpu: 30, mem: 300),
            gp(3, "launchd", system: true, cpu: 1, mem: 5),
            gp(4, "mds", system: true, state: "measuring", mem: nil),
        ]
        let out = try build(js, rows)
        let g = try #require(out.entries.first)
        #expect(out.entries.count == 1 && g.count == 1 && g.cpu == 2 && g.mem == 10)
        #expect(out.hidden.count == 3)
        #expect(out.hidden.cpu == 31 && out.hidden.cpuAtLeast == true)
        #expect(out.hidden.mem == 305 && out.hidden.memAtLeast == true)
        #expect(out.hidden.matches == 0)

        let all = try build(js, rows, showSystem: true)
        #expect(all.hidden.count == 0)
        #expect(all.entries.first { $0.kind == "group" }?.count == 2)
    }

    @Test func searchCountsMatchingHiddenProcesses() throws {
        let js = try ListLogic()
        let rows = [gp(1, "mdworker", system: true), gp(2, "mds", system: true), gp(3, "launchd", system: true),
                    gp(4, "md-viewer")]
        let out = try build(js, rows, search: "MD")
        #expect(out.entries.map(\.pid) == [4])
        #expect(out.hidden.matches == 2)
        #expect(out.hidden.count == 3)
    }

    @Test func aGroupMatchesByNameOrAnyMemberAndKeepsItsWholeTotals() throws {
        let js = try ListLogic()
        let rows = [gp(1, "Safari", group: safari, cpu: 1), gp(2, "com.apple.WebKit.Networking", group: safari, cpu: 2),
                    gp(3, "zsh", cpu: 3)]
        let byMember = try build(js, rows, search: "networking")
        #expect(byMember.entries.count == 1)
        #expect(byMember.entries[0].count == 2 && byMember.entries[0].cpu == 3)
        let byName = try build(js, rows, search: "safari")
        #expect(byName.entries.count == 1 && byName.entries[0].count == 2)
        #expect(try build(js, rows, search: "nothing").entries.isEmpty)
    }

    @Test func groupsSortByTheirTotals() throws {
        let js = try ListLogic()
        let rows = [gp(1, "a", group: safari, cpu: 5), gp(2, "b", group: safari, cpu: 6), gp(3, "zsh", cpu: 10)]
        let order: [String] = try js.eval("""
            sortEntries(buildProcessList(\(ListLogic.json(rows)), {}).entries, "cpu").map(e => e.name)
            """)
        #expect(order == ["Safari", "zsh"])
    }

    struct PortWire: Codable { var port: Int; var `protocol`: String; var holder_name: String? }
    struct PortsOut: Decodable { let ports: [PortWire]; let hiddenByFilter: Int }

    private func ports(_ js: ListLogic, _ rows: [PortWire], search: String = "", filter: String = "all") throws -> PortsOut {
        try js.eval("buildPortList(\(ListLogic.json(rows)), {search: \(ListLogic.json(search)), filter: \(ListLogic.json(filter))})")
    }

    @Test func thePortFilterSplitsAt49152AndCountsWhatItHides() throws {
        let js = try ListLogic()
        let rows = [PortWire(port: 49152, protocol: "tcp", holder_name: "rapportd"),
                    PortWire(port: 22, protocol: "tcp", holder_name: "launchd"),
                    PortWire(port: 49151, protocol: "udp", holder_name: nil),
                    PortWire(port: 22, protocol: "udp", holder_name: nil),
                    PortWire(port: 65535, protocol: "udp", holder_name: "x")]
        let all = try ports(js, rows)
        #expect(all.ports.map { "\($0.port)/\($0.protocol)" } == ["22/tcp", "22/udp", "49151/udp", "49152/tcp", "65535/udp"])
        #expect(all.hiddenByFilter == 0)
        let fixed = try ports(js, rows, filter: "fixed")
        #expect(fixed.ports.map(\.port) == [22, 22, 49151] && fixed.hiddenByFilter == 2)
        let dynamic = try ports(js, rows, filter: "dynamic")
        #expect(dynamic.ports.map(\.port) == [49152, 65535] && dynamic.hiddenByFilter == 3)
    }

    @Test func portSearchCoversNumberAndHolder() throws {
        let js = try ListLogic()
        let rows = [PortWire(port: 8080, protocol: "tcp", holder_name: "Python"),
                    PortWire(port: 5000, protocol: "tcp", holder_name: "ControlCenter"),
                    PortWire(port: 50001, protocol: "udp", holder_name: nil)]
        #expect(try ports(js, rows, search: "python").ports.map(\.port) == [8080])
        #expect(try ports(js, rows, search: "500").ports.map(\.port) == [5000, 50001])
        let fixedSearch = try ports(js, rows, search: "500", filter: "fixed")
        #expect(fixedSearch.ports.map(\.port) == [5000] && fixedSearch.hiddenByFilter == 1)
    }
}

@Suite("Filtering and totals account for every process")
struct ListLogicAccountingPropertyTests {
    @Test(arguments: seeds)
    func shownPlusHiddenIsTheWholeListOnce(seed: UInt64) throws {
        let js = try ListLogic()
        var g = Seeded(state: seed)
        let groups = [safari, sshd, WireGroup(key: "app:/Applications/Mail.app", name: "Mail", kind: "app")]
        for _ in 0..<iterations {
            var pids = Set<Int32>()
            let n = Int.random(in: 0...15, using: &g)
            while pids.count < n { pids.insert(Int32.random(in: 0...500, using: &g)) }
            let rows = pids.map { pid in
                let state = ["measured", "measuring", "unknown"].randomElement(using: &g)!
                return gp(pid, "p\(pid)", group: Bool.random(using: &g) ? groups.randomElement(using: &g)! : nil,
                          system: Bool.random(using: &g), cpu: Double(Int.random(in: 0...50, using: &g)), state: state,
                          mem: Bool.random(using: &g) ? UInt64(Int.random(in: 1...9, using: &g)) : nil)
            }
            for grouped in [true, false] {
                for showSystem in [true, false] {
                    let out = try build(js, rows, grouped: grouped, showSystem: showSystem)
                    let shown = out.entries.flatMap { $0.members?.map(\.pid) ?? [$0.pid] }
                    let hidden = out.hidden.keys.map { Int32($0.split(separator: "@")[0])! }
                    let all = (shown + hidden).sorted()
                    #expect(all == rows.map(\.pid).sorted(), "grouped \(grouped), system \(showSystem)")
                    #expect(out.hidden.count == hidden.count)
                    if showSystem { #expect(hidden.isEmpty) }
                    else { #expect(Set(hidden) == Set(rows.filter(\.system).map(\.pid))) }
                    // A visible group's total never includes a hidden process.
                    let byPid = Dictionary(uniqueKeysWithValues: rows.map { ($0.pid, $0) })
                    for e in out.entries where e.kind == "group" {
                        let members = (e.members ?? []).map { byPid[$0.pid]! }
                        #expect(members.allSatisfy { showSystem || !$0.system })
                        let known = members.compactMap(\.cpu_percent)
                        if known.isEmpty { #expect(e.cpu == nil) }
                        else {
                            #expect(abs((e.cpu ?? -1) - known.reduce(0, +)) < 1e-9)
                            #expect(e.cpuAtLeast == (known.count < members.count))
                        }
                    }
                }
            }
        }
    }
}

/// A port row as `/api/ports` sends it (only the fields the action rule reads).
private struct ActionRow: Encodable { var port: Int; var `protocol`: String; var reach: String?; var web: Bool? = true }

private func action(_ js: ListLogic, _ row: ActionRow, ownPort: Int = 8420) throws -> String {
    try js.eval("portAction(\(ListLogic.json(row)), \(ownPort))")
}

@Suite("List logic: opening an app from its port")
struct ListLogicOpenTests {
    @Test func consolePortIsTheServersPort() throws {
        #expect(try ListLogic().eval("CONSOLE_PORT", as: Int.self) == Int(WebServer.port))
    }

    @Test func anEmptyPagePortIsTheSchemesDefault() throws {
        let js = try ListLogic()
        #expect(try js.eval("pagePort(\"https:\", \"\")", as: Int.self) == 443)
        #expect(try js.eval("pagePort(\"http:\", \"\")", as: Int.self) == 80)
        #expect(try js.eval("pagePort(\"http:\", \"8420\")", as: Int.self) == 8420)
        #expect(try js.eval("pagePort(\"https:\", \"8443\")", as: Int.self) == 8443)
    }

    @Test(arguments: ["network", "local"])
    func theConsolesOwnPortOffersNothing(reach: String) throws {
        let js = try ListLogic()
        // Direct: the page came from 8420. Over Tailscale it came from 443, and 8420 is still the console.
        #expect(try action(js, ActionRow(port: 8420, protocol: "tcp", reach: reach), ownPort: 8420) == "none")
        #expect(try action(js, ActionRow(port: 8420, protocol: "tcp", reach: reach), ownPort: 443) == "none")
        let row = try ListLogic.json(ActionRow(port: 443, protocol: "tcp", reach: reach))
        #expect(try js.eval("portAction(\(row), pagePort(\"https:\", \"\"))", as: String.self) == "none")
        #expect(try action(js, ActionRow(port: 443, protocol: "tcp", reach: reach)) != "none")
    }

    @Test(arguments: [22, 445, 548, 5900])
    func aSystemPortOffersNothing(port: Int) throws {
        let js = try ListLogic()
        for reach in ["network", "local"] {
            #expect(try action(js, ActionRow(port: port, protocol: "tcp", reach: reach)) == "none")
        }
        #expect(try action(js, ActionRow(port: port + 1, protocol: "tcp", reach: "network")) == "open")
    }

    /// Databases, APIs and ports not asked yet: `web` is false, null or, from an older daemon, missing.
    @Test(arguments: ["network", "local"])
    func aPortWithoutAWebAppOffersNothing(reach: String) throws {
        let js = try ListLogic()
        for web in [#""web":false,"#, #""web":null,"#, ""] {
            let row = "{\(web)\"port\":55433,\"protocol\":\"tcp\",\"reach\":\"\(reach)\"}"
            #expect(try js.eval("portAction(\(row), 8420)", as: String.self) == "none", "\(row)")
        }
        #expect(try action(js, ActionRow(port: 55433, protocol: "tcp", reach: reach)) != "none")
    }

    @Test func anIPv6HostKeepsItsBrackets() throws {
        #expect(try ListLogic().eval("appAddress(\"[fd7a:115c::1]\", 8096)", as: String.self) == "http://[fd7a:115c::1]:8096/")
    }
}

@Suite("Every row gets exactly the action its reach allows")
struct ListLogicPortActionPropertyTests {
    @Test(arguments: seeds)
    func actionFollowsProtocolReachAndOwnPort(seed: UInt64) throws {
        let js = try ListLogic()
        var g = Seeded(state: seed)
        for _ in 0..<iterations {
            let own = [8420, 443, 80, Int.random(in: 1...65535, using: &g)].randomElement(using: &g)!
            let row = ActionRow(port: [own, 8420, 443, 22, 5900, Int.random(in: 1...65535, using: &g)].randomElement(using: &g)!,
                                protocol: ["tcp", "tcp", "udp"].randomElement(using: &g)!,
                                reach: ["network", "local", "unknown", nil].randomElement(using: &g)!,
                                web: [true, true, true, false, nil].randomElement(using: &g)!)
            let isApp = row.web == true && row.protocol == "tcp" && row.port != 8420 && row.port != own
                && ![22, 445, 548, 5900].contains(row.port)
            let expected = isApp && row.reach == "network" ? "open" : isApp && row.reach == "local" ? "hint" : "none"
            #expect(try action(js, row, ownPort: own) == expected, "\(row), page port \(own)")
        }
    }
}

@Suite("The app address keeps the console's host")
struct ListLogicAppAddressPropertyTests {
    @Test(arguments: seeds)
    func addressIsPlainHTTPWithThatHostAndPort(seed: UInt64) throws {
        let js = try ListLogic()
        var g = Seeded(state: seed)
        for _ in 0..<iterations {
            let host: String
            switch Int.random(in: 0...2, using: &g) {
            case 0: host = ["mac.local", "localhost", "golem.tail1234.ts.net", "server-\(Int.random(in: 1...999, using: &g))"].randomElement(using: &g)!
            case 1: host = (0..<4).map { _ in String(Int.random(in: 0...255, using: &g)) }.joined(separator: ".")
            default: host = "[" + (0..<8).map { _ in String(Int.random(in: 0...0xffff, using: &g), radix: 16) }.joined(separator: ":") + "]"
            }
            let port = Int.random(in: 1...65535, using: &g)
            #expect(try js.eval("appAddress(\(ListLogic.json(host)), \(port))", as: String.self) == "http://\(host):\(port)/")
        }
    }
}

@Suite("List logic: running time and ports in words")
struct ListLogicTextTests {
    static let durations: [(Int, String)] = [
        (0, "0 s"), (45, "45 s"), (60, "1 min"), (779, "12 min"), (7500, "2 h 05 min"), (273_659, "3 d 4 h"),
    ]

    @Test(arguments: durations)
    func runningTimeReadsInUnits(seconds: Int, text: String) throws {
        let js = try ListLogic()
        let got: String? = try js.eval("durationText(\(1_000_000 + seconds * 1000), 1000000)")
        #expect(got == text)
    }

    @Test func runningTimeIsUnknownWithoutAStartAndNeverNegative() throws {
        let js = try ListLogic()
        #expect(try js.eval("durationText(1000, null)", as: String?.self) == nil)
        #expect(try js.eval("durationText(NaN, 1000)", as: String?.self) == nil)
        #expect(try js.eval("durationText(1000, 5000)", as: String?.self) == "0 s")
    }

    @Test func portsReadLowestFirstOnceEach() throws {
        let js = try ListLogic()
        let text: String = try js.eval("""
            portsText([{ ports: [{ port: 8096, protocol: "tcp" }, { port: 22, protocol: "tcp" }] },
                       { ports: [{ port: 22, protocol: "tcp" }, { port: 5353, protocol: "udp" }] }])
            """)
        #expect(text == "Ports 22 TCP, 5353 UDP, 8096 TCP")
        #expect(try js.eval("portsText([{ ports: [{ port: 80, protocol: \"tcp\" }] }])", as: String.self) == "Port 80 TCP")
    }

    @Test func noPortsSaysNothingAndUnreadablePortsSayUnknown() throws {
        let js = try ListLogic()
        #expect(try js.eval("portsText([{ ports: [] }])", as: String.self) == "")
        #expect(try js.eval("portsText([{ ports: null }])", as: String.self) == "Ports unknown")
        #expect(try js.eval("portsText([{ ports: null }, { ports: [] }])", as: String.self) == "Ports unknown")
        #expect(try js.eval("portsText([{ ports: null }, { ports: [{ port: 80, protocol: \"tcp\" }] }])", as: String.self)
            == "Port 80 TCP, others unknown")
    }

    @Test func figuresAreNeverZeroWhileMeasuringOrUnknown() throws {
        let js = try ListLogic()
        #expect(try js.eval("cpuText(null, \"measuring\", false)", as: String.self) == "Measuring")
        #expect(try js.eval("cpuText(null, \"unknown\", false)", as: String.self) == "Unknown")
        #expect(try js.eval("memText(null, false)", as: String.self) == "Unknown")
    }
}

/// The heartbeat row's words and times, from the bundled page.
@Suite("Web console heartbeat logic")
struct HeartbeatPageLogicTests {
    @Test func stateMatchesTheCLI() throws {
        let js = try ListLogic()
        #expect(try js.eval(#"heartbeatState({on: false, host: null, last_success_at: null})"#, as: String.self) == "off")
        #expect(try js.eval(#"heartbeatState(null)"#, as: String.self) == "off")
        #expect(try js.eval(#"heartbeatState({on: true, host: "hc-ping.com"})"#, as: String.self) == "on (hc-ping.com)")
        #expect(try js.eval(#"heartbeatState({on: true, host: "(hidden)"})"#, as: String.self) == "on (hidden)")
        #expect(try js.eval(#"heartbeatState({on: true, host: null})"#, as: String.self) == "on (hidden)")
    }

    @Test func timeIsHHmmTodayOtherwiseTheFullDate() throws {
        let js = try ListLogic()
        let now = "new Date(2026, 11, 21, 18, 30)"
        #expect(try js.eval("heartbeatTime(new Date(2026, 11, 21, 9, 5), \(now))", as: String.self) == "09:05")
        #expect(try js.eval("heartbeatTime(new Date(2026, 11, 20, 23, 59), \(now))", as: String.self) == "2026-12-20 23:59")
        #expect(try js.eval("heartbeatTime(new Date(2025, 0, 3, 0, 0), \(now))", as: String.self) == "2025-01-03 00:00")
    }

    struct Said: Decodable, Equatable { var ok: Bool; var text: String }

    /// The same texts as `golem heartbeat test` (`HeartbeatTestResult.message`), each from its wire JSON.
    @Test(arguments: [
        HeartbeatTestResult.success(status: 200), .success(status: 204), .httpStatus(404), .redirectRefused(status: 302),
        .timedOut, .failed, .abandoned,
    ])
    func testTextMatchesTheCLI(_ result: HeartbeatTestResult) throws {
        let js = try ListLogic()
        let wire = String(decoding: try JSONEncoder().encode(result), as: UTF8.self)
        let said = try js.eval("heartbeatTestText(\(wire))", as: Said.self)
        #expect(said == Said(ok: result.succeeded, text: result.message))
    }
}
