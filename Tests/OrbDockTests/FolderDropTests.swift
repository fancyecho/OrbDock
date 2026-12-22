import AppKit
import XCTest
@testable import OrbDock

final class FolderDropTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("OrbDockTests-\(UUID().uuidString)")
        for name in ["from", "stack"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(name), withIntermediateDirectories: true)
        }
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    private var stack: URL { root.appendingPathComponent("stack") }

    private func file(_ path: String, _ text: String = "x") throws -> URL {
        let url = root.appendingPathComponent(path)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func names(in folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
    }

    // MARK: Deciding

    func testFilesMoveWithinAVolumeAndCopyAcrossVolumes() {
        let finder: NSDragOperation = [.copy, .link, .generic, .move]
        XCTAssertEqual(FolderDrop.action(allowed: finder, isSameVolume: true), .move)
        XCTAssertEqual(FolderDrop.action(allowed: finder, isSameVolume: false), .copy)
    }

    func testHeldKeysAndWhatTheSourceAllowsWin() {
        XCTAssertEqual(FolderDrop.action(allowed: .copy, isSameVolume: true), .copy, "⌥ held, or an app that only lends its files")
        XCTAssertEqual(FolderDrop.action(allowed: .generic, isSameVolume: false), .move, "⌘ held")
        XCTAssertNil(FolderDrop.action(allowed: .link, isSameVolume: true))
        XCTAssertNil(FolderDrop.action(allowed: [], isSameVolume: true))
    }

    func testAFolderNeverTakesInItselfItsParentsOrWhatItAlreadyHolds() throws {
        let inside = try file("stack/already.txt")
        let outside = try file("from/new.txt")
        XCTAssertEqual(FolderDrop.accepted([inside, outside, stack, root], into: stack), [outside])
    }

    func testAStackReachedThroughAnAliasIsStillTheSameFolder() throws {
        let alias = root.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: stack)
        XCTAssertEqual(FolderDrop.accepted([try file("stack/already.txt")], into: alias), [])
    }

    // MARK: Moving & Copying

    func testMovingTakesTheFileAndCopyingLeavesIt() throws {
        let moved = try file("from/a.txt"), copied = try file("from/b.txt")
        XCTAssertTrue(FolderDrop.perform(.move, [moved], into: stack).isEmpty)
        XCTAssertTrue(FolderDrop.perform(.copy, [copied], into: stack).isEmpty)
        XCTAssertEqual(try names(in: stack), ["a.txt", "b.txt"])
        XCTAssertEqual(try names(in: root.appendingPathComponent("from")), ["b.txt"])
    }

    func testNothingInTheFolderIsEverOverwritten() throws {
        _ = try file("stack/报告.pdf", "old")
        _ = try file("stack/报告 2.pdf", "older")
        XCTAssertTrue(FolderDrop.perform(.move, [try file("from/报告.pdf", "new")], into: stack).isEmpty)
        XCTAssertEqual(try names(in: stack), ["报告 2.pdf", "报告 3.pdf", "报告.pdf"])
        XCTAssertEqual(try String(contentsOf: stack.appendingPathComponent("报告.pdf"), encoding: .utf8), "old")
        XCTAssertEqual(try String(contentsOf: stack.appendingPathComponent("报告 3.pdf"), encoding: .utf8), "new")
    }

    func testAFileThatCannotMoveIsReportedAndTheRestStillGo() throws {
        let missing = root.appendingPathComponent("from/gone.txt")
        let failures = FolderDrop.perform(.move, [missing, try file("from/ok.txt")], into: stack)
        XCTAssertEqual(failures.map(\.url), [missing])
        XCTAssertEqual(try names(in: stack), ["ok.txt"])
    }

    func testFreeNamesKeepTheExtension() {
        XCTAssertEqual(FolderDrop.freeName(for: "a.txt") { _ in false }, "a.txt")
        XCTAssertEqual(FolderDrop.freeName(for: "照片") { $0 == "照片" }, "照片 2")
    }

    // MARK: Reordering Stacks

    func testReorderingLeavesStacksOnUnmountedDisksInPlace() {
        let stacks = ["/a", "/Volumes/USB/x", "/b", "/c"], visible = ["/a", "/b", "/c"]
        XCTAssertEqual(
            OrbDockSettings.reordered(stacks, moving: "/a", toVisibleIndex: 2, among: visible),
            ["/b", "/Volumes/USB/x", "/c", "/a"]
        )
        XCTAssertEqual(OrbDockSettings.reordered(stacks, moving: "/c", toVisibleIndex: 0, among: visible), ["/c", "/Volumes/USB/x", "/a", "/b"])
        XCTAssertEqual(OrbDockSettings.reordered(stacks, moving: "/nope", toVisibleIndex: 0, among: visible), stacks)
    }
}
