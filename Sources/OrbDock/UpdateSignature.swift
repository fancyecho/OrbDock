import Foundation
import Security

/// Whether an update comes from whoever signed the app it replaces.
///
/// macOS grants a permission to an app's designated requirement: for a certificate of one's own, the
/// app's identifier and that very certificate. An update that doesn't meet the requirement would lose
/// every permission OrbDock has, and may not be OrbDock's at all.
enum UpdateSignature {
    static func isUpdate(at candidateURL: URL, signedLikeAppAt currentURL: URL) -> Bool {
        guard let current = staticCode(at: currentURL),
              let candidate = staticCode(at: candidateURL),
              let isSignedByCertificate = isSignedByCertificate(current) else { return false }
        // An ad-hoc signature is nobody's, so there is nobody to hold the update to.
        guard isSignedByCertificate else { return true }

        var requirement: SecRequirement?
        guard SecCodeCopyDesignatedRequirement(current, [], &requirement) == errSecSuccess, let requirement else { return false }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
        return SecStaticCodeCheckValidity(candidate, flags, requirement) == errSecSuccess
    }

    private static func staticCode(at url: URL) -> SecStaticCode? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess else { return nil }
        return code
    }

    /// Nil when the signature can't be read.
    private static func isSignedByCertificate(_ code: SecStaticCode) -> Bool? {
        var information: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard SecCodeCopySigningInformation(code, flags, &information) == errSecSuccess,
              let information = information as? [CFString: Any] else { return nil }
        return (information[kSecCodeInfoCertificates] as? [SecCertificate])?.isEmpty == false
    }
}
