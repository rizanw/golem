// The `golem` command-line tool, which the Mac's owner uses to query and control Golem.
import ArgumentParser
import Foundation
import GolemCore
import GolemSystem

@main
struct Golem: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "golem",
        abstract: "Query and control Golem.",
        version: GolemVersion.current,
        subcommands: [Status.self, On.self, Off.self, Protect.self, Threshold.self, Password.self, Remote.self, Heartbeat.self, Check.self, Install.self, Uninstall.self]
    )

    /// Replaces ArgumentParser's `main()` so exit codes follow `GolemError`.
    static func main() {
        Foundation.exit(CLI.run(Array(CommandLine.arguments.dropFirst()), env: .live()))
    }
}

/// Everything a command touches outside itself, so tests can run the CLI in-process.
struct CLIEnv {
    var socketPath: String
    var out: (String) -> Void
    var err: (String) -> Void
    var timeZone: TimeZone
    /// The clock, so the status report's "today" rule can be tested.
    var now: () -> Date = Date.init
    /// Whether stdin is a terminal the owner can answer a prompt on.
    var stdinIsTerminal: Bool = false
    /// Whether text output may use colour.
    var color: Bool = false
    /// Shows `prompt` without a newline and reads one answer line; nil at end of input.
    var ask: (String) -> String? = { _ in nil }
    /// Shows `prompt` and reads one line from the terminal with echo off; nil when it cannot.
    var readSecret: (String) -> String? = { _ in nil }
    /// Gathers the readiness check facts for a socket path.
    var facts: (String) -> Facts = { Probes().facts(socketPath: $0) }
    /// What `install` touches: root check, SUDO_UID, build output, install root, launchctl.
    var install: InstallEnv = .live()

    /// `GOLEM_SOCKET` overrides the socket path, for development against a non-root daemon.
    static func live() -> CLIEnv {
        CLIEnv(
            socketPath: ProcessInfo.processInfo.environment["GOLEM_SOCKET"] ?? IPCClient.defaultPath,
            out: { FileHandle.standardOutput.write(Data(($0 + "\n").utf8)) },
            err: { FileHandle.standardError.write(Data(($0 + "\n").utf8)) },
            timeZone: .current,
            stdinIsTerminal: isatty(STDIN_FILENO) == 1,
            color: TextStyle.wantsColor(isTerminal: isatty(STDOUT_FILENO) == 1,
                                        environment: ProcessInfo.processInfo.environment),
            ask: { prompt in
                // The prompt goes to stderr so it shows even when stdout is piped.
                FileHandle.standardError.write(Data(prompt.utf8))
                return readLine(strippingNewline: true)
            },
            readSecret: { prompt in
                // readpassphrase talks to /dev/tty, so it works over SSH and never echoes.
                var buffer = [CChar](repeating: 0, count: 1024)
                defer { for i in buffer.indices { buffer[i] = 0 } }
                guard readpassphrase(prompt, &buffer, buffer.count, RPP_ECHO_OFF | RPP_REQUIRE_TTY) != nil else { return nil }
                let end = buffer.firstIndex(of: 0) ?? buffer.endIndex
                return String(decoding: buffer[..<end].map { UInt8(bitPattern: $0) }, as: UTF8.self)
            }
        )
    }
}

/// Why a command did not complete; each case owns its exit code.
enum CLIFailure: Error, Equatable {
    case failed(String)
    case usage(String)
    case notRunning
    case confirmationNeeded(String)
    /// The owner password was saved but the web console listener did not start.
    case webConsoleDown(String)
    /// Remote access stayed off because these items are missing.
    case remoteBlocked([RemoteGap])
    /// The command already printed its result; exit with this code and no message.
    case quiet(Int32)

    var exitCode: Int32 {
        switch self {
        case .failed: 1
        case .usage: 2
        case .notRunning: 3
        case .confirmationNeeded: 4
        case .webConsoleDown: 5
        case .remoteBlocked: 6
        case .quiet(let code): code
        }
    }

    var message: String {
        switch self {
        case .failed(let m), .usage(let m), .confirmationNeeded(let m): m
        case .webConsoleDown(let e): "saved, but the web console could not start: \(e)"
        case .remoteBlocked(let missing):
            (["Remote access stays off; first fix:"] + missing.map { "- \($0.rawValue): \($0.nextStep)" })
                .joined(separator: "\n")
        case .notRunning: "Golem is not running.\nRun `golem check` to see what is missing."
        case .quiet: ""
        }
    }
}

