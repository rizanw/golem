import CryptoKit
import Foundation
import GolemCore
import Security

/// Reads one program's code signature, so install can check it before copying anything.
public protocol CodeSignatureReading: Sendable {
    func facts(at path: URL) -> SignatureFacts
}

/// The Security framework reader: strict, deep validation plus the leaf certificate's SHA-256.
public struct CodeSignature: CodeSignatureReading {
    public init() {}

    public func facts(at path: URL) -> SignatureFacts {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(path as CFURL, [], &code) == errSecSuccess, let code else {
            return SignatureFacts(path: path.path, valid: false, adHoc: false, leafSHA256: nil)
        }
        let checks = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        let valid = SecStaticCodeCheckValidity(code, checks, nil) == errSecSuccess

        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as? [String: Any] else {
            return SignatureFacts(path: path.path, valid: valid, adHoc: false, leafSHA256: nil)
        }
        let flags = (dict[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0
        let adHoc = flags & SecCodeSignatureFlags.adhoc.rawValue != 0
        let leaf = (dict[kSecCodeInfoCertificates as String] as? [SecCertificate])?.first
        return SignatureFacts(path: path.path, valid: valid, adHoc: adHoc, leafSHA256: leaf.map(Self.sha256))
    }

    /// SHA-256 of the certificate's DER bytes, lowercase hex with no separators.
    static func sha256(_ certificate: SecCertificate) -> String {
        let der = SecCertificateCopyData(certificate) as Data
        return SHA256.hash(data: der).map { String(format: "%02x", $0) }.joined()
    }
}
