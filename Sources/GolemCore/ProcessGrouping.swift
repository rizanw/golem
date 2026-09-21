import Foundation

/// The app group a Process belongs to: its outermost app, or a registered background service.
public enum GroupKey: Hashable, Sendable {
    case app(path: String)
    case service(label: String)

    /// The `group.key` string sent to the browser.
    public var wireKey: String {
        switch self {
        case .app(let path): "app:\(path)"
        case .service(let label): "service:\(label)"
        }
    }
}

/// The outermost `.app` bundle in `path`, e.g. `/Applications/Safari.app`.
/// `nil` when there is none, or when the outermost one sits inside a `.framework`
/// (every Python script runs from such a `Python.app`).
public func outermostApp(_ path: String?) -> String? {
    guard let path, path.hasPrefix("/") else { return nil }
    var parts: [Substring] = []
    var sawFramework = false
    for part in path.split(separator: "/") {
        parts.append(part)
        if part.hasSuffix(".framework") { sawFramework = true }
        if part.hasSuffix(".app") {
            return sawFramework ? nil : "/" + parts.joined(separator: "/")
        }
    }
    return nil
}

/// Names of the SSH server Processes; a walk up to one of them means "started by hand over SSH".
private let sshServerNames: Set<String> = ["sshd", "sshd-session"]

/// Assigns each Process an app group key, or leaves it out.
///
/// App first: the outermost `.app` of the program location. Then service: the Process's own launchd
/// label, or its nearest labelled ancestor's. The walk up stops, giving no group, at a Process with a
/// terminal, at one inside an app (terminal emulators included), or at `sshd`. Names never join.
public func groupKeys(_ p: [RawProcess], labels: [Int32: String]) -> [Int32: GroupKey] {
    let byPid = Dictionary(p.map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })
    var keys: [Int32: GroupKey] = [:]
    for proc in p {
        if let app = outermostApp(proc.path) {
            keys[proc.pid] = .app(path: app)
            continue
        }
        if let label = labelWalk(from: proc, byPid: byPid, labels: labels) {
            keys[proc.pid] = .service(label: label)
        }
    }
    return keys
}

private func labelWalk(from start: RawProcess, byPid: [Int32: RawProcess], labels: [Int32: String]) -> String? {
    var cur = start
    var seen: Set<Int32> = []
    while seen.insert(cur.pid).inserted {
        if let label = labels[cur.pid] { return label }
        if cur.hasTerminal || sshServerNames.contains(cur.name) { return nil }
        if cur.pid != start.pid, outermostApp(cur.path) != nil { return nil }
        guard cur.parentPid != cur.pid, let parent = byPid[cur.parentPid] else { return nil }
        cur = parent
    }
    return nil
}

/// Whether a Process is a system process, hidden while the system switch is off.
///
/// System: under `/System`, `/usr`, `/bin`, `/sbin` or `/Library/Apple`, and `kernel_task`.
/// Not system: `/usr/local`, `/System/Volumes/Data`, any app in an `Applications` folder under
/// `/System` (Safari's separate volume included), Finder, and an unknown path.
public func isSystemProcess(path: String?, pid: Int32) -> Bool {
    guard let path else { return pid == 0 }  // kernel_task has no path; otherwise do not hide on a guess
    if under(path, "/usr/local") || under(path, "/System/Volumes/Data") { return false }
    if under(path, "/System") {
        if let app = outermostApp(path) {
            let parts = app.split(separator: "/")
            if parts.dropLast().contains("Applications") { return false }
            if app == "/System/Library/CoreServices/Finder.app" { return false }
        }
        return true
    }
    return ["/usr", "/bin", "/sbin", "/Library/Apple"].contains { under(path, $0) }
}

private func under(_ path: String, _ folder: String) -> Bool {
    path == folder || path.hasPrefix(folder + "/")
}
