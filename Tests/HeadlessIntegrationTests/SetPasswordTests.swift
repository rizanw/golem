import Foundation
import Testing
import HeadlessCore
import HeadlessSystem
@testable import headlessd

private struct ListenerFailure: Error, CustomStringConvertible {
    var description: String { "port 8420 in use" }
}

/// A socket server and Controller on a private queue, with `onPasswordChanged` recorded.
private final class PasswordRig: @unchecked Sendable {
    let path = "/tmp/hm-\(UUID().uuidString.prefix(8)).sock"
    let queue = DispatchQueue(label: "test.password")
    let store = FakeStore()
    let server: IPCServer
    let controller: Controller
    /// Records passed to `onPasswordChanged`; read with `queue.sync`.
    var changed: [PasswordRecord] = []
    var calledOnQueue = true
    var failListener: Error?

    init(owner: UInt32?, hostName: String? = "test-mac") throws {
        store.owner = owner
        server = IPCServer(path: path, queue: queue, log: { _ in })
        controller = Controller(store: store, power: FakePowerControl(), source: FakePowerSource(.mains),
                                agent: server, queue: queue, log: { _ in })
        controller.passwordRounds = 1_000
        controller.localHostName = { hostName }
        server.controller = controller
        let q = queue
        controller.onPasswordChanged = { [unowned self] r in
            if DispatchQueue.getSpecific(key: Self.key) == nil { calledOnQueue = false }
            changed.append(r)
            if let e = failListener { throw e }
        }
        queue.setSpecific(key: Self.key, value: ())
        try q.sync { try server.start() }
    }

    static let key = DispatchSpecificKey<Void>()

    deinit { queue.sync { server.stop() } }
}

@Suite("set_password over the socket", .serialized)
struct SetPasswordTests {
    @Test func ownerSetsPasswordAndGetsTheAddress() throws {
        let rig = try PasswordRig(owner: getuid())
        let client = try IPCClient(path: rig.path)
        let reply = try client.send(.setPassword("correct horse battery"))
        #expect(reply == .webConsole(addresses: ["http://test-mac.local:8420/"], error: nil))
        let saved = try #require(rig.queue.sync { rig.store.password })
        #expect(OwnerPassword.verify("correct horse battery", saved))
        #expect(saved.rounds == 1_000)
        #expect(rig.queue.sync { rig.changed } == [saved])
        #expect(rig.queue.sync { rig.calledOnQueue })
        // The connection stays usable after the asynchronous reply.
        guard case .ok = try client.send(.status) else { Issue.record("expected ok"); return }
    }

    @Test func shortPasswordIsRefusedAndOldRecordStays() throws {
        let rig = try PasswordRig(owner: getuid())
        let old = OwnerPassword.hash("the old long password", salt: OwnerPassword.newSalt(), rounds: 1_000)
        rig.queue.sync { rig.store.password = old }
        let reply = try IPCClient(path: rig.path).send(.setPassword("short pw 11"))
        #expect(reply == .error(.command(.passwordTooShort)))
        #expect(rig.queue.sync { rig.store.password } == old)
        #expect(rig.queue.sync { rig.store.passwordSaves } == 0)
        #expect(rig.queue.sync { rig.changed }.isEmpty)
    }

    @Test func twelveCharactersAreEnough() throws {
        let rig = try PasswordRig(owner: getuid())
        let reply = try IPCClient(path: rig.path).send(.setPassword("exactly12chr"))
        if case .webConsole = reply {} else { Issue.record("expected web_console, got \(reply)") }
    }

    @Test func unwritableFileIsASystemErrorAndOldRecordStays() throws {
        let rig = try PasswordRig(owner: getuid())
        let old = OwnerPassword.hash("the old long password", salt: OwnerPassword.newSalt(), rounds: 1_000)
        rig.queue.sync {
            rig.store.password = old
            rig.store.failSavePassword = CocoaError(.fileWriteNoPermission)
        }
        let reply = try IPCClient(path: rig.path).send(.setPassword("a brand new password"))
        guard case .error(.system(let m)) = reply else { Issue.record("expected system error, got \(reply)"); return }
        #expect(m.contains("could not save the password"))
        #expect(rig.queue.sync { rig.store.password } == old)
        // Sessions stay: the WebServer is not told.
        #expect(rig.queue.sync { rig.changed }.isEmpty)
    }

    @Test func listenerFailureIsReportedButRecordStaysSaved() throws {
        let rig = try PasswordRig(owner: getuid())
        rig.queue.sync { rig.failListener = ListenerFailure() }
        let reply = try IPCClient(path: rig.path).send(.setPassword("correct horse battery"))
        #expect(reply == .webConsole(addresses: ["http://test-mac.local:8420/"], error: "port 8420 in use"))
        let saved = try #require(rig.queue.sync { rig.store.password })
        #expect(OwnerPassword.verify("correct horse battery", saved))
    }

    @Test func noBonjourNameMeansNoAddress() throws {
        let rig = try PasswordRig(owner: getuid(), hostName: nil)
        let reply = try IPCClient(path: rig.path).send(.setPassword("correct horse battery"))
        #expect(reply == .webConsole(addresses: [], error: nil))
    }

    @Test func unauthorisedPeerIsRefused() throws {
        let me = getuid()
        try #require(me != 0, "run as a normal user")
        let rig = try PasswordRig(owner: me + 1)
        let reply = try IPCClient(path: rig.path).send(.setPassword("correct horse battery"))
        #expect(reply == .error(.notAuthorised))
        #expect(rig.queue.sync { rig.store.password } == nil)
        #expect(rig.queue.sync { rig.changed }.isEmpty)
    }

    @Test func eachSaveHasANewGeneration() throws {
        let rig = try PasswordRig(owner: getuid())
        let client = try IPCClient(path: rig.path)
        _ = try client.send(.setPassword("correct horse battery"))
        let first = try #require(rig.queue.sync { rig.store.password })
        _ = try client.send(.setPassword("correct horse battery"))
        let second = try #require(rig.queue.sync { rig.store.password })
        #expect(first.generation != second.generation)
    }
}
