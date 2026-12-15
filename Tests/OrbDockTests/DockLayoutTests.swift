import CoreGraphics
import XCTest
@testable import OrbDock

final class DockLayoutTests: XCTestCase {
    private func input(
        edge: DockEdge = .bottom,
        iconSize: CGFloat = 48,
        pinned: [String] = ["finder", "safari", "notes"],
        running: [String] = ["xcode", "music"],
        tray: [String] = ["t1", "t2", "t3"],
        downloads: Bool = true,
        trash: Bool = true,
        maxLength: CGFloat = 2000
    ) -> DockLayoutInput {
        DockLayoutInput(
            edge: edge,
            iconSize: iconSize,
            pinnedIDs: pinned,
            runningIDs: running,
            trayIDs: tray,
            showDownloads: downloads,
            showTrash: trash,
            maxLength: maxLength
        )
    }

    func testSectionsAppearInDockOrderWithDividersBetweenThem() {
        let layout = DockLayout.make(input())

        XCTAssertEqual(layout.slots.map(\.kind), [
            .app("finder"), .app("safari"), .app("notes"),
            .app("xcode"), .app("music"),
            .tray("t1"), .tray("t2"), .tray("t3"),
            .downloads, .trash
        ])
        XCTAssertEqual(layout.dividerOffsets.count, 3)
        XCTAssertEqual(layout.slots.map(\.section), [
            .pinned, .pinned, .pinned, .running, .running, .tray, .tray, .tray, .files, .files
        ])
    }

    func testEmptySectionsAddNoDividers() {
        let layout = DockLayout.make(input(running: [], tray: [], downloads: false, trash: false))
        XCTAssertTrue(layout.dividerOffsets.isEmpty)
        XCTAssertEqual(layout.slots.count, 3)
    }

    func testLengthMatchesTheSumOfItsParts() {
        let m = DockLayoutMetrics.self
        let layout = DockLayout.make(input())
        let tileExtent = 48 + m.tileGap
        let trayIcon = (48 * m.trayIconRatio).rounded()
        let trayColumns: CGFloat = 2 // three items in two lanes
        let expected = m.endPadding * 2
            + 7 * tileExtent
            + trayColumns * (trayIcon + m.trayCellGap)
            + 3 * m.dividerExtent
        XCTAssertEqual(layout.length, expected, accuracy: 0.001)
        XCTAssertEqual(layout.thickness, m.thickness(forIconSize: 48))
    }

    func testIconsShrinkToFitTheScreenLikeTheNativeDock() {
        let many = (0..<30).map { "app\($0)" }
        let layout = DockLayout.make(input(pinned: many, maxLength: 1200))
        XCTAssertLessThan(layout.iconSize, 48)
        XCTAssertGreaterThanOrEqual(layout.iconSize, DockLayoutMetrics.minimumIconSize)
        XCTAssertLessThanOrEqual(layout.length, 1200)
    }

    func testIconSizeNeverDropsBelowTheMinimum() {
        let many = (0..<400).map { "app\($0)" }
        let layout = DockLayout.make(input(pinned: many, maxLength: 600))
        XCTAssertEqual(layout.iconSize, DockLayoutMetrics.minimumIconSize)
    }

    func testAppTilesDoNotOverlapAndStayInsideTheBar() {
        for edge in DockEdge.allCases {
            let layout = DockLayout.make(input(edge: edge))
            let bounds = CGRect(origin: .zero, size: layout.size)
            for slot in layout.slots {
                XCTAssertTrue(bounds.insetBy(dx: -0.01, dy: -0.01).contains(slot.frame), "\(edge) \(slot.kind)")
            }
            let appSlots = layout.slots.filter { $0.section != .tray }
            for (a, b) in zip(appSlots, appSlots.dropFirst()) {
                XCTAssertFalse(a.frame.insetBy(dx: 0.01, dy: 0.01).intersects(b.frame), "\(edge) overlap")
            }
        }
    }

