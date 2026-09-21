import Foundation

/// Counts wrong owner passwords per device and locks a device out.
/// "Device" is the client IP address from the connection, never a cookie.
public struct LoginThrottle: Sendable {
    public static let maxFailures = 5
    public static let lockout: TimeInterval = 300

    struct Entry: Equatable, Sendable {
        var failures = 0
        var lockedUntil: Date?
    }

    private(set) var entries: [String: Entry] = [:]

    public init() {}

    /// nil when `device` may try a password; otherwise the time it may try again.
    public func check(_ device: String, now: Date) -> Date? {
        guard let until = entries[device]?.lockedUntil, now < until else { return nil }
        return until
    }

    /// Records one login result. The fifth failure in a row locks the device until `now + lockout`;
    /// a success resets its count. Failures while locked are ignored (the server refuses them before
    /// checking the password), so a lockout is never extended. Entries whose lockout has passed are dropped.
    public mutating func record(_ device: String, success: Bool, now: Date) {
        entries = entries.filter { _, e in
            guard let until = e.lockedUntil else { return true }
            return now < until
        }
        if success {
            entries[device] = nil
            return
        }
        var e = entries[device] ?? Entry()
        guard e.lockedUntil == nil else { return }
        e.failures += 1
        if e.failures >= Self.maxFailures {
            e = Entry(failures: 0, lockedUntil: now.addingTimeInterval(Self.lockout))
        }
        entries[device] = e
    }
}
