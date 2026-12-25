import XCTest
@testable import OrbDock

/// The bundles in `Fixtures` hold nothing but an Info.plist and a signature. They were signed with two
/// self-made certificates, whose keys no longer exist, and are named after certificate and version:
///
///     codesign --timestamp=none --sign "OrbDock Test Fixture A" certificate-a-1.1.bundle
final class UpdateSignatureTests: XCTestCase {
    private var scratch: URL!

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory.appendingPathComponent("UpdateSignatureTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: scratch)
    }

    func testAnotherVersionSignedWithTheSameCertificateIsAnUpdate() {
        XCTAssertTrue(UpdateSignature.isUpdate(at: fixture("certificate-a-1.1"), signedLikeAppAt: fixture("certificate-a-1.0")))
    }

    func testAnotherCertificateIsRefused() {
        XCTAssertFalse(UpdateSignature.isUpdate(at: fixture("certificate-b-1.1"), signedLikeAppAt: fixture("certificate-a-1.0")))
    }

    func testAnAdHocSignatureCannotFollowACertificate() throws {
        let adHoc = try adHocCopy(of: "certificate-a-1.1")
        XCTAssertFalse(UpdateSignature.isUpdate(at: adHoc, signedLikeAppAt: fixture("certificate-a-1.0")))
    }

    /// Versions up to 1.4.4 have ad-hoc signatures, and so do builds from source.
    func testAnythingCanFollowAnAdHocSignature() throws {
        let adHoc = try adHocCopy(of: "certificate-a-1.0")
        XCTAssertTrue(UpdateSignature.isUpdate(at: fixture("certificate-a-1.1"), signedLikeAppAt: adHoc))
        XCTAssertTrue(UpdateSignature.isUpdate(at: try adHocCopy(of: "certificate-a-1.1"), signedLikeAppAt: adHoc))
    }

    func testAnUpdateAlteredAfterSigningIsRefused() throws {
        let altered = scratch.appendingPathComponent("altered.bundle")
        try FileManager.default.copyItem(at: fixture("certificate-a-1.1"), to: altered)
        let plist = altered.appendingPathComponent("Contents/Info.plist")
        let text = try String(contentsOf: plist, encoding: .utf8)
        try text.replacingOccurrences(of: "1.1", with: "9.9").write(to: plist, atomically: true, encoding: .utf8)
        XCTAssertFalse(UpdateSignature.isUpdate(at: altered, signedLikeAppAt: fixture("certificate-a-1.0")))
    }

    func testAnAppThatCannotBeReadIsRefused() {
        let missing = scratch.appendingPathComponent("missing.bundle")
        XCTAssertFalse(UpdateSignature.isUpdate(at: missing, signedLikeAppAt: fixture("certificate-a-1.0")))
        XCTAssertFalse(UpdateSignature.isUpdate(at: fixture("certificate-a-1.1"), signedLikeAppAt: missing))
    }

    private func fixture(_ name: String) -> URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/\(name).bundle")
    }

    private func adHocCopy(of name: String) throws -> URL {
        let copy = scratch.appendingPathComponent("\(name)-ad-hoc.bundle")
        try FileManager.default.copyItem(at: fixture(name), to: copy)
        let codesign = Process()
        codesign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        codesign.arguments = ["--force", "--sign", "-", copy.path]
        codesign.standardError = FileHandle.nullDevice
        try codesign.run()
        codesign.waitUntilExit()
        XCTAssertEqual(codesign.terminationStatus, 0)
        return copy
    }
}
