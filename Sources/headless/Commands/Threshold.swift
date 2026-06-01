import ArgumentParser
import HeadlessCore

/// `headless threshold <5-50>`. The range is checked here, before the daemon is contacted.
struct Threshold: HeadlessCommand {
    static let configuration = CommandConfiguration(abstract: "Set the Low_Battery_Threshold in percent.")

    @Argument(help: "Battery percentage, 5 to 50.")
    var percent: Int

    func validate() throws {
        guard State.thresholdRange.contains(percent) else {
            throw ValidationError("threshold \(percent) is out of range (\(CLI.thresholdHint))")
        }
    }

    func execute(_ env: CLIEnv) throws(CLIFailure) {
        try CLI.command(.setThreshold(percent), summary: "Low battery threshold: \(percent) %", env: env)
    }
}
