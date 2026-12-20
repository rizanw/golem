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
            env.out(CheckText.render(items: items, warnings: warnings))
        }
        let code = readinessExitCode(items)
        if code != 0 { throw .quiet(code) }
    }
}

enum CheckText {
    static func render(items: [Item], warnings: [String]) -> String {
        var lines: [String] = []
        for item in items {
            switch item.state {
            case .met:
                lines.append("[met]    \(item.name)")
            case .unmet(let action, let needs):
                lines.append("[unmet]  \(item.name)")
                lines.append("         \(action)")
                lines.append("         Needs: \(describe(needs))")
            case .cannotBeMet(let reason):
                lines.append("[cannot] \(item.name)")
                lines.append("         Cannot be met on this Mac: \(reason)")
            case .unknown(let reason):
                lines.append("[unknown] \(item.name)")
                lines.append("         Unknown: \(reason)")
            }
        }
        if !warnings.isEmpty {
            lines.append("")
            lines.append("Warnings:")
            lines += warnings.map { "  ! \($0)" }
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
