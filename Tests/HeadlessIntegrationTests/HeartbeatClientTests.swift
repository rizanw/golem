import Foundation
import Testing
import HeadlessSystem

private final class Box: @unchecked Sendable {
    private let lock = NSLock()
    private var _v: [HeartbeatOutcome] = []
    var values: [HeartbeatOutcome] { lock.withLock { _v } }
    func add(_ o: HeartbeatOutcome) { lock.withLock { _v.append(o) } }
}

private func run(_ client: HeartbeatClient, _ url: String, timeout: TimeInterval = 5,
                 cancelAfter: TimeInterval? = nil) -> (HeartbeatOutcome, TimeInterval) {
    let start = Date()
    let box = Box()
    let sem = DispatchSemaphore(value: 0)
    let task = client.send(url, timeout: timeout) { o in
        box.add(o)
        sem.signal()
    }
    if let cancelAfter {
        Thread.sleep(forTimeInterval: cancelAfter)
        task.cancel()
    }
    _ = sem.wait(timeout: .now() + timeout + 5)
    Thread.sleep(forTimeInterval: 0.1)   // a second `done` would land here
    #expect(box.values.count == 1, "done called \(box.values.count) times")
    return (box.values.first ?? .failed("no reply"), Date().timeIntervalSince(start))
}

@Suite("HeartbeatClient", .serialized)
struct HeartbeatClientTests {
    @Test func sendsOneGetToTheExactPathAndQueryAndCounts2xxAsSuccess() throws {
        let l = try Listener(.status(200))
        defer { l.stop() }
        let path = "/api/push/AbC-123?status=up&msg=OK%20now&ping="
        let (o, _) = run(HeartbeatClient(), "http://127.0.0.1:\(l.port)\(path)")
        #expect(o == .success(200))
        #expect(l.requests.count == 1)
        let head = try #require(l.requests.first)
        #expect(head.components(separatedBy: "\r\n").first == "GET \(path) HTTP/1.1")
        let lower = head.lowercased()
        #expect(!lower.contains("cookie:"))
        #expect(!lower.contains("authorization:"))
        #expect(!lower.contains("content-length:") || lower.contains("content-length: 0"))
    }

    @Test(arguments: [204, 299])
    func any2xxIsSuccess(code: Int) throws {
        let l = try Listener(.status(code))
        defer { l.stop() }
        let (o, _) = run(HeartbeatClient(), "http://127.0.0.1:\(l.port)/ping")
        #expect(o == .success(code))
    }

    @Test(arguments: [404, 500])
    func otherStatusesAreNotSuccess(code: Int) throws {
        let l = try Listener(.status(code))
        defer { l.stop() }
        let (o, _) = run(HeartbeatClient(), "http://127.0.0.1:\(l.port)/ping")
        #expect(o == .httpStatus(code))
        #expect(l.requests.count == 1)
    }

    @Test func redirectIsNotFollowed() throws {
        let target = try Listener(.status(200))
        defer { target.stop() }
        let l = try Listener(.status(302, extra: ["Location: http://127.0.0.1:\(target.port)/elsewhere"]))
        defer { l.stop() }
        let (o, _) = run(HeartbeatClient(), "http://127.0.0.1:\(l.port)/ping")
        #expect(o == .redirectRefused(302))
        #expect(l.requests.count == 1)
        #expect(target.requests.isEmpty)
    }

    @Test func hangPastTheLimitTimesOut() throws {
        let l = try Listener(.hang)
        defer { l.stop() }
        let (o, elapsed) = run(HeartbeatClient(), "http://127.0.0.1:\(l.port)/ping", timeout: 1)
        #expect(o == .timedOut)
        #expect(elapsed >= 0.9 && elapsed < 4, "took \(elapsed) s")
        #expect(l.requests.count == 1)
    }

    @Test func cancelReportsCancelled() throws {
        let l = try Listener(.hang)
        defer { l.stop() }
        let (o, elapsed) = run(HeartbeatClient(), "http://127.0.0.1:\(l.port)/ping", timeout: 5, cancelAfter: 0.3)
        #expect(o == .cancelled)
        #expect(elapsed < 3)
    }

    @Test func refusedConnectionFails() throws {
        let l = try Listener(.status(200))
        let port = l.port
        l.stop()   // nothing listens there now
        let (o, _) = run(HeartbeatClient(), "http://127.0.0.1:\(port)/ping")
        guard case .failed(let detail) = o else { Issue.record("got \(o)"); return }
        #expect(!detail.contains("/ping"))
    }
}
