import ArgumentParser
import HeadlessCore

/// `headless password`. The password is never an argument,
/// because arguments are visible in `ps`.
struct Password: HeadlessCommand {
    static let configuration = CommandConfiguration(
        abstract: "Set the Owner_Password and turn the Web_Console on.",
        discussion: "Asks twice on a terminal with echo off; with no terminal, reads one line from stdin."
    )

    func execute(_ env: CLIEnv) throws(CLIFailure) {
        let password = try read(env)
        // Checked here, before the daemon is contacted.
        guard OwnerPassword.validate(password) == nil else { throw .usage(CLI.passwordTooShort) }
        guard case .webConsole(let addresses, let error) = try CLI.exchange(.setPassword(password), env: env) else {
            throw .failed("unexpected reply from headlessd")
        }
        if let error { throw .webConsoleDown(error) }
        env.out("Owner password saved.")
        if addresses.isEmpty {
            env.out("Web console: this Mac has no local host name; use its IP address on port 8420.")
        }
        for address in addresses {
            env.out("Web console: \(address)")
        }
    }

    private func read(_ env: CLIEnv) throws(CLIFailure) -> String {
        guard env.stdinIsTerminal else {
            guard let line = env.ask("") else { throw .usage("no password on stdin") }
            return line
        }
        guard let first = env.readSecret("New owner password: "),
              let second = env.readSecret("Repeat the password: ") else {
            throw .failed("could not read the password from the terminal")
        }
        guard first == second else { throw .usage("passwords do not match") }
        return first
    }
}
