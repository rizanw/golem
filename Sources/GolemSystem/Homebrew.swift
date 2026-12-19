import Foundation

/// What Homebrew has installed, read from its files. Never runs `brew`, which refuses to run as root.
public enum Homebrew {
    /// The installed Golem version, from the `opt/golem` link target (`../Cellar/golem/1.2.3`);
    /// nil when Homebrew has no Golem or the link cannot be read.
    public static func installedVersion(prefix: String = "/opt/homebrew") -> String? {
        let link = (prefix as NSString).appendingPathComponent("opt/golem")
        guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: link) else { return nil }
        return version(fromLinkTarget: target)
    }

    /// The version in a keg path ending `Cellar/golem/V` or `Cellar/golem/V_N` (N a revision); nil for any other path.
    static func version(fromLinkTarget target: String) -> String? {
        let parts = target.split(separator: "/", omittingEmptySubsequences: true)
        guard parts.count >= 3, parts[parts.count - 3] == "Cellar", parts[parts.count - 2] == "golem" else { return nil }
        var keg = Substring(parts[parts.count - 1])
        if let underscore = keg.lastIndex(of: "_") {
            let revision = keg[keg.index(after: underscore)...]
            if !revision.isEmpty, revision.allSatisfy(\.isASCIIDigit) { keg = keg[..<underscore] }
        }
        guard let first = keg.first, first.isASCIIDigit,
              keg.allSatisfy({ $0.isASCIIDigit || $0.isASCIILetter || ".+-".contains($0) }) else { return nil }
        return String(keg)
    }
}

private extension Character {
    var isASCIIDigit: Bool { isASCII && isNumber }
    var isASCIILetter: Bool { isASCII && isLetter }
}
