/// Whether `golem install` may copy its files from the directory it is running from.
public enum InstallSource: Equatable, Sendable {
    case here
    case refuse(String)
}

/// The command that runs `install` from the copy Homebrew put on disk.
public let kegInstallCommand = "sudo /opt/homebrew/bin/golem install"

/// Refuses to install from the installed copy, which would copy files onto themselves; `sudo golem install`
/// lands there when sudo's PATH finds the installed link first. `kegGolem` is the Homebrew release's `golem`
/// when it exists: the refusal names the command that installs it, and never runs it.
public func installSource(running: String, installedDir: String, kegGolem: String?) -> InstallSource {
    guard normalized(running) == normalized(installedDir) else { return .here }
    if kegGolem != nil {
        return .refuse("install runs from the Homebrew release, not the installed copy: run `\(kegInstallCommand)`")
    }
    return .refuse("install runs from a Homebrew install or the build output, not the installed copy")
}

/// A directory path without trailing slashes, so `/a/b/` and `/a/b` compare equal.
private func normalized(_ path: String) -> String {
    var p = Substring(path)
    while p.count > 1, p.hasSuffix("/") { p = p.dropLast() }
    return String(p)
}
