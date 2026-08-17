import Foundation
import Testing
@testable import HeadlessCore
@testable import headlessd

private func tempDir() throws -> URL {
    let d = FileManager.default.temporaryDirectory.appendingPathComponent("statestore-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    return d
}

@Suite("StateStore")
struct StateStoreTests {
    @Test func missingFilesGiveDefaults() throws {
        let s = StateStore(directory: try tempDir())
        #expect(s.load() == .initial)
        #expect(s.loadLedger() == [])
        #expect(s.ownerUID() == nil)
        #expect(s.stateReset == false)
    }

    @Test func stateSurvivesANewStore() throws {
        let dir = try tempDir()
        var st = State.initial
        st.headlessMode = true
        st.protections[.mic] = false
        st.lowBatteryThreshold = 33
        st.guardRecord = GuardRecord(at: Date(timeIntervalSince1970: 1_700_000_000), batteryPercent: 12)
        st.guardEpisodeActive = true
        st.deviceSnapshots[.display] = .display(brightness: 0.5)
        try StateStore(directory: dir).save(st)
        #expect(StateStore(directory: dir).load() == st)
    }

    @Test func ledgerAndOwnerRoundTrip() throws {
        let dir = try tempDir()
        let s = StateStore(directory: dir)
        let l = [LedgerEntry(setting: "SleepDisabled", before: "0", applied: "1")]
        try s.saveLedger(l)
        try s.saveOwner(uid: 501)
        let s2 = StateStore(directory: dir)
        #expect(s2.loadLedger() == l)
        #expect(s2.ownerUID() == 501)
    }

    @Test func writesAreMode0644AndLeaveNoTempFiles() throws {
        let dir = try tempDir()
        let s = StateStore(directory: dir)
        try s.save(.initial)
        try s.save(.initial)
        try s.saveLedger([])
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
        #expect(names == ["ledger.json", "state.json"])
        let attrs = try FileManager.default.attributesOfItem(atPath: s.stateURL.path)
        #expect((attrs[.posixPermissions] as? Int) == 0o644)
    }

    @Test func createsMissingDirectory() throws {
        let dir = try tempDir().appendingPathComponent("nested/HeadlessMac")
        let s = StateStore(directory: dir)
        try s.save(.initial)
        #expect(StateStore(directory: dir).load() == .initial)
    }

    @Test func unreadableStateIsKeptAsCorruptAndFlagged() throws {
        let dir = try tempDir()
        let s = StateStore(directory: dir)
        var st = State.initial
        st.headlessMode = true
        let bytes = try st.encoded()
        try bytes.prefix(bytes.count / 2).write(to: s.stateURL)   // a torn write
        let l = [LedgerEntry(setting: "SleepDisabled", before: "0", applied: "1")]
        try s.saveLedger(l)
        try s.saveOwner(uid: 501)

        #expect(s.load() == .initial)
        #expect(s.stateReset)
        #expect(FileManager.default.fileExists(atPath: s.corruptURL.path))
        #expect(!FileManager.default.fileExists(atPath: s.stateURL.path))
        #expect(try Data(contentsOf: s.corruptURL) == bytes.prefix(bytes.count / 2))
        // Ledger and owner are untouched by a state reset.
        #expect(s.loadLedger() == l)
        #expect(s.ownerUID() == 501)

        try s.save(.initial)
        #expect(s.stateReset == false)
    }

    @Test func passwordRecordRoundTripsWithMode0600() throws {
        let dir = try tempDir()
        let s = StateStore(directory: dir)
        #expect(s.loadPassword() == nil)
        let r = OwnerPassword.hash("correct horse battery", salt: OwnerPassword.newSalt(), rounds: 1_000)
        try s.savePassword(r)
        #expect(StateStore(directory: dir).loadPassword() == r)
        let attrs = try FileManager.default.attributesOfItem(atPath: s.passwordURL.path)
        #expect((attrs[.posixPermissions] as? Int) == 0o600)
        #expect(s.passwordURL.lastPathComponent == "web-password.json")
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["web-password.json"])

        let r2 = OwnerPassword.hash("another long password", salt: OwnerPassword.newSalt(), rounds: 1_000)
        try s.savePassword(r2)
        #expect(s.loadPassword() == r2)
        #expect((try FileManager.default.attributesOfItem(atPath: s.passwordURL.path)[.posixPermissions] as? Int) == 0o600)
    }

    @Test(arguments: ["", "{", #"{"salt":"AAAA"}"#, "not json"])
    func unreadablePasswordFileIsNil(contents: String) throws {
        let s = StateStore(directory: try tempDir())
        try Data(contents.utf8).write(to: s.passwordURL)
        #expect(s.loadPassword() == nil)
    }

    @Test func heartbeatRoundTripsWithMode0600AndClearRemovesTheFile() throws {
        let dir = try tempDir()
        let s = StateStore(directory: dir)
        #expect(try s.loadHeartbeat() == nil)
        let url = "https://hc-ping.com/abc-123?x=1&y=%2F"
        try s.saveHeartbeat(url)
        #expect(try StateStore(directory: dir).loadHeartbeat() == url)
        #expect(s.heartbeatURL.lastPathComponent == "heartbeat.json")
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["heartbeat.json"])
        #expect((try FileManager.default.attributesOfItem(atPath: s.heartbeatURL.path)[.posixPermissions] as? Int) == 0o600)

        let url2 = "http://kuma.local:3001/api/push/XYZ?status=up"
        try s.saveHeartbeat(url2)
        #expect(try s.loadHeartbeat() == url2)
        #expect((try FileManager.default.attributesOfItem(atPath: s.heartbeatURL.path)[.posixPermissions] as? Int) == 0o600)

        try s.saveHeartbeat(nil)
        #expect(!FileManager.default.fileExists(atPath: s.heartbeatURL.path))
        #expect(try s.loadHeartbeat() == nil)
        try s.saveHeartbeat(nil)   // clearing when already off is fine
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == [])
    }

    @Test(arguments: ["", "{", #"{"uri":"x"}"#, "not json"])
    func unreadableHeartbeatFileThrows(contents: String) throws {
        let s = StateStore(directory: try tempDir())
        try Data(contents.utf8).write(to: s.heartbeatURL)
        #expect(throws: (any Error).self) { try s.loadHeartbeat() }
        try s.saveHeartbeat("https://example.com/ping")
        #expect(try s.loadHeartbeat() == "https://example.com/ping")
    }

    @Test func passwordFileDoesNotTouchState() throws {
        let dir = try tempDir()
        let s = StateStore(directory: dir)
        var st = State.initial
        st.headlessMode = true
        try s.save(st)
        try s.savePassword(OwnerPassword.hash("correct horse battery", salt: OwnerPassword.newSalt(), rounds: 1_000))
        #expect(StateStore(directory: dir).load() == st)
        #expect(!s.stateReset)
    }

    @Test func saveReplacesWholeFile() throws {
        let dir = try tempDir()
        let s = StateStore(directory: dir)
        var big = State.initial
        big.deviceSnapshots = [.display: .display(brightness: 0.25), .mic: .mic(muted: true, volume: 0.75)]
        try s.save(big)
        try s.save(.initial)
        #expect(try Data(contentsOf: s.stateURL) == (try State.initial.encoded()))
    }
}