/// A verb that talks to the daemon. ArgumentParser parses it; `CLI.run` executes it with an environment.
protocol GolemCommand: ParsableCommand {
    func execute(_ env: CLIEnv) throws(CLIFailure)
}

extension GolemCommand {
    /// Never used: `CLI.run` calls `execute` instead.
    func run() throws { throw CleanExit.message("internal: use CLI.run") }
}

enum CLI {
    static let thresholdHint = "accepted values: \(State.thresholdRange.lowerBound)–\(State.thresholdRange.upperBound)"
    static let passwordTooShort = "password too short: at least \(OwnerPassword.minLength) characters"

    /// Parses and runs one command line; returns the process exit code.
    static func run(_ arguments: [String], env: CLIEnv) -> Int32 {
        /// Help and parse errors: help goes to stdout with 0, anything else is bad usage (exit 2).
        func parserOutcome(_ error: Error) -> Int32 {
            let message = Golem.fullMessage(for: error)
            if Golem.exitCode(for: error) == .success {
                if !message.isEmpty { env.out(message) }
                return 0
            }
            env.err(message)
            return CLIFailure.usage("").exitCode
        }
        let parsed: ParsableCommand
        do {
            parsed = try Golem.parseAsRoot(arguments)
        } catch {
            return parserOutcome(error)
        }
        guard let command = parsed as? GolemCommand else {
            // The root with no verb, or ArgumentParser's built-in `help <subcommand>`.
            var builtIn = parsed
            do {
                try builtIn.run()
                return 0
            } catch {
                return parserOutcome(error)
            }
        }
        do {
            try command.execute(env)
            return 0
        } catch {
            if !error.message.isEmpty { env.err(error.message) }
            return error.exitCode
        }
    }

    /// Sends one request and returns the report, or the matching failure for any other outcome.
    static func send(_ request: Request, env: CLIEnv) throws(CLIFailure) -> StatusReport {
        guard case .ok(let report) = try exchange(request, env: env) else {
            throw .failed("unexpected reply from golemd")
        }
        return report
    }

    /// Sends one request and returns any non-error reply; an `.error` reply becomes its failure.
    static func exchange(_ request: Request, env: CLIEnv) throws(CLIFailure) -> Response {
        let client: IPCClient
        do {
            client = try IPCClient(path: env.socketPath)
        } catch {
            // The socket is missing or refuses connections, so the daemon is not running.
            throw .notRunning
        }
        let reply: Response
        do {
            reply = try client.send(request)
        } catch {
            throw .failed("lost the connection to golemd: \(error)")
        }
        switch reply {
        case .error(.command(.thresholdOutOfRange)):
            throw .usage("threshold out of range (\(thresholdHint))")
        case .error(.command(.passwordTooShort)):
            throw .usage(passwordTooShort)
        case .error(.command(let e)):
            // Heartbeat and missing-hardware errors print a readable sentence instead of the raw code.
            // Heartbeat messages never quote the URL the owner typed, since it can hold a secret token.
            throw .failed(e.heartbeatMessage ?? e.hardwareMessage ?? e.rawValue)
        case .error(.notAuthorised):
            throw .failed("not authorised: only the owner may control Golem")
        case .error(.confirmationRequired(let warning)):
            throw .confirmationNeeded(warning)
        case .error(.system(let m)):
            throw .failed(m)
        case .error(.remoteAccessBlocked(let missing)):
            throw .remoteBlocked(missing)
        case .ok, .readiness, .desired, .webConsole, .heartbeatSettings, .heartbeatTest:
            return reply
        }
    }

    /// Runs a command and prints `summary` plus anything the daemon left unchanged.
    /// `yes` confirms a sleep warning up front; without it the owner is asked when they can be.
    static func command(_ c: Command, summary: String, yes: Bool = false, env: CLIEnv) throws(CLIFailure) {
        let report = try Confirm.send(c, yes: yes, env: env)
        env.out(summary)
        for name in report.leftUnchanged {
            env.out("Left unchanged (changed by hand): \(name)")
        }
    }
}

extension Protection: ExpressibleByArgument {}

/// `on` / `off` as a positional value.
enum Switch: String, CaseIterable, ExpressibleByArgument {
    case on, off
    var isOn: Bool { self == .on }
}
