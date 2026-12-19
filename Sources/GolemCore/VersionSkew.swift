/// Whether the running parts of Golem disagree on their version.
///
/// Compares the daemon's and agent's versions when they run, and the Homebrew keg's when it is known.
/// `cli` is never compared, so the answer does not depend on which `golem` asks. A stopped part is left out;
/// a running daemon or agent that reports no version predates version reporting and counts as skewed.
public func versionSkew(_ v: Versions, daemonUp: Bool, agentUp: Bool) -> Bool {
    var known: [String] = []
    if daemonUp {
        guard let daemon = v.daemon else { return true }
        known.append(daemon)
    }
    if agentUp {
        guard let agent = v.agent else { return true }
        known.append(agent)
    }
    if let homebrew = v.homebrew { known.append(homebrew) }
    return Set(known).count > 1
}
