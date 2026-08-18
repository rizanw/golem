import Foundation
import Testing
@testable import HeadlessSystem

/// Recorded `launchctl print system` output, trimmed; tabs as launchctl writes them.
private let systemText = """
system = {
\ttype = system
\thandle = 0
\tsubdomains = {
\t\tpid/175
\t}
\tservices = {
\t\t     175      - \tcom.apple.runningboardd
\t\t       0      - \tcom.apple.rpmuxd
\t\t       0      1 \tcom.apple.wifiFirmwareLoader
\t\t   10473      - \tcom.apple.ReportSystemMemory
\t\t     412      0 \tcom.openssh.sshd.4F2A
\t\t     988      - \tapplication.com.apple.Safari.1234.5678
\t\tgarbage line here with words
\t\t  -12      - \tcom.example.negative
\t\t     xyz      - \tcom.example.notanumber
\t}
\tunmanaged processes = {
\t\tcom.apple.xpc.launchd.unmanaged.loginwindow.123 = {
\t\t\tpid = 123
\t\t}
\t}
}
"""

private let guiText = """
gui/501 = {
\ttype = login
\tservices = {
\t\t     546      - \tcom.apple.syncdefaultsd
\t\t     175      - \tcom.example.collides
\t\t    7207      - \tcom.apple.mlhostd
\t}
}
"""

private let userText = """
user/501 = {
\ttype = per-user
\tservices = {
\t\t    6702      0 \tcom.apple.trustd.agent
\t}
}
"""

private final class Clock: @unchecked Sendable {
    var t = Date(timeIntervalSince1970: 1_000_000)
}

private final class Calls: @unchecked Sendable {
    var args: [[String]] = []
    var limits: [TimeInterval] = []
}

@Suite("launchd catalogue")
struct LaunchdCatalogTests {
    @Test func parsesTheServicesBlockOnly() {
        let l = LaunchdText.runningServices(systemText)
        #expect(l == [175: "com.apple.runningboardd", 10473: "com.apple.ReportSystemMemory", 412: "com.openssh.sshd.4F2A"])
    }

    @Test func skipsApplicationLabelsAndUnparsableLines() {
        let l = LaunchdText.runningServices(systemText)
        #expect(!l.values.contains { $0.hasPrefix("application.") })
        #expect(!l.values.contains { $0.hasPrefix("com.example") })
    }

    @Test func noServicesBlockGivesNothing() {
        #expect(LaunchdText.runningServices("").isEmpty)
        #expect(LaunchdText.runningServices("Could not find domain for port identifier\n").isEmpty)
    }

    @Test func readsSystemGuiAndUserDomainsAndSystemWins() {
        let calls = Calls()
        let cat = LaunchdCatalog(run: { args, limit in
            calls.args.append(args)
            calls.limits.append(limit)
            switch args.last {
            case "system": return systemText
            case "gui/501": return guiText
            case "user/501": return userText
            default: return nil
            }
        })
        let l = cat.labels(forUsers: [501])
        #expect(calls.args == [["print", "system"], ["print", "gui/501"], ["print", "user/501"]])
        #expect(calls.limits.allSatisfy { $0 > 0 && $0 <= 0.5 })
        #expect(l[546] == "com.apple.syncdefaultsd")
        #expect(l[6702] == "com.apple.trustd.agent")
        #expect(l[175] == "com.apple.runningboardd")
    }

    @Test func rereadsOnlyAfterFiveSecondsOrNewUsers() {
        let calls = Calls()
        let clock = Clock()
        let cat = LaunchdCatalog(run: { args, _ in calls.args.append(args); return args.last == "system" ? systemText : nil },
                                 now: { clock.t })
        _ = cat.labels(forUsers: [])
        clock.t += 4.9
        _ = cat.labels(forUsers: [])
        #expect(calls.args.count == 1)
        _ = cat.labels(forUsers: [501])  // a new user's domains are read now
        #expect(calls.args.count == 4)
        clock.t += 5.1
        _ = cat.labels(forUsers: [501])
        #expect(calls.args.count == 7)
    }

