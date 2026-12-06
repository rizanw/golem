import Foundation

/// A send in flight that can be stopped; its `done` then reports `.cancelled` (unless it already finished).
public protocol HeartbeatCancel: Sendable { func cancel() }

extension URLSessionTask: HeartbeatCancel {}

/// The outcome of one heartbeat GET.
public enum HeartbeatOutcome: Equatable, Sendable {
    /// A 2xx reply: the only success.
    case success(Int)
    /// Any other non-3xx reply.
    case httpStatus(Int)
    /// A 3xx reply; the redirect was not followed.
    case redirectRefused(Int)
    /// No reply within the limit.
    case timedOut
    /// A transport error; the detail is for the log only and never carries the URL.
    case failed(String)
    /// The caller cancelled the send.
    case cancelled
}

/// Sends one heartbeat: a GET to the stored URL, nothing else.
public protocol HeartbeatSending: Sendable {
    /// Calls `done` exactly once, on an arbitrary queue.
    func send(_ url: String, timeout: TimeInterval,
              done: @escaping @Sendable (HeartbeatOutcome) -> Void) -> HeartbeatCancel
}

/// The real client: an ephemeral `URLSession` with no cookies, cache or credentials that never follows a redirect.
/// Every send opens a fresh connection and closes it after the reply, so one dead connection can't hold up the sends after it.
public final class HeartbeatClient: HeartbeatSending {
    private final class Delegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        // A 3xx is never followed; the task completes with the 3xx response.
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    /// Ensures `done` runs once even when the deadline and the reply race.
    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var fired = false
        private let done: @Sendable (HeartbeatOutcome) -> Void
        init(_ done: @escaping @Sendable (HeartbeatOutcome) -> Void) { self.done = done }
        func fire(_ o: HeartbeatOutcome) {
            let first = lock.withLock { () -> Bool in
                defer { fired = true }
                return !fired
            }
            if first { done(o) }
        }
    }

    private struct NoURL: HeartbeatCancel { func cancel() {} }

    private let config: URLSessionConfiguration

    public init() {
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        c.httpCookieAcceptPolicy = .never
        c.urlCache = nil
        c.urlCredentialStorage = nil
        c.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config = c
    }

    public func send(_ url: String, timeout: TimeInterval,
                     done: @escaping @Sendable (HeartbeatOutcome) -> Void) -> HeartbeatCancel {
        let once = Once(done)
        // The URL exactly as saved; validation guarantees it round-trips.
        guard let u = URL(string: url) else {
            once.fire(.failed("not a URL"))
            return NoURL()
        }
        var req = URLRequest(url: u, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: timeout)
        req.httpMethod = "GET"
        req.httpBody = nil
        req.httpShouldHandleCookies = false
        req.setValue("close", forHTTPHeaderField: "Connection")
        let session = URLSession(configuration: config, delegate: Delegate(), delegateQueue: nil)
        let task = session.dataTask(with: req) { _, response, error in
            session.finishTasksAndInvalidate()
            if let error = error as? URLError {
                switch error.code {
                case .cancelled: once.fire(.cancelled)
                case .timedOut: once.fire(.timedOut)
                default: once.fire(.failed(Self.describe(error)))
                }
                return
            }
            if let error {
                once.fire(.failed(error.localizedDescription))
                return
            }
            guard let http = response as? HTTPURLResponse else {
                once.fire(.failed("not an HTTP reply"))
                return
            }
            switch http.statusCode {
            case 200..<300: once.fire(.success(http.statusCode))
            case 300..<400: once.fire(.redirectRefused(http.statusCode))
            default: once.fire(.httpStatus(http.statusCode))
            }
        }
        // A hard limit on the whole exchange, not just idle time.
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [weak session] in
            once.fire(.timedOut)
            session?.invalidateAndCancel()
        }
        task.resume()
        return task
    }

    /// Code and system text, never the URL (URLError's description can embed it).
    private static func describe(_ e: URLError) -> String {
        "\(e.code.rawValue) \(e.localizedDescription)"
    }
}
