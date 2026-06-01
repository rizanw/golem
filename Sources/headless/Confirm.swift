import Foundation
import HeadlessCore

/// The CLI half of the sleep warning. The daemon decides whether a command is risky;
/// this decides how the Owner confirms it.
enum Confirm {
    static let prompt = "Continue? [y/N] "

    /// Sends `c`. `yes` sends `confirm: true` at once, whatever stdin is. Otherwise a `confirmationRequired`
    /// reply is put to the Owner on a terminal, and fails with exit 4 when stdin is not a terminal.
    static func send(_ c: Command, yes: Bool, env: CLIEnv) throws(CLIFailure) -> StatusReport {
        do {
            return try CLI.send(.command(c, confirm: yes), env: env)
        } catch .confirmationNeeded(let warning) {
            guard env.stdinIsTerminal else {
                throw .confirmationNeeded("\(warning)\nRun the command again with --yes to confirm.")
            }
            env.err(warning)
            guard accepts(env.ask(prompt)) else {
                throw .failed("Cancelled; nothing was changed.")
            }
            return try CLI.send(.command(c, confirm: true), env: env)
        }
    }

    /// Only an explicit yes counts; an empty line or end of input means no.
    static func accepts(_ answer: String?) -> Bool {
        guard let a = answer?.trimmingCharacters(in: .whitespaces).lowercased() else { return false }
        return a == "y" || a == "yes"
    }
}
