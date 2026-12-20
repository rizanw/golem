/// What install reads from one program's code signature before copying anything.
public struct SignatureFacts: Equatable, Sendable {
    public let path: String
    public let valid: Bool
    public let adHoc: Bool
    /// SHA-256 of the leaf signing certificate, lowercase hex with no separators; nil when there is none.
    public let leafSHA256: String?

    public init(path: String, valid: Bool, adHoc: Bool, leafSHA256: String?) {
        self.path = path
        self.valid = valid
        self.adHoc = adHoc
        self.leafSHA256 = leafSHA256
    }

    /// The last path component, which names the program.
    var name: String { path.split(separator: "/").last.map(String.init) ?? path }
}

public enum SignatureVerdict: Equatable, Sendable {
    case install
    case installWithWarning(String)
    case refuse(String)
}

/// The certificate every release is signed with.
public enum ReleaseCertificate {
    /// SHA-256 of the release certificate, lowercase hex with no separators. Empty until the certificate
    /// is made, so every build installs with the warning until then.
    public static let sha256 = ""
}

/// The programs install copies, each of which must be signed.
public let signedPrograms = ["golemd", "golem", "GolemAgent.app"]

/// Whether a set of programs may be installed. Refuses a missing program, an invalid, ad-hoc or
/// certificate-less signature, or programs signed by different certificates. Installs without a warning
/// only when the shared certificate is the release one: a different certificate means macOS asks for
/// Input Monitoring again.
public func signatureVerdict(_ programs: [SignatureFacts], release: String) -> SignatureVerdict {
    let names = Set(programs.map(\.name))
    if let missing = signedPrograms.first(where: { !names.contains($0) }) {
        return .refuse("\(missing) is missing, so its signature cannot be checked")
    }
    for p in programs {
        if !p.valid { return .refuse("\(p.name) has an invalid code signature") }
        if p.adHoc { return .refuse("\(p.name) is ad-hoc signed, with no certificate behind it") }
        if p.leafSHA256 == nil { return .refuse("\(p.name) is signed without a certificate") }
    }
    let certificates = Set(programs.compactMap(\.leafSHA256))
    guard certificates.count == 1, let shared = certificates.first else {
        return .refuse("the programs are signed with different certificates")
    }
    if !release.isEmpty && shared == release { return .install }
    return .installWithWarning("these programs are not signed with the release certificate, "
                               + "so macOS will ask for Input Monitoring again")
}
