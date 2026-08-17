import Foundation
import Testing
@testable import HeadlessCore

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

private func proc(_ pid: Int32, parent: Int32, path: String?, name: String? = nil, tty: Bool = false) -> RawProcess {
    RawProcess(pid: pid, parentPid: parent, uid: 501, user: "owner", hasTerminal: tty, startedAt: t0,
               path: path, bsdName: name ?? path.map { String($0.split(separator: "/").last ?? "") } ?? "?",
               cpuTimeNs: nil, memoryBytes: nil)
}

private let pythonInFramework =
    "/Library/Frameworks/Python.framework/Versions/3.12/Resources/Python.app/Contents/MacOS/Python"
private let preBootSafari = "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app"

// MARK: - Property tests

private let pathPool: [String?] = [
    nil,
    "/Applications/Safari.app/Contents/MacOS/Safari",
    "/Applications/Safari.app/Contents/XPCServices/Helper.xpc/Contents/MacOS/Helper",
    "/Applications/Xcode.app/Contents/Developer/usr/bin/git",
    "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal",
    pythonInFramework,
    "/usr/local/bin/node",
    "/opt/homebrew/bin/postgres",
    "/usr/sbin/sshd",
    "/bin/zsh",
    "/usr/libexec/logd",
]
private let labelPool = ["com.example.a", "com.example.b", "homebrew.mxcl.postgresql"]

private func randomTree(_ g: inout SeededRandom) -> (procs: [RawProcess], labels: [Int32: String]) {
    let n = Int.random(in: 1...25, using: &g)
    var procs: [RawProcess] = []
    var labels: [Int32: String] = [:]
    for i in 1...n {
        let pid = Int32(i)
        // Mostly an earlier Process, sometimes itself (pid 1 style) or one that is gone.
        let parent: Int32 = switch Int.random(in: 0..<10, using: &g) {
        case 0: pid
        case 1: Int32(n + 100)
        default: Int32.random(in: 1...pid, using: &g)
        }
        let name = ["node", "python3", "worker", "sshd", "sshd-session", "zsh"].randomElement(using: &g)!
        let path = pathPool.randomElement(using: &g)!
        procs.append(proc(pid, parent: parent, path: path, name: name, tty: Int.random(in: 0..<5, using: &g) == 0))
        if Int.random(in: 0..<4, using: &g) == 0 { labels[pid] = labelPool.randomElement(using: &g)! }
    }
    return (procs, labels)
}

/// Labels of a Process and all its ancestors, with no stopping rule: a superset of what may join it.
private func chainLabels(_ p: RawProcess, _ byPid: [Int32: RawProcess], _ labels: [Int32: String]) -> Set<String> {
    var out: Set<String> = []
    var cur: RawProcess? = p
    var seen: Set<Int32> = []
    while let c = cur, seen.insert(c.pid).inserted {
        if let l = labels[c.pid] { out.insert(l) }
        cur = byPid[c.parentPid]
    }
    return out
}

@Suite("Only a shared app or service joins Processes")
struct ProcessGroupingPropertyTests {
    @Test(arguments: propertySeeds)
    func onlySharedAppOrServiceJoins(seed: UInt64) {
        var g = SeededRandom(seed: seed)
        for _ in 0..<propertyIterations {
            let (procs, labels) = randomTree(&g)
            let byPid = Dictionary(uniqueKeysWithValues: procs.map { ($0.pid, $0) })
            let keys = groupKeys(procs, labels: labels)
            for p in procs {
                switch keys[p.pid] {
                case .app(let app):
                    #expect(outermostApp(p.path) == app)
                case .service(let label):
                    #expect(outermostApp(p.path) == nil)
                    #expect(chainLabels(p, byPid, labels).contains(label))
                case nil:
                    #expect(outermostApp(p.path) == nil)
                }
                // No app and no label anywhere above: the process stands alone.
                if outermostApp(p.path) == nil && chainLabels(p, byPid, labels).isEmpty {
                    #expect(keys[p.pid] == nil)
                }
            }
        }
    }

    @Test(arguments: propertySeeds)
    func renamingOutsideAnAppNeverChangesAGroup(seed: UInt64) {
        var g = SeededRandom(seed: seed)
        for _ in 0..<propertyIterations {
            let (procs, labels) = randomTree(&g)
            let before = groupKeys(procs, labels: labels)
            let renamed = procs.map { p -> RawProcess in
                guard outermostApp(p.path) == nil, !["sshd", "sshd-session"].contains(p.name) else { return p }
                var q = p
                let n = "renamed\(UInt32.random(in: 0...999, using: &g))"
                q.bsdName = n
                if q.path != nil { q.path = "/opt/tools/\(n)" }
                return q
            }
            #expect(groupKeys(renamed, labels: labels) == before)
        }
    }
}

// MARK: - Examples

@Suite("Grouping and system rule examples")
struct ProcessGroupingExampleTests {
    @Test func pythonAppInsideAFrameworkIsNotAnApp() {
        let procs = [
            proc(1, parent: 1, path: "/sbin/launchd"),
            proc(50, parent: 1, path: "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal"),
            proc(51, parent: 50, path: "/usr/bin/login"),
            proc(52, parent: 51, path: "/bin/zsh", tty: true),
            proc(60, parent: 52, path: pythonInFramework, tty: true),
            proc(61, parent: 52, path: pythonInFramework, tty: true),
        ]
        let keys = groupKeys(procs, labels: [50: "application.com.apple.Terminal.1"])
        #expect(outermostApp(pythonInFramework) == nil)
        #expect(keys[60] == nil && keys[61] == nil)  // two Python scripts never join by name
        #expect(!isSystemProcess(path: pythonInFramework, pid: 60))
    }

