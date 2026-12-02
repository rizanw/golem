/// One system setting Golem changed: its value before, and the value Golem set.
public struct LedgerEntry: Codable, Equatable, Sendable {
    public let setting: String
    public let before: String
    public let applied: String
    public init(setting: String, before: String, applied: String) {
        self.setting = setting
        self.before = before
        self.applied = applied
    }
}

/// What to do with system settings when headless mode goes off or Golem is removed.
public struct LedgerRelease: Equatable, Sendable {
    /// Settings to write back, with the value to write.
    public let restore: [String: String]
    /// Settings left alone because their current value no longer equals `applied` (changed by hand).
    public let changedByHand: [String]
    /// The ledger after release: always empty for the released settings.
    public let ledger: [LedgerEntry]
}

/// When headless mode turns on, or the daemon restarts with it on: record each setting about to be changed, only when no entry exists,
/// so a restart never overwrites the original value.
public func ledgerEngage(
    _ ledger: [LedgerEntry],
    current: [String: String],
    applying: [String: String]
) -> [LedgerEntry] {
    var result = ledger
    for setting in applying.keys.sorted() where !result.contains(where: { $0.setting == setting }) {
        guard let before = current[setting], let applied = applying[setting] else { continue }
        result.append(LedgerEntry(setting: setting, before: before, applied: applied))
    }
    return result
}

/// When headless mode turns off or Golem is uninstalled: restore each entry only when the current value still equals `applied`,
/// report the others, and delete every entry either way.
public func ledgerRelease(_ ledger: [LedgerEntry], current: [String: String]) -> LedgerRelease {
    var restore: [String: String] = [:]
    var changed: [String] = []
    for e in ledger {
        if current[e.setting] == e.applied {
            restore[e.setting] = e.before
        } else {
            changed.append(e.setting)
        }
    }
    return LedgerRelease(restore: restore, changedByHand: changed, ledger: [])
}
