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
        folders: [String] = ["/Users/me/Downloads"],
        trash: Bool = true,
        maxLength: CGFloat = 2000
    ) -> DockLayoutInput {
        DockLayoutInput(
            edge: edge,
            iconSize: iconSize,
            pinnedIDs: pinned,
            runningIDs: running,
            trayIDs: tray,
            folderIDs: folders,
            showTrash: trash,
            maxLength: maxLength
        )
    }

    func testSectionsAppearInDockOrderWithDividersBetweenThem() {
        let layout = DockLayout.make(input())

        XCTAssertEqual(layout.slots.map(\.kind), [
            .app("finder"), .app("safari"), .app("notes"),
            .app("xcode"), .app("music"),
            .trayStack,
            .folder("/Users/me/Downloads"), .trash
        ])
        XCTAssertEqual(layout.dividerOffsets.count, 3)
        XCTAssertEqual(layout.slots.map(\.section), [
            .pinned, .pinned, .pinned, .running, .running, .tray, .files, .files
        ])
    }

    func testEmptySectionsAddNoDividers() {
        let layout = DockLayout.make(input(running: [], tray: [], folders: [], trash: false))
        XCTAssertTrue(layout.dividerOffsets.isEmpty)
        XCTAssertEqual(layout.slots.count, 3)
    }

    func testLengthMatchesTheSumOfItsParts() {
        let m = DockLayoutMetrics.self
        let layout = DockLayout.make(input())
        let tileExtent = 48 + m.tileGap
        // 3 pinned + 2 running + 1 tray tile + one folder stack + trash.
        let expected = m.endPadding * 2
            + 8 * tileExtent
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
            for (a, b) in zip(layout.slots, layout.slots.dropFirst()) {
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

    func testTheRunningLightSitsMidwayBetweenArtworkAndGlassEdge() {
        for iconSize in [36, 56, 72] as [CGFloat] {
            let layout = DockLayout.make(input(iconSize: iconSize))
            let band = layout.outerBand(of: layout.slots[0])
            let toArtwork = DockLayoutMetrics.lightDistance + iconSize * ReflectionGeometry.iconInset
            let toEdge = band - DockLayoutMetrics.lightDistance
            XCTAssertEqual(toArtwork, toEdge, accuracy: 4, "\(iconSize) pt")
            XCTAssertGreaterThan(toEdge, 5)
        }
    }

    func testTheOuterBandIsTheSameOnEveryEdge() {
        let bands = DockEdge.allCases.map { edge -> CGFloat in
            let layout = DockLayout.make(input(edge: edge))
            return layout.outerBand(of: layout.slots[0])
        }
        XCTAssertEqual(Set(bands), [DockLayoutMetrics.crossPadding + DockLayoutMetrics.indicatorBand])
    }

    func testTrayCollapsesIntoOneFullSizeTile() {
        let many = DockLayout.make(input(tray: (0..<12).map { "tray\($0)" }))
        let trayTiles = many.slots.filter { $0.section == .tray }
        XCTAssertEqual(trayTiles.map(\.kind), [.trayStack])
        XCTAssertEqual(trayTiles[0].iconSize, many.iconSize)
        XCTAssertEqual(trayTiles[0].iconCenter.y, many.slots[0].iconCenter.y, accuracy: 0.001, "tray sits on the icon line")

        let few = DockLayout.make(input(tray: ["solo"]))
        XCTAssertEqual(few.length, many.length, accuracy: 0.001, "tray count never changes the Dock length")
    }

    func testNoTrayAppsMeansNoTrayTile() {
        let layout = DockLayout.make(input(tray: []))
        XCTAssertFalse(layout.slots.contains { $0.kind == .trayStack })
    }

    func testFolderStacksKeepTheirOrderBeforeTheTrash() {
        let layout = DockLayout.make(input(folders: ["/a/Downloads", "/a/Projects", "/a/Screenshots"]))
        let files = layout.slots.filter { $0.section == .files }.map(\.kind)
        XCTAssertEqual(files, [.folder("/a/Downloads"), .folder("/a/Projects"), .folder("/a/Screenshots"), .trash])
        XCTAssertEqual(DockSlotKind.folder("/a/Projects").folderPath, "/a/Projects")
    }

    func testStackKinds() {
        XCTAssertTrue(DockSlotKind.trayStack.isStack)
        XCTAssertTrue(DockSlotKind.folder("/tmp").isStack)
        XCTAssertFalse(DockSlotKind.trash.isStack)
        XCTAssertFalse(DockSlotKind.app("x").isStack)
    }

    func testADraggedTileTakesTheNearestPlace() {
        let layout = DockLayout.make(input())
        let places = layout.slots.filter { $0.section == .pinned }.map(\.iconCenter.x)
        for (index, place) in places.enumerated() {
            XCTAssertEqual(layout.nearestPlace(to: place, in: .pinned, keeping: nil), index)
            // Aimed at its middle, a place is as far as can be from changing.
            XCTAssertEqual(layout.nearestPlace(to: place - 12, in: .pinned, keeping: index), index)
            XCTAssertEqual(layout.nearestPlace(to: place + 12, in: .pinned, keeping: index), index)
        }
        XCTAssertEqual(layout.nearestPlace(to: -200, in: .pinned, keeping: 1), 0)
        XCTAssertEqual(layout.nearestPlace(to: layout.length, in: .pinned, keeping: 0), 2, "never past its section")
        XCTAssertEqual(DockLayout.make(input(pinned: [])).nearestPlace(to: 50, in: .pinned, keeping: nil), 0)
    }

    func testAHandRestingBetweenTwoPlacesKeepsTheOneItHas() {
        let layout = DockLayout.make(input())
        let places = layout.slots.filter { $0.section == .pinned }.map(\.iconCenter.x)
        let middle = (places[0] + places[1]) / 2
        let margin = DockLayoutMetrics.dragMargin
        for tremor in stride(from: -margin, through: margin, by: 0.5) {
            XCTAssertEqual(layout.nearestPlace(to: middle + tremor, in: .pinned, keeping: 0), 0)
            XCTAssertEqual(layout.nearestPlace(to: middle + tremor, in: .pinned, keeping: 1), 1)
        }
        XCTAssertEqual(layout.nearestPlace(to: middle + margin + 1, in: .pinned, keeping: 0), 1)
        XCTAssertEqual(layout.nearestPlace(to: middle - margin - 1, in: .pinned, keeping: 1), 0)
    }

    func testTheDividerMovesOverAsATileCrossesIt() {
        // "notes" carried from the end of the pinned apps to the start of the running ones.
        let before = DockLayout.make(input())
        let after = DockLayout.make(input(pinned: ["finder", "safari"], running: ["notes", "xcode", "music"]))
        XCTAssertEqual(before.pinnedDivider, before.dividerOffsets[0], accuracy: 0.001)
        XCTAssertEqual(before.length, after.length, accuracy: 0.001)
        // Stepping over it leaves the tile well inside the other side, not on the line again.
        XCTAssertGreaterThan(before.pinnedDivider - after.pinnedDivider, 40)
    }

    func testStacksOnlyTradePlacesWithStacks() {
        let layout = DockLayout.make(input(folders: ["/a", "/b", "/c"]))
        let places = layout.slots.filter { $0.kind.folderPath != nil }.map(\.iconCenter.x)
        XCTAssertEqual(layout.nearestPlace(to: 0, in: .files, keeping: nil), 0)
        XCTAssertEqual(layout.nearestPlace(to: places[1], in: .files, keeping: 0), 1)
        XCTAssertEqual(layout.nearestPlace(to: layout.length, in: .files, keeping: 0), 2, "never past the Trash")
    }

    func testOnlyTheMiddleOfATileCountsAsHoldingSomethingOverIt() {
        let layout = DockLayout.make(input())
        let slot = layout.slot(for: .folder("/Users/me/Downloads"))!
        XCTAssertTrue(layout.isOverMiddle(of: slot, mainOffset: slot.iconCenter.x + 8))
        XCTAssertFalse(layout.isOverMiddle(of: slot, mainOffset: slot.frame.minX + 2))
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
        let layout = DockLayout.make(input(pinned: [], running: [], tray: [], folders: [], trash: false))
        XCTAssertEqual(layout.length, DockLayoutMetrics.minimumLength)
        XCTAssertTrue(layout.slots.isEmpty)
    }
}
