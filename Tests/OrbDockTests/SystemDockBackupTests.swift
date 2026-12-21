import XCTest
@testable import OrbDock

final class SystemDockBackupTests: XCTestCase {
    func testBackupsFromBeforeTheIconSizeWasSavedStillDecode() throws {
        // Exactly what OrbDock 1.2 wrote: no tile size or magnification yet.
        let old = #"{"hadModifier":false,"modifierValue":0.5,"hadDelay":false,"delayValue":0,"hadAutohide":true,"autohideValue":true}"#
        let backup = try JSONDecoder().decode(SystemDockManager.DockBackup.self, from: Data(old.utf8))
        XCTAssertTrue(backup.autohideValue)
        XCTAssertNil(backup.tileSize, "filled in from the live value on the next takeover")
        XCTAssertNil(backup.magnification)
    }

    func testTheIconSizeAndMagnificationRoundTrip() throws {
        var backup = SystemDockManager.DockBackup(
            hadAutohide: false, autohideValue: false, hadDelay: false, delayValue: 0, hadModifier: false, modifierValue: 0.5
        )
        backup.tileSize = .init(isSet: true, value: 73)
        backup.magnification = .init(isSet: false, value: false)
        let decoded = try JSONDecoder().decode(SystemDockManager.DockBackup.self, from: JSONEncoder().encode(backup))
        XCTAssertEqual(decoded.tileSize?.value, 73)
        XCTAssertEqual(decoded.tileSize?.isSet, true)
        XCTAssertEqual(decoded.magnification?.isSet, false, "an unset key is deleted again on restore")
    }
}
