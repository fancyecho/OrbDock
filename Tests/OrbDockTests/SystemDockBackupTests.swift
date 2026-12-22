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

    // MARK: Restoring

    private typealias Live = SystemDockManager.LiveDockValues
    private let hiddenByOrbDock = Live(autohide: true, delay: 1000, modifier: 0, tileSize: 16, magnification: false)

    private func arguments(_ backup: SystemDockManager.DockBackup?, _ live: SystemDockManager.LiveDockValues) -> [String] {
        SystemDockManager.restoreSteps(from: backup, live: live).map { $0.arguments.filter { $0 != "com.apple.dock" }.joined(separator: " ") }
    }

    func testRestoringPutsBackEveryValueTheUserHad() {
        let live = Live(autohide: true, delay: nil, modifier: 0.4, tileSize: 73, magnification: true)
        let backup = SystemDockManager.backup(existing: nil, live: live)
        XCTAssertEqual(arguments(backup, hiddenByOrbDock), [
            "write autohide -bool true",
            "delete autohide-delay",
            "write autohide-time-modifier -float 0.4",
            "write tilesize -float 73.0",
            "write magnification -bool true",
        ])
    }

    func testWithoutABackupTheTinyIconsGoToo() {
        XCTAssertEqual(arguments(nil, hiddenByOrbDock), [
            "delete autohide-delay", "delete autohide-time-modifier",
            "delete tilesize", "delete magnification",
            "write autohide -bool false",
        ])
    }

    func testWithoutABackupTheUsersOwnIconSizeIsLeftAlone() {
        let live = Live(autohide: true, delay: 1000, modifier: 0, tileSize: 48, magnification: true)
        XCTAssertFalse(arguments(nil, live).contains { $0.contains("tilesize") || $0.contains("magnification") })
    }

    func testOrbDocksOwnValuesAreNeverBackedUpAsTheUsers() {
        // Its settings were deleted while the Dock was hidden: there is no backup to go by.
        let backup = SystemDockManager.backup(existing: nil, live: hiddenByOrbDock)
        XCTAssertFalse(backup.hadAutohide)
        XCTAssertFalse(backup.hadDelay)
        XCTAssertFalse(backup.hadModifier)
        XCTAssertEqual(backup.tileSize?.isSet, false)
        XCTAssertEqual(backup.magnification?.isSet, false)
    }

    func testAnExistingBackupIsKeptAndOnlyFilledIn() {
        let first = SystemDockManager.backup(existing: nil, live: Live(autohide: false, tileSize: 60))
        let again = SystemDockManager.backup(existing: first, live: hiddenByOrbDock)
        XCTAssertEqual(again.tileSize?.value, 60)
        XCTAssertTrue(again.hadAutohide)
        XCTAssertFalse(again.autohideValue)
    }

    func testTheManualCommandUndoesEveryKeyOrbDockTouches() throws {
        let command = SystemDockManager.manualRecoveryCommand
        for key in ["autohide-delay", "autohide-time-modifier", "tilesize", "magnification", "autohide "] {
            XCTAssertTrue(command.contains("com.apple.dock \(key)"), key)
        }
        let readme = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("README.md")
        XCTAssertTrue(try String(contentsOf: readme, encoding: .utf8).contains(command), "the README shows the same command")
    }
}
