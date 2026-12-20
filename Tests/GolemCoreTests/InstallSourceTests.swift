import Testing
@testable import GolemCore

@Suite("Install source")
struct InstallSourceTests {
    let installed = "/usr/local/libexec/golem"

    @Test(arguments: ["/opt/homebrew/Cellar/golem/1.2.3/libexec", "/Users/o/golem/dist", "/usr/local/libexec/golem2"])
    func anyOtherDirectoryInstalls(running: String) {
        #expect(installSource(running: running, installedDir: installed, kegGolem: nil) == .here)
        #expect(installSource(running: running, installedDir: installed, kegGolem: "/k/golem") == .here)
    }

    @Test(arguments: ["/usr/local/libexec/golem", "/usr/local/libexec/golem/"])
    func installedCopyWithKegNamesTheKegCommand(running: String) {
        #expect(installSource(running: running, installedDir: installed, kegGolem: "/opt/homebrew/opt/golem/libexec/golem")
                == .refuse("install runs from the Homebrew release, not the installed copy: run `\(kegInstallCommand)`"))
    }

    @Test func installedCopyWithoutKegRefusesWithoutACommand() {
        guard case .refuse(let reason) = installSource(running: installed, installedDir: installed, kegGolem: nil) else {
            Issue.record("expected a refusal")
            return
        }
        #expect(reason.contains("not the installed copy") && !reason.contains(kegInstallCommand))
    }
}