    func testHitTestingReturnsTheSlotUnderAnIconCenter() {
        let layout = DockLayout.make(input())
        for slot in layout.slots {
            XCTAssertEqual(layout.slot(at: slot.iconCenter)?.kind, slot.kind)
        }
        XCTAssertNil(layout.slot(at: CGPoint(x: -5, y: -5)))
    }

    func testRunningLightBandFacesTheScreenEdge() {
        let m = DockLayoutMetrics.self
        let bottom = DockLayout.make(input(edge: .bottom))
        let first = bottom.slots[0]
        // Icon sits toward the interior (top); the band below it faces the bottom edge.
        XCTAssertEqual(first.iconCenter.y, m.crossPadding + 24, accuracy: 0.001)

        let left = DockLayout.make(input(edge: .left))
        XCTAssertEqual(left.slots[0].iconCenter.x, left.thickness - m.crossPadding - 24, accuracy: 0.001)

        let right = DockLayout.make(input(edge: .right))
        XCTAssertEqual(right.slots[0].iconCenter.x, m.crossPadding + 24, accuracy: 0.001)
    }

    func testTrayPacksIntoTwoLanes() {
        let layout = DockLayout.make(input(tray: ["a", "b", "c", "d", "e"]))
        let tray = layout.slots.filter { $0.section == .tray }
        XCTAssertEqual(tray.count, 5)
        XCTAssertEqual(Set(tray.map { $0.iconCenter.y }).count, 2, "two lanes across the bar")
        XCTAssertEqual(Set(tray.map { $0.iconCenter.x }).count, 3, "five items need three columns")
        XCTAssertEqual(tray[0].iconCenter.x, tray[1].iconCenter.x, "items fill a column before moving on")
    }

    func testSingleTrayItemSitsOnTheIconLine() {
        let layout = DockLayout.make(input(tray: ["solo"]))
        let tray = layout.slots.first { $0.section == .tray }!
        XCTAssertEqual(tray.iconCenter.y, layout.slots[0].iconCenter.y, accuracy: 0.001)
    }

    func testPinnedInsertionIndex() {
        let layout = DockLayout.make(input())
        let pinned = layout.slots.filter { $0.section == .pinned }
        XCTAssertEqual(layout.pinnedInsertionIndex(forMainOffset: 0, excluding: nil), 0)
        XCTAssertEqual(layout.pinnedInsertionIndex(forMainOffset: pinned[1].iconCenter.x + 1, excluding: nil), 2)
        XCTAssertEqual(layout.pinnedInsertionIndex(forMainOffset: layout.length, excluding: nil), 3)
        // Dragging "finder" past "safari" lands it after safari.
        XCTAssertEqual(layout.pinnedInsertionIndex(forMainOffset: pinned[1].iconCenter.x + 1, excluding: "finder"), 1)
    }

    func testPinnedSectionEndMarksTheFirstDivider() {
        let layout = DockLayout.make(input())
        XCTAssertEqual(layout.pinnedSectionEnd + DockLayoutMetrics.dividerExtent / 2, layout.dividerOffsets[0], accuracy: 0.001)
    }

    func testInteriorDistance() {
        let bottom = DockLayout.make(input(edge: .bottom))
        XCTAssertEqual(bottom.interiorDistance(of: CGPoint(x: 10, y: -30)), 30)
        XCTAssertEqual(bottom.interiorDistance(of: CGPoint(x: 10, y: 10)), 0)

        let left = DockLayout.make(input(edge: .left))
        XCTAssertEqual(left.interiorDistance(of: CGPoint(x: left.thickness + 12, y: 10)), 12)

        let right = DockLayout.make(input(edge: .right))
        XCTAssertEqual(right.interiorDistance(of: CGPoint(x: -20, y: 10)), 20)
    }

    func testEmptyDockKeepsAMinimumLength() {
        let layout = DockLayout.make(input(pinned: [], running: [], tray: [], downloads: false, trash: false))
        XCTAssertEqual(layout.length, DockLayoutMetrics.minimumLength)
        XCTAssertTrue(layout.slots.isEmpty)
    }
}
