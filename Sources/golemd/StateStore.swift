import Foundation
import GolemCore
import GolemSystem

/// Persistence of the daemon's state, ledger, owner id, owner password and heartbeat URL.
protocol StateStoring: AnyObject {
    /// `State.initial` when the file is missing or unreadable.
    func load() -> State
    /// Atomic: writes a temp file, fsyncs it, then renames it over the old one.
    func save(_ s: State) throws
    func loadLedger() -> [LedgerEntry]
    func saveLedger(_ l: [LedgerEntry]) throws
    /// Read-only for the daemon; `golem install` writes it.
    func ownerUID() -> UInt32?
    /// The owner password record; nil when `web-password.json` is absent or unreadable.
    func loadPassword() -> PasswordRecord?
    /// Writes `web-password.json`, mode 0600, through `AtomicFile.write`.
    func savePassword(_ r: PasswordRecord) throws
    /// The heartbeat URL; nil when `heartbeat.json` is absent. Throws when the file exists but is unreadable.
    func loadHeartbeat() throws -> String?
    /// Writes `heartbeat.json`, mode 0600, through `AtomicFile.write`; nil removes the file.
    func saveHeartbeat(_ url: String?) throws
    /// True after `load()` found an unreadable `state.json` and set it aside, until the next successful `save`.
    var stateReset: Bool { get }
}

/// File-backed store under `/Library/Application Support/Golem/`.
final class StateStore: StateStoring {
    static let defaultDirectory = URL(fileURLWithPath: InstallPaths.directory, isDirectory: true)

    let directory: URL
    private(set) var stateReset = false

    var stateURL: URL { directory.appendingPathComponent("state.json") }
    var corruptURL: URL { directory.appendingPathComponent("state.json.corrupt") }
    var ledgerURL: URL { directory.appendingPathComponent("ledger.json") }
    var ownerURL: URL { directory.appendingPathComponent("owner.json") }
    var passwordURL: URL { directory.appendingPathComponent("web-password.json") }
    var heartbeatURL: URL { directory.appendingPathComponent("heartbeat.json") }

    init(directory: URL = StateStore.defaultDirectory) {
        self.directory = directory
    }

    func load() -> State {
        guard let data = try? Data(contentsOf: stateURL) else { return .initial }
        if let s = try? State.decode(data) { return s }
        // Unreadable: keep it for inspection and start fresh.
        try? FileManager.default.removeItem(at: corruptURL)
        try? FileManager.default.moveItem(at: stateURL, to: corruptURL)
        stateReset = true
        return .initial
    }

    func save(_ s: State) throws {
        try AtomicFile.write(try s.encoded(), to: stateURL)
        stateReset = false
    }

    func loadLedger() -> [LedgerEntry] {
        guard let data = try? Data(contentsOf: ledgerURL),
              let l = try? JSONDecoder().decode([LedgerEntry].self, from: data) else { return [] }
        return l
    }

    func saveLedger(_ l: [LedgerEntry]) throws {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        try AtomicFile.write(try e.encode(l), to: ledgerURL)
    }

    func loadPassword() -> PasswordRecord? {
        guard let data = try? Data(contentsOf: passwordURL) else { return nil }
        return try? JSONDecoder().decode(PasswordRecord.self, from: data)
    }

    func savePassword(_ r: PasswordRecord) throws {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        try AtomicFile.write(try e.encode(r), to: passwordURL, mode: 0o600)
    }

    private struct HeartbeatFile: Codable { var url: String }

    func loadHeartbeat() throws -> String? {
        let data: Data
        do {
            data = try Data(contentsOf: heartbeatURL)
        } catch let e as CocoaError where e.code == .fileReadNoSuchFile {
            return nil
        }
        return try JSONDecoder().decode(HeartbeatFile.self, from: data).url
    }

    func saveHeartbeat(_ url: String?) throws {
        guard let url else {
            do {
                try FileManager.default.removeItem(at: heartbeatURL)
            } catch let e as CocoaError where e.code == .fileNoSuchFile {
                // Already off.
            }
            return
        }
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        try AtomicFile.write(try e.encode(HeartbeatFile(url: url)), to: heartbeatURL, mode: 0o600)
    }

    func ownerUID() -> UInt32? {
        OwnerFile.read(ownerURL)
    }

    /// The daemon never writes `owner.json`; install writes it through `OwnerFile.write`. Kept for tests.
    func saveOwner(uid: UInt32) throws {
        try OwnerFile.write(uid: uid, to: ownerURL)
    }
}
