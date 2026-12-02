public enum Step: Equatable, Sendable {
    case capture(Protection), engage(Protection), restore(Protection)
}

/// Steps that make the engaged set equal to `desired.active`.
/// Restores only protections that left the set; captures only when no snapshot is stored.
public func plan(desired: Desired, engaged: Set<Protection>) -> [Step] {
    var steps: [Step] = []
    for p in Protection.allCases where engaged.contains(p) && !desired.active.contains(p) {
        steps.append(.restore(p))
    }
    for p in Protection.allCases where desired.active.contains(p) && !engaged.contains(p) {
        if desired.snapshots[p] == nil { steps.append(.capture(p)) }
        steps.append(.engage(p))
    }
    return steps
}

extension State {
    /// A protection is active while it is enabled and headless mode is on.
    public var activeProtections: Set<Protection> {
        headlessMode ? Set(Protection.allCases.filter { protections[$0] == true }) : []
    }
}

/// One device the agent protects.
/// `capture` returns the setting from before `engage` changed it, or nil while the device cannot be read;
/// `restore` puts it back (nil: nothing to put back). `engage` and `restore` are idempotent.
public protocol ProtectionDriver: AnyObject {
    func capture() -> Snapshot?
    func engage() throws
    func restore(_ s: Snapshot?)
    /// Calls `handler` (on any thread) when the device needs engaging again: another program changed it,
    /// or it became reachable (e.g. the lid opened).
    func observeChanges(_ handler: @escaping @Sendable () -> Void)
    /// True after a `restore` that could not reach the device yet (the built-in display with the lid closed).
    /// The agent then keeps the daemon's snapshot until a later restore finishes.
    var restorePending: Bool { get }
}

extension ProtectionDriver {
    public func observeChanges(_ handler: @escaping @Sendable () -> Void) {}
    public var restorePending: Bool { false }
}

/// Thrown by `engage` when there is nothing to change, e.g. a Mac with no built-in display.
/// Reported as `applied: true` with `reason`.
public struct NothingToEngage: Error, Equatable, Sendable {
    public let reason: String
    public init(_ reason: String) { self.reason = reason }
    public static let noBuiltInDevice = NothingToEngage("no built-in device")
}
