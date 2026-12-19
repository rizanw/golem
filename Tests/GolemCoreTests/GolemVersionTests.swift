import Foundation
import Testing
@testable import GolemCore

/// Under `swift test` the main bundle is the test runner, so these feed `current(info:)` directly.
@Suite("Build version")
struct GolemVersionTests {
    @Test(arguments: ["0.1.0", "1.2.3", "10.20.30", "1.2.3-dev", "0.0.0-dev"])
    func theStampedVersionIsReportedAsIs(version: String) {
        #expect(GolemVersion.current(info: ["CFBundleShortVersionString": version]) == version)
    }

    @Test func surroundingWhitespaceIsDropped() {
        #expect(GolemVersion.current(info: ["CFBundleShortVersionString": " 1.2.3\n"]) == "1.2.3")
    }

    @Test(arguments: [
        nil,
        [:],
        ["CFBundleVersion": "7"],
        ["CFBundleShortVersionString": ""],
        ["CFBundleShortVersionString": "  "],
        ["CFBundleShortVersionString": 3],
    ] as [[String: any Sendable]?])
    func anUnstampedBuildIsZeroDev(info: [String: any Sendable]?) {
        #expect(GolemVersion.current(info: info) == "0.0.0-dev")
    }

    @Test func theVersionLiveRunsThroughTheMainBundle() {
        #expect(GolemVersion.current == GolemVersion.current(info: Bundle.main.infoDictionary))
    }
}
