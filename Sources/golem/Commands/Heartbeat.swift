import ArgumentParser
import GolemCore

struct Heartbeat: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Show, set, clear or test the heartbeat URL.",
        subcommands: [ShowURL.self, SetURL.self, ClearURL.self, SendTest.self]
    )

    /// `show`: the full saved URL, the one place it is printed.
    struct ShowURL: GolemCommand {
        static let configuration = CommandConfiguration(commandName: "show", abstract: "Print the full heartbeat URL.")

        func execute(_ env: CLIEnv) throws(CLIFailure) {
            guard case .heartbeatSettings(let url) = try CLI.exchange(.heartbeatSettings, env: env) else {
                throw .failed("unexpected reply from golemd")
            }
            env.out(url ?? "Heartbeat: off")
        }
    }

    /// `set URL`: saves it and prints the masked result; a refusal or failed save exits 1.
    struct SetURL: GolemCommand {
        static let configuration = CommandConfiguration(commandName: "set", abstract: "Save a heartbeat URL and turn the heartbeat on.")

        @Argument(help: "The monitoring service's http:// or https:// address.")
        var url: String

        func execute(_ env: CLIEnv) throws(CLIFailure) {
            let report = try CLI.send(.setHeartbeatURL(url), env: env)
            env.out("Heartbeat: \(StatusText.heartbeatState(report.heartbeat))")
        }
    }

    /// `clear`: forgets the URL and turns the heartbeat off.
    struct ClearURL: GolemCommand {
        static let configuration = CommandConfiguration(commandName: "clear", abstract: "Forget the heartbeat URL and turn the heartbeat off.")

        func execute(_ env: CLIEnv) throws(CLIFailure) {
            let report = try CLI.send(.setHeartbeatURL(nil), env: env)
            env.out("Heartbeat: \(StatusText.heartbeatState(report.heartbeat))")
        }
    }

    /// `test`: one send now; exit 0 only on a 2xx reply, 1 otherwise.
    struct SendTest: GolemCommand {
        static let configuration = CommandConfiguration(commandName: "test", abstract: "Send one test heartbeat now.")

        func execute(_ env: CLIEnv) throws(CLIFailure) {
            guard case .heartbeatTest(let result) = try CLI.exchange(.testHeartbeat, env: env) else {
                throw .failed("unexpected reply from golemd")
            }
            guard result.succeeded else { throw .failed(result.message) }
            env.out(result.message)
        }
    }
}
