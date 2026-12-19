import Foundation
import GolemCore

/// Gathers the readiness check `Facts` from the Mac itself, so `golem check` works with the daemon down.
/// Only the agent's state comes over the socket.
public struct Probes {
    /// Runs a tool and returns its exit status and stdout; nil when it cannot be launched.
    public typealias Runner = (_ path: String, _ args: [String]) -> (status: Int32, output: String)?

    public static let ownerFile = InstallPaths.ownerFile
    public static let loginWindowPlist = "/Library/Preferences/com.apple.loginwindow.plist"

    let run: Runner
    let ownerFile: String
    let loginWindowPlist: String

    public init(run: @escaping Runner = Probes.launch, ownerFile: String = Probes.ownerFile,
                loginWindowPlist: String = Probes.loginWindowPlist) {
        self.run = run
        self.ownerFile = ownerFile
        self.loginWindowPlist = loginWindowPlist
    }

    public func facts(socketPath: String = IPCClient.defaultPath) -> Facts {
        let daemon = Probes.daemon(socketPath: socketPath)
        let versions = Versions(cli: GolemVersion.current, daemon: daemon.version, agent: daemon.agent?.version,
                                homebrew: Homebrew.installedVersion())
        let arm = Probes.appleSilicon()
        return Facts(
            appleSilicon: arm,
            macOSMajor: ProcessInfo.processInfo.operatingSystemVersion.majorVersion,
            daemonUp: daemon.up,
            agent: daemon.agent,
            fileVault: fileVault(),
            autoLoginUID: autoLoginUID(),
            ownerUID: ownerUID(),
            autorestartSupported: autorestartSupported(),
            powerAttachStart: arm && powerAttachStart(),
            versions: versions
        )
    }

    /// Whether the Mac has an Apple silicon chip. It asks about the hardware, not the running process,
    /// so the answer stays true when `golem` itself runs under Rosetta.
    public static func appleSilicon() -> Bool {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        return sysctlbyname("hw.optional.arm64", &value, &size, nil, 0) == 0 && value == 1
    }

    /// Whether the daemon answers, the agent it knows of, and its own version (nil from an older daemon).
    /// A daemon that refuses this user still counts as up.
    public static func daemon(socketPath: String) -> (up: Bool, agent: AgentInfo?, version: String?) {
        guard let client = try? IPCClient(path: socketPath) else { return (false, nil, nil) }
        switch try? client.send(.readiness) {
        case .readiness(let agent, let version)?: return (true, agent, version)
        case nil: return (false, nil, nil)
        default: return (true, nil, nil)
        }
    }

    /// `fdesetup isactive` prints `true` when FileVault is on.
    public func fileVault() -> Bool {
        run("/usr/bin/fdesetup", ["isactive"])?.output.trimmingCharacters(in: .whitespacesAndNewlines) == "true"
    }

    /// The uid of `autoLoginUser` in loginwindow's preferences; nil when automatic login is off.
    public func autoLoginUID() -> UInt32? {
        guard let prefs = NSDictionary(contentsOfFile: loginWindowPlist),
              let name = prefs["autoLoginUser"] as? String, !name.isEmpty,
              let pw = getpwnam(name) else { return nil }
        return pw.pointee.pw_uid
    }

    /// The owner recorded at install; before install, the user running the check.
    public func ownerUID() -> UInt32? {
        OwnerFile.read(URL(fileURLWithPath: ownerFile)) ?? getuid()
    }

    /// `pmset -g` lists `autorestart` only where the Mac supports it.
    public func autorestartSupported() -> Bool {
        guard let r = run("/usr/sbin/pmset", ["-g"]), r.status == 0 else { return false }
        return PmsetSettings.parse(r.output).autorestart != nil
    }

    /// Apple Silicon starts on power attach unless `BootPreference` says otherwise.
    public func powerAttachStart() -> Bool {
        guard let r = run("/usr/sbin/nvram", ["BootPreference"]) else { return false }
        // A missing variable makes nvram exit non-zero: the default, which starts on power attach.
        return Probes.powerAttachStart(bootPreference: r.status == 0 ? r.output : nil)
    }

    /// `BootPreference` values: absent = start on lid open and power attach; `%00` = neither;
    /// `%01` = power attach only; `%02` = lid open only.
    public static func powerAttachStart(bootPreference output: String?) -> Bool {
        guard let output else { return true }
        let value = output.split(whereSeparator: { $0 == "\t" || $0 == " " || $0.isNewline }).dropFirst().first
        switch value {
        case "%00", "%02": return false
        default: return true
        }
    }

    public static func launch(_ path: String, _ args: [String]) -> (status: Int32, output: String)? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}