    @Test func aFailedReadKeepsTheLastLabels() {
        let clock = Clock()
        let fail = Calls()
        let cat = LaunchdCatalog(run: { args, _ in fail.args.isEmpty ? (args.last == "system" ? systemText : nil) : nil },
                                 now: { clock.t })
        let first = cat.labels(forUsers: [])
        #expect(first[175] == "com.apple.runningboardd")
        fail.args.append(["fail from now on"])
        clock.t += 6
        #expect(cat.labels(forUsers: []) == first)
    }

    @Test func noLabelsEverGivesEmpty() {
        let cat = LaunchdCatalog(run: { _, _ in nil })
        #expect(cat.labels(forUsers: [501]).isEmpty)
    }

    @Test func theRealRunnerStopsATimedOutCommand() {
        let start = Date()
        #expect(LaunchdCatalog.run("/bin/sleep", ["5"], limit: 0.5) == nil)
        #expect(Date().timeIntervalSince(start) < 1.5)
        #expect(LaunchdCatalog.run("/usr/bin/false", [], limit: 0.5) == nil)
        #expect(LaunchdCatalog.run("/bin/echo", ["hi"], limit: 0.5) == "hi\n")
    }

    @Test func theRealRunnerReadsTheSystemDomain() throws {
        let text = try #require(LaunchdCatalog.launchctl(["print", "system"], 5))
        #expect(!LaunchdText.runningServices(text).isEmpty)
    }

    @Test func onlyLoginUsersDomainsAreRead() {
        let calls = Calls()
        let cat = LaunchdCatalog(run: { args, _ in calls.args.append(args); return nil })
        // root, a `_role` account, nobody (-2) and two login users.
        _ = cat.labels(forUsers: [0, 88, UInt32(bitPattern: -2), 501, 502])
        #expect(calls.args.map { $0.last! } == ["system", "gui/501", "user/501", "gui/502", "user/502"])
    }

    @Test func aNewSystemAccountDoesNotForceAReread() {
        let calls = Calls()
        let clock = Clock()
        let cat = LaunchdCatalog(run: { args, _ in calls.args.append(args); return nil }, now: { clock.t })
        _ = cat.labels(forUsers: [501])
        _ = cat.labels(forUsers: [501, 88])
        #expect(calls.args.count == 3)
    }

    @Test func theWholeReadSharesOneBudget() {
        let calls = Calls()
        let clock = Clock()
        // Each call takes 0.2 s of the 0.5 s budget.
        let cat = LaunchdCatalog(run: { args, limit in
            calls.args.append(args)
            calls.limits.append(limit)
            clock.t += 0.2
            switch args.last {
            case "system": return systemText
            case "gui/501": return guiText
            default: return userText
            }
        }, now: { clock.t })
        let first = cat.labels(forUsers: [501])
        #expect(calls.args.map { $0.last! } == ["system", "gui/501", "user/501"])
        #expect(zip(calls.limits, [0.5, 0.3, 0.1]).allSatisfy { abs($0 - $1) < 1e-6 })
        #expect(first[6702] == "com.apple.trustd.agent")

        // A slower read runs out after two domains; the third keeps its last labels.
        calls.args = []
        clock.t += 6
        let slow = LaunchdCatalog(run: { args, _ in calls.args.append(args); clock.t += 0.3; return systemText }, now: { clock.t })
        _ = slow.labels(forUsers: [501])
        #expect(calls.args.map { $0.last! } == ["system", "gui/501"])
        _ = cat  // the first catalogue is unaffected
    }

    @Test func aDomainNotReadInTimeKeepsItsLastLabels() {
        let clock = Clock()
        let slowNow = Calls()  // non-empty: every call costs 0.3 s
        let cat = LaunchdCatalog(run: { args, _ in
            if !slowNow.args.isEmpty { clock.t += 0.3 }
            switch args.last {
            case "system": return systemText
            case "gui/501": return guiText
            default: return userText
            }
        }, now: { clock.t })
        #expect(cat.labels(forUsers: [501])[6702] == "com.apple.trustd.agent")
        slowNow.args.append(["slow"])
        clock.t += 6
        // system and gui/501 are read; user/501 is out of time and keeps what it had.
        #expect(cat.labels(forUsers: [501])[6702] == "com.apple.trustd.agent")
    }
}
