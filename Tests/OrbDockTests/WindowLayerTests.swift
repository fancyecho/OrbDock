import CoreGraphics
import XCTest
@testable import OrbDock

final class WindowCatalogTests: XCTestCase {
    private func ax(
        _ index: Int,
        id: CGWindowID? = nil,
        title: String = "",
        minimized: Bool = false,
        main: Bool = false,
        frame: CGRect? = CGRect(x: 0, y: 0, width: 800, height: 500)
    ) -> AXWindowSnapshot {
        AXWindowSnapshot(index: index, windowID: id, title: title, isMinimized: minimized, isMain: main, frame: frame)
    }

    private func sc(
        _ id: CGWindowID,
        title: String? = "Doc",
        onScreen: Bool = true,
        frame: CGRect = CGRect(x: 0, y: 0, width: 800, height: 500)
    ) -> CaptureWindowSnapshot {
        CaptureWindowSnapshot(windowID: id, title: title, isOnScreen: onScreen, frame: frame)
    }

    func testMainWindowLeadsThenOtherWindowsThenMinimized() {
        let cards = WindowCatalog.merge(
            ax: [
                ax(0, id: 1, title: "A"),
                ax(1, id: 2, title: "B", minimized: true),
                ax(2, id: 3, title: "C", main: true)
            ],
            isAccessibilityAvailable: true,
            capture: [],
            appName: "App"
        )
        XCTAssertEqual(cards.map(\.title), ["C", "A", "B"])
        XCTAssertEqual(cards.map(\.location), [.current, .current, .minimized])
        XCTAssertEqual(cards.map(\.axIndex), [2, 0, 1])
    }

    func testCaptureWindowsMatchByIDAndOtherSpacesAreAppended() {
        let cards = WindowCatalog.merge(
            ax: [ax(0, id: 10, title: "Here")],
            isAccessibilityAvailable: true,
            capture: [sc(10, title: "Here"), sc(11, title: "Elsewhere", onScreen: false)],
            appName: "App"
        )
        XCTAssertEqual(cards.count, 2)
        XCTAssertEqual(cards[0].windowID, 10)
        XCTAssertEqual(cards[0].location, .current)
        XCTAssertEqual(cards[1].title, "Elsewhere")
        XCTAssertEqual(cards[1].location, .otherSpace)
        XCTAssertNil(cards[1].axIndex)
    }

    func testFallsBackToFrameMatchingWithoutWindowIDs() {
        let frame = CGRect(x: 100, y: 80, width: 640, height: 400)
        let cards = WindowCatalog.merge(
            ax: [ax(0, title: "Notes", frame: frame)],
            isAccessibilityAvailable: true,
            capture: [sc(42, title: "Notes", frame: frame.offsetBy(dx: 1, dy: 1))],
            appName: "App"
        )
        XCTAssertEqual(cards.count, 1)
        XCTAssertEqual(cards[0].windowID, 42)
    }

    func testOnScreenWindowsUnknownToAccessibilityAreTreatedAsPanels() {
        let cards = WindowCatalog.merge(
            ax: [ax(0, id: 1, title: "Main")],
            isAccessibilityAvailable: true,
            capture: [sc(1, title: "Main"), sc(2, title: "Inspector")],
            appName: "App"
        )
        XCTAssertEqual(cards.map(\.title), ["Main"])
    }

    func testWithoutAccessibilityCaptureWindowsStillAppear() {
        let cards = WindowCatalog.merge(
            ax: [],
            isAccessibilityAvailable: false,
            capture: [sc(1, title: "Visible"), sc(2, title: "Away", onScreen: false), sc(3, title: nil)],
            appName: "App"
        )
        XCTAssertEqual(cards.map(\.title), ["Visible", "Away"])
        XCTAssertEqual(cards.map(\.location), [.current, .otherSpace])
    }

    func testTinyAndUntitledCaptureWindowsAreIgnored() {
        let cards = WindowCatalog.merge(
            ax: [],
            isAccessibilityAvailable: false,
            capture: [sc(1, title: "Tooltip", frame: CGRect(x: 0, y: 0, width: 60, height: 20)), sc(2, title: "")],
            appName: "App"
        )
        XCTAssertTrue(cards.isEmpty)
    }

    func testUntitledWindowsFallBackToTheAppName() {
        let cards = WindowCatalog.merge(ax: [ax(0, id: 5)], isAccessibilityAvailable: true, capture: [], appName: "Finder")
        XCTAssertEqual(cards.first?.title, "Finder")
    }

    func testCardIDsAreUniqueAndCapped() {
        let many = (0..<15).map { ax($0, id: CGWindowID($0 + 1), title: "W\($0)") }
        let cards = WindowCatalog.merge(ax: many, isAccessibilityAvailable: true, capture: [], appName: "App")
        XCTAssertEqual(cards.count, WindowCatalog.maxCards)
        XCTAssertEqual(Set(cards.map(\.id)).count, cards.count)
    }

