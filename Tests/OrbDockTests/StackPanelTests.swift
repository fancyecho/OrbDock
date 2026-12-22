import XCTest
@testable import OrbDock

final class StackPanelTests: XCTestCase {
    private let zeroWidthSpace = "\u{200B}"

    func testCameraFileNamesBreakAfterSeparatorsNotMidToken() {
        XCTAssertEqual(FileLabel.wrappable("IMG_2865.PNG"), "IMG_\u{200B}2865.PNG")
        XCTAssertEqual(FileLabel.wrappable("lexicon-progress.json"), "lexicon-\u{200B}progress.json")
        XCTAssertEqual(FileLabel.wrappable("com.apple.dock.plist"), "com.\u{200B}apple.\u{200B}dock.plist")
    }

    func testTheExtensionStaysAttachedToTheName() {
        XCTAssertEqual(FileLabel.wrappable("408 大题十八年.md"), "408 大题十八年.md")
    }

    func testWrappingLeavesTheVisibleTextUnchanged() {
        let name = "香草纪元：食旅纪行 R_v1.2-final.zip"
        XCTAssertEqual(FileLabel.wrappable(name).replacingOccurrences(of: zeroWidthSpace, with: ""), name)
    }

    func testLeadingAndTrailingSeparatorsGetNoBreak() {
        XCTAssertEqual(FileLabel.wrappable(".gitignore"), ".gitignore")
        XCTAssertEqual(FileLabel.wrappable("draft-"), "draft-")
        XCTAssertEqual(FileLabel.wrappable("README"), "README")
        XCTAssertEqual(FileLabel.wrappable(""), "")
    }

    func testPanelsScrollOnlyPastThreeFullRows() {
        XCTAssertEqual(StackPanelRows.count(items: 0, columns: 4), 1)
        XCTAssertEqual(StackPanelRows.count(items: 8, columns: 4), 2)
        XCTAssertEqual(StackPanelRows.count(items: 9, columns: 4), 3)
        XCTAssertFalse(StackPanelRows.overflows(items: 12, columns: 4))
        XCTAssertTrue(StackPanelRows.overflows(items: 13, columns: 4))
    }

    func testFolderPanelSizeStopsGrowingOncePeeking() {
        let threeRows = FolderStackView.preferredSize(entryCount: 12)
        let manyRows = FolderStackView.preferredSize(entryCount: 200)
        XCTAssertGreaterThan(manyRows.height, threeRows.height)
        XCTAssertEqual(manyRows, FolderStackView.preferredSize(entryCount: 40))
        XCTAssertEqual(manyRows.width, threeRows.width)
    }

    func testAPanelKeepsItsGapFromTheDockAsItsRowsComeAndGo() {
        let margin = DockPopoverController.shadowMargin
        let visible = CGRect(x: 0, y: 0, width: 1470, height: 920)
        func glass(_ entries: Int, _ anchor: CGRect, _ edge: DockEdge) -> CGRect {
            DockPopoverPlacement.windowFrame(
                size: FolderStackView.preferredSize(entryCount: entries), anchor: anchor, edge: edge, visible: visible, margin: margin
            ).insetBy(dx: margin, dy: margin)
        }
        for entries in [1, 4, 5, 12, 40] {
            let bottomTile = CGRect(x: 700, y: 6, width: 64, height: 80)
            XCTAssertEqual(glass(entries, bottomTile, .bottom).minY - bottomTile.maxY, DockPopoverPlacement.gap, "\(entries)")
            let leftTile = CGRect(x: 6, y: 440, width: 80, height: 64)
            XCTAssertEqual(glass(entries, leftTile, .left).minX - leftTile.maxX, DockPopoverPlacement.gap)
            let rightTile = CGRect(x: 1384, y: 440, width: 80, height: 64)
            XCTAssertEqual(rightTile.minX - glass(entries, rightTile, .right).maxX, DockPopoverPlacement.gap)
        }
    }

    func testAPanelStaysOnScreenBesideATileInTheCorner() {
        let margin = DockPopoverController.shadowMargin
        let visible = CGRect(x: 0, y: 0, width: 1470, height: 920)
        let glass = DockPopoverPlacement.windowFrame(
            size: CGSize(width: 408, height: 400), anchor: CGRect(x: 1400, y: 6, width: 64, height: 80),
            edge: .bottom, visible: visible, margin: margin
        ).insetBy(dx: margin, dy: margin)
        XCTAssertEqual(glass.maxX, visible.maxX - DockPopoverPlacement.screenInset)
    }
}