    @Test func nodeStartedByHandFromTerminalStaysAlone() {
        let terminal = "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal"
        let procs = [
            proc(1, parent: 1, path: "/sbin/launchd"),
            proc(50, parent: 1, path: terminal),
            proc(51, parent: 50, path: "/usr/bin/login"),
            proc(52, parent: 51, path: "/bin/zsh", tty: true),
            proc(70, parent: 52, path: "/usr/local/bin/node", tty: true),
        ]
        let keys = groupKeys(procs, labels: [50: "application.com.apple.Terminal.1"])
        #expect(keys[50] == .app(path: "/System/Applications/Utilities/Terminal.app"))
        #expect(keys[70] == nil)
        #expect(!isSystemProcess(path: "/usr/local/bin/node", pid: 70))
    }

    @Test func nodeStartedByHandOverSSHStaysAlone() {
        let procs = [
            proc(1, parent: 1, path: "/sbin/launchd"),
            proc(20, parent: 1, path: "/usr/sbin/sshd"),
            proc(21, parent: 20, path: "/usr/libexec/sshd-session"),
            proc(22, parent: 21, path: "/bin/zsh"),
            proc(70, parent: 22, path: "/usr/local/bin/node"),
        ]
        let keys = groupKeys(procs, labels: [20: "com.openssh.sshd"])
        #expect(keys[20] == .service(label: "com.openssh.sshd"))
        #expect(keys[70] == nil && keys[22] == nil)
    }

    @Test func serviceChildrenJoinTheirLabelledParent() {
        let procs = [
            proc(1, parent: 1, path: "/sbin/launchd"),
            proc(30, parent: 1, path: "/opt/homebrew/bin/postgres"),
            proc(31, parent: 30, path: "/opt/homebrew/bin/postgres"),
            proc(32, parent: 31, path: "/opt/homebrew/bin/postgres"),
        ]
        let keys = groupKeys(procs, labels: [30: "homebrew.mxcl.postgresql"])
        let svc = GroupKey.service(label: "homebrew.mxcl.postgresql")
        #expect(keys[30] == svc && keys[31] == svc && keys[32] == svc)
        #expect(svc.wireKey == "service:homebrew.mxcl.postgresql")
    }

    @Test func safari() {
        let main = "/Applications/Safari.app/Contents/MacOS/Safari"
        #expect(groupKeys([proc(80, parent: 1, path: main)], labels: [:])[80] == .app(path: "/Applications/Safari.app"))
        #expect(!isSystemProcess(path: main, pid: 80))
        // Safari on its separate volume, under /System.
        let cryptex = preBootSafari + "/Contents/MacOS/Safari"
        #expect(outermostApp(cryptex) == preBootSafari)
        #expect(!isSystemProcess(path: cryptex, pid: 81))
        // Its web content helper sits in macOS's own folders, outside the app: system.
        let webContent = "/System/Library/Frameworks/WebKit.framework/Versions/A/XPCServices/"
            + "com.apple.WebKit.WebContent.xpc/Contents/MacOS/com.apple.WebKit.WebContent"
        #expect(isSystemProcess(path: webContent, pid: 82))
        #expect(outermostApp(webContent) == nil)
    }

    @Test func finder() {
        let finder = "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder"
        #expect(!isSystemProcess(path: finder, pid: 90))
        #expect(groupKeys([proc(90, parent: 1, path: finder)], labels: [:])[90]
                == .app(path: "/System/Library/CoreServices/Finder.app"))
        // Other CoreServices apps stay system.
        #expect(isSystemProcess(path: "/System/Library/CoreServices/Dock.app/Contents/MacOS/Dock", pid: 91))
    }

    @Test func kernelTaskAndUnknownPath() {
        #expect(isSystemProcess(path: nil, pid: 0))
        #expect(!isSystemProcess(path: nil, pid: 500))
        let keys = groupKeys([proc(0, parent: 0, path: nil, name: "kernel_task"), proc(500, parent: 1, path: nil)], labels: [:])
        #expect(keys.isEmpty)
    }

    @Test(arguments: [
        ("/usr/libexec/logd", true),
        ("/bin/zsh", true),
        ("/sbin/launchd", true),
        ("/Library/Apple/System/Library/CoreServices/XProtect.app/Contents/MacOS/XProtect", true),
        ("/System/Library/PrivateFrameworks/X.framework/x", true),
        ("/usr/local/bin/node", false),
        ("/System/Volumes/Data/opt/tool", false),
        ("/System/Applications/Calculator.app/Contents/MacOS/Calculator", false),
        ("/opt/homebrew/bin/postgres", false),
        ("/usrx/bin/tool", false),
        ("/Applications/Xcode.app/Contents/Developer/usr/bin/git", false),
    ])
    func systemFolders(path: String, system: Bool) {
        #expect(isSystemProcess(path: path, pid: 100) == system)
    }
}
