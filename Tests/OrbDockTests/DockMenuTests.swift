import AppKit
import XCTest
@testable import OrbDock

final class DockMenuTests: XCTestCase {
    private func width(_ title: String) -> CGFloat {
        (title as NSString).size(withAttributes: [.font: NSFont.menuFont(ofSize: 0)]).width
    }

    private func window(_ title: String, minimized: Bool = false, main: Bool = false) -> AppWindowInfo {
        AppWindowInfo(
            element: AXUIElementCreateSystemWide(), windowID: nil, title: title,
            isMinimized: minimized, isMain: main, frame: nil
        )
    }

    private func menu(_ windows: [AppWindowInfo]?) -> NSMenu {
        let menu = NSMenu()
        DockMenus.addWindows(windows, of: "Safari", to: menu, onChoose: { _ in }, onRequestAccess: {})
        return menu
    }

    func testShortNamesAreLeftAlone() {
        XCTAssertEqual(DockMenus.fitted("下载"), "下载")
        XCTAssertEqual(DockMenus.fitted("README.md", suffix: "（已最小化）"), "README.md（已最小化）")
    }

    func testLongNamesLoseTheirMiddle() {
        let title = "如何在 macOS 上写一个优雅的 Dock 替代品：从窗口层级到液态玻璃的完整指南 - 第 2 部分"
        let fitted = DockMenus.fitted(title)
        XCTAssertLessThanOrEqual(width(fitted), DockMenus.maxTitleWidth)
        XCTAssertGreaterThan(width(fitted), DockMenus.maxTitleWidth - 30, "no shorter than it has to be")
        XCTAssertTrue(fitted.hasPrefix("如何在 macOS"))
        XCTAssertTrue(fitted.hasSuffix("2 部分"), "the end tells two parts apart")
        XCTAssertEqual(fitted.filter { $0 == "…" }.count, 1)
    }

    func testAMinimizedWindowStillSaysSo() {
        let fitted = DockMenus.fitted(String(repeating: "很长的标题", count: 20), suffix: "（已最小化）")
        XCTAssertLessThanOrEqual(width(fitted), DockMenus.maxTitleWidth)
        XCTAssertTrue(fitted.hasSuffix("（已最小化）"))
    }

    func testATitleStaysOnOneLine() {
        XCTAssertEqual(DockMenus.fitted("第一行\n第二行\t尾"), "第一行 第二行 尾")
    }

    func testEmojiAreNeverSplit() {
        let fitted = DockMenus.fitted(String(repeating: "👨‍👩‍👧‍👦", count: 60))
        XCTAssertTrue(fitted.allSatisfy { $0 == "👨‍👩‍👧‍👦" || $0 == "…" })
    }

    /// The rows of the menu's "窗口" submenu.
    private func rows(_ windows: [AppWindowInfo]?) -> [NSMenuItem] {
        menu(windows).items.first?.submenu?.items ?? []
    }

    func testWindowsAreListedWithTheMainOneMarked() {
        let rows = rows([window("甲", main: true), window("乙", minimized: true), window("")])
        XCTAssertEqual(rows.map(\.title), ["甲", "乙（已最小化）", "未命名窗口"])
        XCTAssertEqual(rows.map(\.state), [.on, .off, .off])
        XCTAssertNil(rows[0].toolTip)
    }

    func testACutTitleCanBeReadInFull() {
        let title = String(repeating: "很长的标题", count: 20)
        XCTAssertEqual(rows([window(title), window("")])[0].toolTip, title)
    }

    func testAnAppsNameIsLeftOffItsWindows() {
        XCTAssertEqual(rows([window("起始页 — Safari"), window("")])[0].title, "起始页")
        XCTAssertEqual(DockMenus.withoutAppName("收件箱 - google chrome", appName: "Google Chrome"), "收件箱")
        XCTAssertEqual(DockMenus.withoutAppName("Safari", appName: "Safari"), "Safari")
        XCTAssertEqual(DockMenus.withoutAppName(" - Safari", appName: "Safari"), " - Safari")
        XCTAssertEqual(DockMenus.withoutAppName("如何使用 Safari", appName: "Safari"), "如何使用 Safari")
    }

    func testOneWindowNeedsNoList() {
        XCTAssertTrue(menu([]).items.isEmpty)
        XCTAssertTrue(menu([window("甲", main: true)]).items.isEmpty)
    }

    func testTheMenuIsAsWideWhateverItsWindowsAreCalled() {
        let short = menu([window("甲"), window("乙")])
        let long = menu([window(String(repeating: "Ww", count: 200), main: true), window("乙")])
        XCTAssertEqual(long.items.map(\.title), ["窗口"])
        XCTAssertEqual(long.size.width, short.size.width)
        XCTAssertEqual(menu(nil).size.width, short.size.width, "nor whether OrbDock may see them")
        XCTAssertEqual(rows(nil).map(\.title), ["授权以列出窗口…"])
        // The room a menu keeps beside its titles: margins, a check mark, a submenu's arrow.
        let margins: CGFloat = 80
        XCTAssertLessThan(long.items[0].submenu?.size.width ?? .infinity, DockMenus.maxTitleWidth + margins)
    }
}
