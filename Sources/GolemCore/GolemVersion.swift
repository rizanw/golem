import Foundation

/// The version this build of Golem reports.
///
/// `scripts/build.sh` links a small `Info.plist` into every binary's `__TEXT,__info_plist`
/// section, and the agent's bundle `Info.plist` carries the same value, so `Bundle.main` reads
/// it in all three programs. A plain `swift build` embeds nothing and reports `0.0.0-dev`.
public enum GolemVersion {
    /// What a build with no version stamp reports.
    public static let unstamped = "0.0.0-dev"

    public static var current: String { current(info: Bundle.main.infoDictionary) }

    /// `CFBundleShortVersionString` from `info`, or `unstamped` when it is missing or blank.
    static func current(info: [String: Any]?) -> String {
        guard let raw = info?["CFBundleShortVersionString"] as? String else { return unstamped }
        let version = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return version.isEmpty ? unstamped : version
    }
}
