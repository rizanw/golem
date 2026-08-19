import Foundation
import Testing
import HeadlessCore
@testable import HeadlessSystem

@Suite("Packet filter adapter")
struct PacketFilterTests {
    private final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [(String, [String], String?)] = []
        func add(_ p: String, _ a: [String], _ i: String?) { lock.lock(); items.append((p, a, i)); lock.unlock() }
        var all: [(String, [String], String?)] { lock.lock(); defer { lock.unlock() }; return items }
    }

    @Test func loadPipesRulesIntoOurAnchor() throws {
        let log = Log()
        let pf = PacketFilter { p, a, i, _ in log.add(p, a, i); return .exited(status: 0, stdout: "", stderr: "") }
        try pf.load(pfRules(open: false))
        try pf.enable()
        #expect(log.all.map(\.0) == ["/sbin/pfctl", "/sbin/pfctl"])
        #expect(log.all[0].1 == ["-a", "com.apple/250.HeadlessMac", "-f", "-"])
        #expect(log.all[0].2 == pfRules(open: false))
        #expect(log.all[1].1 == ["-E"])
        #expect(log.all[1].2 == nil)
        // Nothing ever names pf.conf.
        #expect(!log.all.flatMap(\.1).contains { $0.contains("pf.conf") })
    }

    @Test func failuresAndTimeouts() {
        let bad = PacketFilter { _, _, _, _ in .exited(status: 1, stdout: "", stderr: "pfctl: Permission denied\n") }
        #expect(throws: PacketFilterError.failed(command: "-a com.apple/250.HeadlessMac -f -",
                                                 message: "pfctl: Permission denied")) { try bad.load("") }
        let slow = PacketFilter { _, _, _, _ in .timedOut }
        #expect(throws: PacketFilterError.timedOut(command: "-E")) { try slow.enable() }
        #expect(PacketFilterError.timedOut(command: "-E").description == "`pfctl -E` did not answer within 5 s")
    }

    @Test func statusFromInfo() throws {
        #expect(PacketFilter.statusEnabled("Status: Enabled for 0 days 01:02:03           Debug: Urgent\n\nState Table\n"))
        #expect(!PacketFilter.statusEnabled("Status: Disabled                             Debug: Urgent\n"))
        #expect(!PacketFilter.statusEnabled(""))
        let log = Log()
        let pf = PacketFilter { p, a, i, _ in log.add(p, a, i); return .exited(status: 0, stdout: "Status: Disabled\n", stderr: "") }
        #expect(try pf.isEnabled() == false)
        #expect(log.all[0].1 == ["-s", "info"])
    }

    @Test func runnerFeedsStdin() {
        let r = ToolRunner.run("/bin/cat", [], deadline: Date().addingTimeInterval(5), input: "block in quick\n")
        #expect(r == .exited(status: 0, stdout: "block in quick\n", stderr: ""))
    }
}
