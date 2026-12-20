import XCTest
@testable import OrbDock

final class DockEmergeTests: XCTestCase {
    private let panel = CGSize(width: 1500, height: 330)
    private let bottomBar = CGRect(x: 400, y: 250, width: 700, height: 74)

    func testTheCollapsedGlassSitsExactlyOnTheEdgeStrip() {
        let hint = EdgeHintGeometry.center(bar: bottomBar, panel: panel, edge: .bottom)
        XCTAssertEqual(hint, CGPoint(x: 750, y: panel.height - EdgeHintGeometry.inset))

        let collapsed = DockEmergeGeometry.collapsedRect(bar: bottomBar, panel: panel, edge: .bottom)
        // In bar coordinates, centred on the strip just below the bar.
        XCTAssertEqual(collapsed.midX + bottomBar.minX, hint.x, accuracy: 0.001)
        XCTAssertEqual(collapsed.midY + bottomBar.minY, hint.y, accuracy: 0.001)
        XCTAssertEqual(collapsed.width, EdgeHintGeometry.length)
        XCTAssertEqual(collapsed.height, DockEmergeGeometry.collapsedThickness)
        XCTAssertGreaterThan(collapsed.minY, bottomBar.height - 1, "the drop lives in the gap below the bar")
    }

    func testSideDocksCollapseIntoAnUprightStrip() {
        let sidePanel = CGSize(width: 380, height: 1000)
        let leftBar = CGRect(x: 6, y: 200, width: 74, height: 600)
        let left = DockEmergeGeometry.collapsedRect(bar: leftBar, panel: sidePanel, edge: .left)
        XCTAssertEqual(left.width, DockEmergeGeometry.collapsedThickness)
        XCTAssertEqual(left.height, EdgeHintGeometry.length)
        XCTAssertEqual(left.midX + leftBar.minX, EdgeHintGeometry.inset, accuracy: 0.001)
        XCTAssertEqual(left.midY, leftBar.height / 2, accuracy: 0.001)

        let rightBar = CGRect(x: sidePanel.width - 80, y: 200, width: 74, height: 600)
        let right = DockEmergeGeometry.collapsedRect(bar: rightBar, panel: sidePanel, edge: .right)
        XCTAssertEqual(right.midX + rightBar.minX, sidePanel.width - EdgeHintGeometry.inset, accuracy: 0.001)
    }

    func testIconsSurfaceFromTheMiddleOutward() {
        XCTAssertEqual(DockEmergeGeometry.spreadOrder(mainCenter: 350, barLength: 700), 0)
        XCTAssertEqual(DockEmergeGeometry.spreadOrder(mainCenter: 0, barLength: 700), 1)
        XCTAssertEqual(DockEmergeGeometry.spreadOrder(mainCenter: 700, barLength: 700), 1)
        XCTAssertEqual(DockEmergeGeometry.spreadOrder(mainCenter: 175, barLength: 700), 0.5, accuracy: 0.0001)
        XCTAssertEqual(DockEmergeGeometry.spreadOrder(mainCenter: -40, barLength: 700), 1, "clamped")
        XCTAssertEqual(DockEmergeGeometry.spreadOrder(mainCenter: 10, barLength: 0), 0)
    }

    func testTheBarShapeFillsItsRectAtAnySize() {
        for rect in [CGRect(x: 0, y: 0, width: 700, height: 74), CGRect(x: 10, y: 80, width: 46, height: 5)] {
            let bounds = DockBarShape().path(in: rect).boundingRect
            XCTAssertEqual(bounds.width, rect.width, accuracy: 0.5)
            XCTAssertEqual(bounds.height, rect.height, accuracy: 0.5)
        }
    }
}

final class FileArrivalTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_000_000)

    private func entry(_ name: String, addedAgo: TimeInterval) -> FileEntry {
        let date = now.addingTimeInterval(-addedAgo)
        return FileEntry(
            url: URL(fileURLWithPath: "/tmp/stack/\(name)"),
            name: name,
            addedDate: date,
            modifiedDate: date,
            isDirectory: false
        )
    }

    func testNothingArrivesOnAFoldersFirstRead() {
        let fresh = [entry("new.zip", addedAgo: 1)]
        XCTAssertNil(FileArrivalDetector.arrival(previous: nil, current: fresh, now: now))
    }

    func testAFinishedDownloadArrives() {
        let old = entry("report.pdf", addedAgo: 3600)
        let partial = entry("movie.mp4.crdownload", addedAgo: 30)
        let finished = entry("movie.mp4", addedAgo: 30)

        XCTAssertNil(
            FileArrivalDetector.arrival(previous: [old], current: [partial, old], now: now),
            "a download in progress is not an arrival yet"
        )
        XCTAssertEqual(
            FileArrivalDetector.arrival(previous: [partial, old], current: [finished, old], now: now)?.url,
            finished.url
        )
    }

    func testSafariDownloadPackagesAreIgnoredUntilRenamed() {
        let partial = entry("disk.dmg.download", addedAgo: 2)
        XCTAssertNil(FileArrivalDetector.arrival(previous: [], current: [partial], now: now))
    }

    func testOnlyTheNewestOfSeveralNewFilesIsAnimated() {
        let a = entry("a.png", addedAgo: 20)
        let b = entry("b.png", addedAgo: 5)
        XCTAssertEqual(FileArrivalDetector.arrival(previous: [], current: [a, b], now: now)?.url, b.url)
    }

    func testOldFilesSurfacingInTheListAreNotNews() {
        let surfaced = entry("2019 taxes.pdf", addedAgo: 86_400 * 400)
        XCTAssertNil(FileArrivalDetector.arrival(previous: [], current: [surfaced], now: now))
    }

    func testOnlyAJustLandedFileDropsIn() {
        let url = URL(fileURLWithPath: "/tmp/stack/new.zip")
        let arrival = FileArrival(url: url, serial: 1, date: now)
        XCTAssertTrue(arrival.isLanding(url, now: now.addingTimeInterval(0.3)))
        XCTAssertFalse(arrival.isLanding(url, now: now.addingTimeInterval(5)), "reappearing later just shows")
        XCTAssertFalse(arrival.isLanding(URL(fileURLWithPath: "/tmp/stack/other.zip"), now: now))
    }

    func testResortingIsNotAnArrival() {
        let a = entry("a.png", addedAgo: 5)
        let b = entry("b.png", addedAgo: 6)
        XCTAssertNil(FileArrivalDetector.arrival(previous: [a, b], current: [b, a], now: now))
    }
}

final class FolderDisplayModeTests: XCTestCase {
    func testStacksShowAsAStackByDefaultAndForgetTheirModesWhenRemoved() {
        let suite = "orbdock.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = OrbDockSettings(defaults: defaults)
        let path = "/Users/someone/Documents"
        settings.folderStacks = [path]
        XCTAssertEqual(settings.displayMode(forFolder: path), .stack)

        settings.folderDisplayModes[path] = FolderDisplayMode.folder.rawValue
        settings.folderSortModes[path] = FolderSortMode.name.rawValue
        XCTAssertEqual(OrbDockSettings(defaults: defaults).displayMode(forFolder: path), .folder, "persisted")

        settings.removeFolderStack(path)
        XCTAssertFalse(settings.folderStacks.contains(path))
        XCTAssertNil(settings.folderDisplayModes[path])
        XCTAssertNil(settings.folderSortModes[path])
    }
}