    func testAspectRatio() {
        XCTAssertEqual(WindowCatalog.aspectRatio(of: CGRect(x: 0, y: 0, width: 1600, height: 1000)), 1.6, accuracy: 0.0001)
        XCTAssertEqual(WindowCatalog.aspectRatio(of: nil), WindowCatalog.defaultAspectRatio)
    }
}

final class WindowStripLayoutTests: XCTestCase {
    func testRowPlacesCardsLeftToRightWithTitlesBelow() {
        let layout = WindowStripLayout.make(aspectRatios: [1.6, 1.0, 0.5], vertical: false, maxLength: 2000)
        XCTAssertEqual(layout.cards.count, 3)
        for (a, b) in zip(layout.cards, layout.cards.dropFirst()) {
            XCTAssertLessThan(a.frame.maxX, b.frame.minX)
            XCTAssertEqual(a.thumbnailFrame.height, b.thumbnailFrame.height, accuracy: 0.001)
        }
        for card in layout.cards {
            XCTAssertEqual(card.titleFrame.minY, card.thumbnailFrame.maxY, accuracy: 0.001)
            XCTAssertTrue(CGRect(origin: .zero, size: layout.size).contains(card.frame))
        }
        // Very tall windows are clamped so cards stay readable.
        XCTAssertGreaterThanOrEqual(layout.cards[2].thumbnailFrame.width, WindowStripLayout.rowThumbnailHeight * 0.7 - 0.001)
    }

    func testRowShrinksToFitTheScreen() {
        let layout = WindowStripLayout.make(aspectRatios: Array(repeating: 1.8, count: 10), vertical: false, maxLength: 1200)
        XCTAssertLessThanOrEqual(layout.size.width, 1200.5)
        XCTAssertLessThan(layout.cards[0].thumbnailFrame.height, WindowStripLayout.rowThumbnailHeight)
    }

    func testSingleNarrowCardKeepsAMinimumStripWidthAndIsCentered() {
        let layout = WindowStripLayout.make(aspectRatios: [0.6], vertical: false, maxLength: 2000)
        XCTAssertEqual(layout.size.width, WindowStripLayout.minimumWidth, accuracy: 0.001)
        XCTAssertEqual(layout.cards[0].frame.midX, layout.size.width / 2, accuracy: 0.001)
    }

    func testColumnStacksCardsTopToBottom() {
        let layout = WindowStripLayout.make(aspectRatios: [1.6, 1.6, 1.0], vertical: true, maxLength: 2000)
        for (a, b) in zip(layout.cards, layout.cards.dropFirst()) {
            XCTAssertLessThan(a.frame.maxY, b.frame.minY)
        }
        XCTAssertTrue(layout.isVertical)
        XCTAssertEqual(layout.cards[0].thumbnailFrame.width, WindowStripLayout.columnThumbnailWidth, accuracy: 0.001)
    }

    func testColumnShrinksToFitTheScreen() {
        let layout = WindowStripLayout.make(aspectRatios: Array(repeating: 1.2, count: 8), vertical: true, maxLength: 700)
        XCTAssertLessThanOrEqual(layout.size.height, 700.5)
        XCTAssertLessThan(layout.cards.count, 8, "cards that cannot fit legibly are left out")
        XCTAssertGreaterThan(layout.cards.count, 3)
    }

    func testHitTestingFindsCardsAndCloseButtons() {
        let layout = WindowStripLayout.make(aspectRatios: [1.6, 1.6], vertical: false, maxLength: 2000)
        let second = layout.cards[1]
        XCTAssertEqual(layout.cardIndex(at: CGPoint(x: second.frame.midX, y: second.frame.midY)), 1)
        XCTAssertNil(layout.cardIndex(at: CGPoint(x: -20, y: -20)))
        let close = CGPoint(x: second.closeButtonFrame.midX, y: second.closeButtonFrame.midY)
        XCTAssertTrue(layout.isCloseButton(at: close, card: 1))
        XCTAssertFalse(layout.isCloseButton(at: CGPoint(x: second.frame.midX, y: second.frame.midY), card: 1))
        XCTAssertFalse(layout.isCloseButton(at: close, card: 7))
    }
}

final class DockBadgeTests: XCTestCase {
    func testBadgesMatchByPathThenByName() {
        let badges = DockBadgeService.Badges(
            byPath: ["/Applications/Mail.app": "3"],
            byName: ["微信": "12"]
        )
        XCTAssertEqual(DockBadgeService.badge(for: URL(fileURLWithPath: "/Applications/Mail.app"), name: "Mail", in: badges), "3")
        XCTAssertEqual(DockBadgeService.badge(for: URL(fileURLWithPath: "/Applications/WeChat.app"), name: "微信", in: badges), "12")
        XCTAssertNil(DockBadgeService.badge(for: URL(fileURLWithPath: "/Applications/Notes.app"), name: "Notes", in: badges))
    }

    func testBadgeTextStaysCompact() {
        XCTAssertEqual(DockBadgeService.displayText("7"), "7")
        XCTAssertEqual(DockBadgeService.displayText("1234"), "99+")
        XCTAssertEqual(DockBadgeService.displayText(" • "), "•")
        XCTAssertEqual(DockBadgeService.displayText("Beta 2"), "Bet…")
    }
}
