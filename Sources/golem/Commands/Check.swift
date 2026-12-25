import ArgumentParser
import Foundation
import GolemCore

/// `golem check [--json]`: the readiness check.
/// Gathers its facts itself, so it works with the daemon down. Exit 1 only when an item is unmet.
struct Check: GolemCommand {
    static let configuration = CommandConfiguration(abstract: "List what Golem needs, each met or unmet.")

    @Flag(name: .long, help: "Print the check as one JSON object.")
    var json = false

    func execute(_ env: CLIEnv) throws(CLIFailure) {
        let (items, warnings) = readiness(env.facts(env.socketPath))
        if json {
            guard let data = try? WireJSON.encoder().encode(CheckReport(items: items, warnings: warnings)) else {
                throw .failed("could not encode the readiness check")
            }
            env.out(String(decoding: data, as: UTF8.self))
        } else {
            env.out(CheckText.render(items: items, warnings: warnings, style: TextStyle(color: env.color)))
        }
        let code = readinessExitCode(items)
        if code != 0 { throw .quiet(code) }
    }
}

enum CheckText {
    /// The header counts unmet items only, like the exit code; an item that is unknown or cannot be met
    /// on this Mac leaves nothing to fix.
    static func render(items: [Item], warnings: [String], style: TextStyle = .plain) -> String {
        let unmet = items.filter { if case .unmet = $0.state { true } else { false } }.count
        var lines = unmet == 0
            ? ["🗿 Ready", "   Nothing to fix"]
            : ["🗿 Not ready", "   " + style.warn("\(StatusText.count(unmet, "thing")) to fix")]
        lines.append("")
        for item in items {
            switch item.state {
            case .met:
                lines.append("  \(style.good("✓")) \(item.name)")
            case .unmet(let action, let needs):
                lines.append("  " + style.warn("▲ \(item.name)"))
                lines.append("      \(action)")
                lines.append("      Needs: \(describe(needs))")
            case .cannotBeMet(let reason):
                lines.append("  " + style.faint("- \(item.name)"))
                lines.append("      Cannot be met on this Mac: \(reason)")
            case .unknown(let reason):
                lines.append("  " + style.faint("? \(item.name)"))
                lines.append("      Unknown: \(reason)")
            }
        }
        if !warnings.isEmpty {
            lines += ["", "  Warnings"]
            lines += warnings.map { "    \(style.warn("!")) \($0)" }
        }
        return lines.joined(separator: "\n")
    }

    static func describe(_ n: Needs) -> String {
        switch n {
        case .nothing: "nothing beyond this terminal"
        case .remoteLogin: "Remote Login (SSH) only"
        case .screen: "Screen Sharing or an external display"
        }
    }
}

/// `--json` shape: snake_case keys, `schema_version`, explicit nulls for fields a state does not use.
struct CheckReport: Encodable {
    static let schemaVersion = 1
    let items: [Item]
    let warnings: [String]

    enum CodingKeys: String, CodingKey { case schemaVersion = "schema_version", items, warnings, ready }
    enum ItemKeys: String, CodingKey { case name, state, action, needs, reason }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(Self.schemaVersion, forKey: .schemaVersion)
        try c.encode(readinessExitCode(items) == 0, forKey: .ready)
        try c.encode(warnings, forKey: .warnings)
        var list = c.nestedUnkeyedContainer(forKey: .items)
        for item in items {
            var i = list.nestedContainer(keyedBy: ItemKeys.self)
            try i.encode(item.name, forKey: .name)
            var (state, action, needs, reason): (String, String?, Needs?, String?) = ("met", nil, nil, nil)
            switch item.state {
            case .met: break
            case .unmet(let a, let n): (state, action, needs) = ("unmet", a, n)
            case .cannotBeMet(let r): (state, reason) = ("cannot_be_met", r)
            case .unknown(let r): (state, reason) = ("unknown", r)
            }
            try i.encode(state, forKey: .state)
            try i.encode(action, forKey: .action)
            try i.encode(needs.map(jsonName), forKey: .needs)
            try i.encode(reason, forKey: .reason)
        }
    }

    private func jsonName(_ n: Needs) -> String {
        switch n {
        case .nothing: "nothing"
        case .remoteLogin: "remote_login"
        case .screen: "screen"
        }
    }
}
