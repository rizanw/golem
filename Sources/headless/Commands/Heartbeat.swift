import ArgumentParser
import HeadlessCore

/// `headless heartbeat show|set URL|clear|test`.
struct Heartbeat: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Show, set, clear or test the Heartbeat_URL.",
        subcommands: [ShowURL.self, SetURL.self, ClearURL.self, SendTest.self]
    )

    /// `show`: the full saved URL, the one place it is printed.
    struct ShowURL: HeadlessCommand {
        static let configuration = CommandConfiguration(commandName: "show", abstract: "Print the full Heartbeat_URL.")

        func execute(_ env: CLIEnv) throws(CLIFailure) {
            guard case .heartbeatSettings(let url) = try CLI.exchange(.heartbeatSettings, env: env) else {
                throw .failed("unexpected reply from headlessd")
            }
            env.out(url ?? "Heartbeat: off")
        }
    }

    /// `set URL`: saves it and prints the masked result; a refusal or failed save exits 1.
    struct SetURL: HeadlessCommand {
        static let configuration = CommandConfiguration(commandName: "set", abstract: "Save a Heartbeat_URL and turn the Heartbeat on.")

        @Argument(help: "The monitoring service's http:// or https:// address.")
        var url: String

        func execute(_ env: CLIEnv) throws(CLIFailure) {
            let report = try CLI.send(.setHeartbeatURL(url), env: env)
            env.out("Heartbeat: \(StatusText.heartbeatState(report.heartbeat))")
        }
    }

    /// `clear`: forgets the URL and turns the Heartbeat off.
    struct ClearURL: HeadlessCommand {
        static let configuration = CommandConfiguration(commandName: "clear", abstract: "Forget the Heartbeat_URL and turn the Heartbeat off.")

        func execute(_ env: CLIEnv) throws(CLIFailure) {
            let report = try CLI.send(.setHeartbeatURL(nil), env: env)
            env.out("Heartbeat: \(StatusText.heartbeatState(report.heartbeat))")
        }
    }

    /// `test`: one send now; exit 0 only on a 2xx reply, 1 otherwise.
    struct SendTest: HeadlessCommand {
        static let configuration = CommandConfiguration(commandName: "test", abstract: "Send one test Heartbeat now.")

        func execute(_ env: CLIEnv) throws(CLIFailure) {
            guard case .heartbeatTest(let result) = try CLI.exchange(.testHeartbeat, env: env) else {
                throw .failed("unexpected reply from headlessd")
            }
            guard result.succeeded else { throw .failed(result.message) }
            env.out(result.message)
        }
    }
}
