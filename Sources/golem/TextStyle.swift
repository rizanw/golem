import Foundation

/// The symbols and colours shared by the plain-text output of `golem status` and `golem check`.
/// Every state has its own symbol, so the text reads the same without colour.
struct TextStyle {
    var color = false

    static let plain = TextStyle()

    /// Something that works.
    func good(_ s: String) -> String { paint(s, "32") }
    /// Something the owner should look at.
    func warn(_ s: String) -> String { paint(s, "33") }
    /// Something that is off or unknown. Dimmed rather than grey, which some terminal themes make invisible.
    func faint(_ s: String) -> String { paint(s, "2") }

    private func paint(_ s: String, _ code: String) -> String {
        color ? "\u{1B}[\(code)m\(s)\u{1B}[0m" : s
    }

    /// Whether to use colour: only on a terminal that can show it, and never when `NO_COLOR` is set.
    static func wantsColor(isTerminal: Bool, environment: [String: String]) -> Bool {
        isTerminal && (environment["NO_COLOR"] ?? "").isEmpty && environment["TERM"] != "dumb"
    }
}
