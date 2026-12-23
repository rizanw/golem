import Foundation
import GolemCore
import Testing

/// The public docs quote values and commands that live in code; these keep the copies honest.
@Suite("Docs match the code")
struct DocsTests {
    static let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    static func read(_ path: String) throws -> String {
        try String(contentsOf: root.appending(path: path), encoding: .utf8)
    }

    @Test("the security policy and the docs publish the release certificate's fingerprint")
    func releaseFingerprint() throws {
        for file in ["SECURITY.md", "docs/release-certificate.md"] {
            #expect(try Self.read(file).contains(ReleaseCertificate.sha256), "\(file) shows a different fingerprint")
        }
    }

    @Test("install, upgrade and uninstall give the Homebrew steps in order")
    func homebrewSteps() throws {
        let steps: [(String, [String])] = [
            ("docs/install.md", ["brew install rizanw/tap/golem", "sudo /opt/homebrew/bin/golem install"]),
            ("README.md", ["brew install rizanw/tap/golem", "sudo /opt/homebrew/bin/golem install"]),
            ("docs/upgrade.md", ["brew upgrade golem", "sudo /opt/homebrew/bin/golem install"]),
            ("docs/uninstall.md", ["sudo golem uninstall", "brew uninstall golem"]),
        ]
        for (file, commands) in steps {
            let text = try Self.read(file)
            let positions = commands.map { text.range(of: $0)?.lowerBound }
            #expect(positions.allSatisfy { $0 != nil }, "\(file) is missing one of \(commands)")
            let found = positions.compactMap { $0 }
            #expect(found == found.sorted(), "\(file) gives \(commands) out of order")
        }
    }

    @Test("only the contributor guide asks for a Swift toolchain")
    func toolchainOnlyInContributing() throws {
        for file in ["README.md", "docs/install.md", "docs/requirements.md", "docs/upgrade.md", "docs/uninstall.md"] {
            let text = try Self.read(file)
            #expect(!text.contains("Xcode") && !text.contains("toolchain"), "\(file) mentions a Swift toolchain")
        }
        #expect(try Self.read("CONTRIBUTING.md").contains("Xcode 26 or later (Swift 6.2)"))
    }
}
