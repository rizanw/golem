import Foundation
import Testing

/// `scripts/version.sh` turns a pushed tag into a release version and names source builds
/// after the newest version tag behind them.
@Suite("The version script")
struct VersionScriptTests {
    static let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let script = root.appending(path: "scripts/version.sh").path

    struct Result { var status: Int32; var out: String }

    @discardableResult
    static func run(_ executable: String, _ args: [String], in dir: URL? = nil) throws -> Result {
        let p = Process()
        p.executableURL = URL(filePath: executable)
        p.arguments = args
        if let dir { p.currentDirectoryURL = dir }
        // Keep the user's git config (hooks, signing, default branch) out of the temp repos.
        var env = ProcessInfo.processInfo.environment
        env["GIT_CONFIG_GLOBAL"] = "/dev/null"
        env["GIT_CONFIG_NOSYSTEM"] = "1"
        env["GIT_AUTHOR_NAME"] = "t"; env["GIT_AUTHOR_EMAIL"] = "t@example.com"
        env["GIT_COMMITTER_NAME"] = "t"; env["GIT_COMMITTER_EMAIL"] = "t@example.com"
        p.environment = env
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return Result(status: p.terminationStatus, out: String(decoding: data, as: UTF8.self))
    }

    static func version(_ args: [String], in dir: URL? = nil) throws -> Result {
        try run("/bin/bash", [script] + args, in: dir)
    }

    static func git(_ args: [String], in dir: URL) throws -> String {
        let r = try run("/usr/bin/git", args, in: dir)
        #expect(r.status == 0, "git \(args.joined(separator: " ")) failed")
        return r.out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: "golem-version-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func randomNumber(_ g: inout SplitMix) -> Int {
        // Mostly small numbers, sometimes large ones.
        Bool.random(using: &g) ? Int.random(in: 0...12, using: &g) : Int.random(in: 0...99_999, using: &g)
    }

    // MARK: tag

    @Test(arguments: 0..<100)
    func aStrictVersionTagPrintsItsNumbers(_ seed: Int) throws {
        var g = SplitMix(UInt64(seed) &+ 9_100)
        let numbers = (0..<3).map { _ in Self.randomNumber(&g) }
        let expected = numbers.map(String.init).joined(separator: ".")
        let r = try Self.version(["tag", "v" + expected])
        #expect(r.status == 0)
        #expect(r.out == expected + "\n")
    }

    @Test(arguments: 0..<100)
    func anythingElsePrintsNothingAndFails(_ seed: Int) throws {
        var g = SplitMix(UInt64(seed) &+ 9_200)
        let n = (0..<3).map { _ in String(Self.randomNumber(&g)) }
        let good = "v" + n.joined(separator: ".")
        let suffixes = ["-rc1", "-beta", "+build", ".0", "a", " ", "\n", "-dev"]
        let bad: [String] = [
            good + suffixes.randomElement(using: &g)!,
            n.joined(separator: "."),                          // no v
            "V" + n.joined(separator: "."),                    // capital V
            "v" + n.prefix(2).joined(separator: "."),          // two parts
            "v" + n.prefix(1).joined(separator: "."),          // one part
            " " + good,
            "refs/tags/" + good,
            "v0" + String(Int.random(in: 1...9, using: &g)) + "." + n[1] + "." + n[2],   // leading zero
            "v" + n[0] + "..." + n[2],
            "",
        ]
        let candidate = bad.randomElement(using: &g)!
        let r = try Self.version(["tag", candidate])
        #expect(r.status == 1, "accepted \(candidate.debugDescription)")
        #expect(r.out.isEmpty)
    }

    @Test func tagWithoutARefIsAUsageError() throws {
        #expect(try Self.version(["tag"]).status == 2)
        #expect(try Self.version([]).status == 2)
        #expect(try Self.version(["release"]).status == 2)
    }

    // MARK: dev

    /// A random straight history where some commits carry a version tag and some carry a tag
    /// that is not a version. Checking out any commit must report the nearest version tag at
    /// or before it, or 0.0.0-dev when there is none.
    @Test(arguments: 0..<12)
    func devIsTheNearestVersionTagBehindHead(_ seed: Int) throws {
        var g = SplitMix(UInt64(seed) &+ 9_300)
        let repo = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: repo) }
        _ = try Self.git(["init", "-q"], in: repo)

        var commits: [(sha: String, expected: String)] = []
        var latest = "0.0.0"
        for i in 0..<Int.random(in: 1...6, using: &g) {
            _ = try Self.git(["commit", "-q", "--allow-empty", "-m", "c\(i)"], in: repo)
            let sha = try Self.git(["rev-parse", "HEAD"], in: repo)
            switch Int.random(in: 0..<4, using: &g) {
            case 0:
                let v = (0..<3).map { _ in String(Self.randomNumber(&g)) }.joined(separator: ".")
                let annotated = Bool.random(using: &g)
                _ = try Self.git(annotated ? ["tag", "-a", "v" + v, "-m", v] : ["tag", "v" + v], in: repo)
                latest = v
            case 1:
                _ = try Self.git(["tag", ["release-\(i)", "build\(i)", "vnext\(i)"].randomElement(using: &g)!], in: repo)
            default:
                break
            }
            commits.append((sha, latest + "-dev"))
        }

        let pick = commits.randomElement(using: &g)!
        _ = try Self.git(["checkout", "-q", pick.sha], in: repo)
        let r = try Self.version(["dev"], in: repo)
        #expect(r.status == 0)
        #expect(r.out == pick.expected + "\n")
    }

    @Test func devOutsideAGitRepositoryIsZero() throws {
        let dir = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let r = try Self.version(["dev"], in: dir)
        #expect(r.status == 0)
        #expect(r.out == "0.0.0-dev\n")
    }

    @Test func devInARepositoryWithNoCommitsIsZero() throws {
        let repo = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: repo) }
        _ = try Self.git(["init", "-q"], in: repo)
        let r = try Self.version(["dev"], in: repo)
        #expect(r.status == 0)
        #expect(r.out == "0.0.0-dev\n")
    }
}
