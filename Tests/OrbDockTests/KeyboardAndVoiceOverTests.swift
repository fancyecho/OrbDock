import AppKit
import Carbon
import XCTest
@testable import OrbDock

final class DockKeyCommandTests: XCTestCase {
    private func command(_ keyCode: Int, _ characters: String = "", _ modifiers: NSEvent.ModifierFlags = []) -> DockKeyCommand? {
        DockKeyCommand(keyCode: keyCode, characters: characters, modifiers: modifiers)
    }

    func testArrowsMoveAlongTheDockOnEveryEdge() {
        XCTAssertEqual(command(kVK_LeftArrow), .previous)
        XCTAssertEqual(command(kVK_UpArrow), .previous)
        XCTAssertEqual(command(kVK_RightArrow), .next)
        XCTAssertEqual(command(kVK_DownArrow), .next)
        XCTAssertEqual(command(kVK_Tab, "\t"), .next)
        XCTAssertEqual(command(kVK_Tab, "\t", .shift), .previous)
    }

    func testReturnOpensAndEscapeLeaves() {
        XCTAssertEqual(command(kVK_Return, "\r"), .open)
        XCTAssertEqual(command(kVK_Return, "\r", .option), .open, "⌥ and ⌘ act as they do for a click")
        XCTAssertEqual(command(kVK_Escape), .dismiss)
    }

    func testLettersTypeANameButShortcutsDoNot() {
        XCTAssertEqual(command(kVK_ANSI_S, "s"), .type("s"))
        XCTAssertNil(command(kVK_ANSI_C, "c", .command))
        XCTAssertNil(command(kVK_ANSI_Slash, "/"))
        XCTAssertNil(command(kVK_F5, "\u{F708}"))
    }
}

final class DockTypeSelectTests: XCTestCase {
    private let entries = [["访达", "Finder"], ["Safari 浏览器", "Safari"], ["备忘录", "Notes"], ["Visual Studio Code"], ["废纸篓"]]

    func testNamesPinyinInitialsAndFileNamesAllFindATile() {
        for (query, index) in [("fang", 0), ("find", 0), ("saf", 1), ("beiwang", 2), ("bwl", 2), ("NOTE", 2), ("vsc", 3), ("fei", 4), ("备", 2)] {
            XCTAssertEqual(DockTypeSelect.match(query, in: entries), index, query)
        }
    }

    func testALaterWordMatchesOnlyWhenNoNameStartsThatWay() {
        XCTAssertEqual(DockTypeSelect.match("code", in: entries), 3)
        XCTAssertEqual(DockTypeSelect.match("code", in: entries + [["Codex"]]), 5)
    }

    func testNothingMatchesNothing() {
        XCTAssertNil(DockTypeSelect.match("zzz", in: entries))
        XCTAssertNil(DockTypeSelect.match("", in: entries))
        XCTAssertNil(DockTypeSelect.match("a", in: []))
    }

    func testAPauseStartsANewName() {
        var typing = DockTypeSelect()
        XCTAssertEqual(typing.append("s", at: 10), "s")
        XCTAssertEqual(typing.append("a", at: 10.4), "sa")
        XCTAssertEqual(typing.append("n", at: 12), "n")
    }
}

final class DockTileDescriptionTests: XCTestCase {
    private func item(running: Bool = true, active: Bool = false, hidden: Bool = false) -> DockItem {
        DockItem(id: "x", bundleID: nil, name: "邮件", appURL: URL(fileURLWithPath: "/x.app"), isPinned: true, isRunning: running,
                 isActive: active, isHidden: hidden, isBackgroundOnly: false, pid: nil, icon: NSImage())
    }

    func testEveryStateTheLightShowsIsSpoken() {
        func value(_ item: DockItem, badge: String? = nil, launching: Bool = false, attention: Bool = false) -> String {
            DockTileDescription.value(for: item, badge: badge, isLaunching: launching, isRequestingAttention: attention)
        }
        XCTAssertEqual(value(item(running: false)), "未打开")
        XCTAssertEqual(value(item(running: false), launching: true), "正在启动")
        XCTAssertEqual(value(item()), "运行中")
        XCTAssertEqual(value(item(active: true)), "正在使用")
        XCTAssertEqual(value(item(hidden: true)), "已隐藏")
        XCTAssertEqual(value(item(), badge: "12", attention: true), "运行中，请求注意，角标 12")
    }
}
