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
    private let hiddenByOrbDock = SystemDockManager.takenOver(edge: .left, modifier: nil)
    /// As OrbDock 1.4 left the Dock.
    private let hiddenByOldOrbDock = Live(autohide: true, delay: 1000, modifier: 0, tileSize: 16, magnification: false, orientation: "right")

    func testRestoringPutsBackEveryValueTheUserHad() {
        let own = Live(
            autohide: true, delay: nil, modifier: 0.4, tileSize: 73, magnification: true, orientation: "right", noBouncing: nil
        )
        let backup = SystemDockManager.backup(existing: nil, live: own)
        XCTAssertEqual(SystemDockManager.original(from: backup, live: hiddenByOrbDock), own)
    }

    func testValuesThatWereNeverSetAreUnsetAgain() {
        let backup = SystemDockManager.backup(existing: nil, live: Live())
        XCTAssertEqual(SystemDockManager.original(from: backup, live: hiddenByOrbDock), Live())
    }

    func testWithoutABackupTheTinyIconsGoToo() {
        XCTAssertEqual(SystemDockManager.original(from: nil, live: hiddenByOrbDock), Live(autohide: false))
        XCTAssertEqual(
            SystemDockManager.original(from: nil, live: hiddenByOldOrbDock), Live(autohide: false, orientation: "right"),
            "the old OrbDock left the edge alone, so that is the user's own"
        )
    }

    func testWithoutABackupTheUsersOwnIconSizeIsLeftAlone() {
        let live = Live(autohide: true, delay: 1000, modifier: 0, tileSize: 48, magnification: true)
        let restored = SystemDockManager.original(from: nil, live: live)
        XCTAssertEqual(restored.tileSize, 48)
        XCTAssertEqual(restored.magnification, true)
    }

    func testOrbDocksOwnValuesAreNeverBackedUpAsTheUsers() {
        // Its settings were deleted while the Dock was hidden: there is no backup to go by.
        let backup = SystemDockManager.backup(existing: nil, live: hiddenByOrbDock)
        XCTAssertFalse(backup.hadAutohide)
        XCTAssertFalse(backup.hadDelay)
        XCTAssertFalse(backup.hadModifier)
        XCTAssertEqual(backup.tileSize?.isSet, false)
        XCTAssertEqual(backup.magnification?.isSet, false)
        XCTAssertEqual(backup.orientation?.isSet, false)
        XCTAssertEqual(backup.noBouncing?.isSet, false)
    }

    func testAnExistingBackupIsKeptAndOnlyFilledIn() {
        let first = SystemDockManager.backup(existing: nil, live: Live(autohide: false, tileSize: 60, orientation: "bottom"))
        let again = SystemDockManager.backup(existing: first, live: hiddenByOrbDock)
        XCTAssertEqual(again.tileSize?.value, 60)
        XCTAssertEqual(again.orientation?.value, "bottom")
        XCTAssertTrue(again.hadAutohide)
        XCTAssertFalse(again.autohideValue)
    }

    // MARK: Taking Over

    func testADockHiddenByAnOlderOrbDockIsTakenOverAgain() {
        XCTAssertTrue(hiddenByOldOrbDock.isHiddenByOrbDock)
        XCTAssertFalse(hiddenByOldOrbDock.isFullyTakenOver(edge: .right))

        // Its backup knows nothing of the edge or the bounces: those are still the user's.
        var backup = SystemDockManager.DockBackup(
            hadAutohide: true, autohideValue: false, hadDelay: false, delayValue: 0, hadModifier: false, modifierValue: 0.5
        )
        backup.tileSize = .init(isSet: true, value: 73)
        backup.magnification = .init(isSet: true, value: true)
        let filled = SystemDockManager.backup(existing: backup, live: hiddenByOldOrbDock)
        XCTAssertEqual(
            SystemDockManager.original(from: filled, live: hiddenByOldOrbDock),
            Live(autohide: false, tileSize: 73, magnification: true, orientation: "right")
        )
    }

    func testABackupThatLacksValuesNeverPassesOffOrbDocksOwn() {
        let old = SystemDockManager.DockBackup(
            hadAutohide: true, autohideValue: true, hadDelay: true, delayValue: 0.2, hadModifier: false, modifierValue: 0.5
        )
        XCTAssertEqual(SystemDockManager.original(from: old, live: hiddenByOrbDock), Live(autohide: true, delay: 0.2))
    }

    func testTheHiddenDockBelongsOnOrbDocksEdge() {
        XCTAssertTrue(hiddenByOrbDock.isFullyTakenOver(edge: .left))
        XCTAssertFalse(hiddenByOrbDock.isFullyTakenOver(edge: .bottom), "OrbDock couldn't cover it there")
    }

    func testTurningAutoHideOffElsewhereUndoesTheTakeover() {
        var live = hiddenByOrbDock
        live.autohide = false
        XCTAssertFalse(live.isHiddenByOrbDock)
        XCTAssertFalse(live.isFullyTakenOver(edge: .left))
    }

    func testTheSizeSliderReachesTheSizeAskedFor() {
        /// What the Dock makes of the slider's position.
        func points(_ fraction: Float) -> Int { Int(Double(fraction) * 112 + 16) }
        for size in [1, 16, 17, 48, 52, 64, 73, 127, 128] {
            XCTAssertEqual(points(SystemDockControls.tileFraction(Double(size))), size)
        }
    }

    func testTheManualCommandUndoesEveryKeyOrbDockTouches() throws {
        let command = SystemDockManager.manualRecoveryCommand
        for key in ["autohide-delay", "autohide-time-modifier", "tilesize", "magnification", "orientation", "no-bouncing", "autohide "] {
            XCTAssertTrue(command.contains("com.apple.dock \(key)"), key)
        }
        let readme = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("README.md")
        XCTAssertTrue(try String(contentsOf: readme, encoding: .utf8).contains(command), "the README shows the same command")
    }
}
