import Foundation
import Testing

/// Code, comments and test names describe behaviour in plain words. Planning ids (requirement,
/// task and design-section numbers) and underscored glossary terms mean nothing to a reader
/// without the planning files, so none may appear outside `.steno/`.
@Suite("No planning references in the code")
struct SpecReferenceTests {
    static let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let folders = ["Sources", "Tests", "Resources", "scripts", "site/src", "site/scripts", "site/tests", "site/public"]
    static let rootFiles = ["Package.swift", "site/astro.config.mjs", "site/playwright.config.mjs", "site/vitest.config.mjs"]
    static let extensions: Set<String> = ["swift", "mjs", "js", "ts", "astro", "css", "html", "sh", "plist", "svg"]

    static let patterns: [(String, String)] = [
        ("requirement or task id", #"\b[RT][0-9]+(\.[0-9]+)+\b"#),
        ("task id", #"\bT[0-9]+\b"#),
        ("design section id", #"\bD-[a-z][a-z0-9-]*\b"#),
        ("numbered property", #"\bPropert(y|ies) [0-9]+\b"#),
        ("numbered property in a name", #"\bproperty[0-9]+[A-Z]"#),
        ("glossary term", #"\b[A-Z][a-z]+(_[A-Z][A-Za-z]+)+\b"#),
    ]

    static func sourceFiles() -> [URL] {
        let fm = FileManager.default
        var files = rootFiles.map { root.appending(path: $0) }.filter { fm.fileExists(atPath: $0.path) }
        for folder in folders {
            guard let walker = fm.enumerator(at: root.appending(path: folder), includingPropertiesForKeys: nil) else { continue }
            for case let url as URL in walker where extensions.contains(url.pathExtension) {
                files.append(url)
            }
        }
        return files
    }

    @Test("source files cite behaviour, not planning ids or glossary terms")
    func noPlanningReferences() throws {
        let regexes = try Self.patterns.map { ($0.0, try NSRegularExpression(pattern: $0.1)) }
        var hits: [String] = []
        let files = Self.sourceFiles()
        #expect(files.count > 50, "found only \(files.count) files; is the root right?")
        for file in files {
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
            for (number, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                let s = String(line)
                for (kind, regex) in regexes
                where regex.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil {
                    let path = file.path.replacingOccurrences(of: Self.root.path + "/", with: "")
                    hits.append("\(path):\(number + 1) (\(kind)): \(s.trimmingCharacters(in: .whitespaces))")
                }
            }
        }
        #expect(hits.isEmpty, "\(hits.count) planning references:\n\(hits.joined(separator: "\n"))")
    }
}
