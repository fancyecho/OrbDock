import XCTest
@testable import OrbDock

/// Quitting with something open, and one OrbDock making way for the next.
final class QuittingTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        NSApplication.shared.letQuitWithSheetsOpen()
    }

    private func sheet(on window: NSWindow, letsQuitWithin timeout: TimeInterval = 3) -> Bool {
        let deadline = Date(timeIntervalSinceNow: timeout)
        while Date() < deadline {
            if let sheet = window.attachedSheet, !sheet.preventsApplicationTerminationWhenModal { return true }
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
        }
        return false
    }

    /// 1.4.2 to 1.4.5 never quit for an update: this sheet is open while it installs, with no way to close it.
    func testUpdateSheetLetsQuit() {
        let release = AppRelease(
            version: "9.0.0", notes: "", publishedAt: nil, pageURL: UpdateManager.releasesPageURL,
            downloadURL: nil, assetName: nil, size: 0
        )
        let updater = UpdateManager(state: .installing(release))
        let window = PreferencesWindow.make(navigation: PreferencesNavigation(), updater: updater)
        window.orderBack(nil)
        defer { window.close() }
        updater.isShowingRelease = true
        XCTAssertTrue(sheet(on: window, letsQuitWithin: 5))
    }

    func testConfirmationLetsQuit() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.orderBack(nil)
        defer { window.close() }
        let alert = NSAlert()
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { _ in }
        XCTAssertTrue(sheet(on: window))
        window.endSheet(alert.window)
    }
}

final class UpdateSwapTests: XCTestCase {
    private var folder: URL!
    private var staged: URL { folder.appendingPathComponent("work/stage/OrbDock.app") }
    private var target: URL { folder.appendingPathComponent("Apps/OrbDock.app") }
    private var work: URL { folder.appendingPathComponent("work") }
    private var opened: URL { folder.appendingPathComponent("opened") }

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("UpdateSwapTests-\(UUID().uuidString)")
        for (app, version) in [(staged, "new"), (target, "old")] {
            try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
            try version.write(to: app.appendingPathComponent("version"), atomically: true, encoding: .utf8)
        }
        // Stands in for `open`: notes what was opened, and which version was there by then.
        let tools = folder.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: tools, withIntermediateDirectories: true)
        let open = tools.appendingPathComponent("open")
        try "#!/bin/sh\necho \"$(basename \"$1\") $(cat \"$1/version\")\" >> '\(opened.path)'\n".write(to: open, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: open.path)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: folder)
    }

    private func run(_ path: String, _ arguments: [String]) throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.environment = ["PATH": "\(folder.path)/bin:/usr/bin:/bin"]
        process.standardError = FileHandle.nullDevice
        try process.run()
        return process
    }

    private func swap(replacing old: Process) throws -> Process {
        let script = work.appendingPathComponent("apply_update.sh")
        try UpdateManager.swapScript.write(to: script, atomically: true, encoding: .utf8)
        return try run("/bin/bash", [script.path, staged.path, target.path, "\(old.processIdentifier)", work.path])
    }

    private var installed: String? { try? String(contentsOf: target.appendingPathComponent("version"), encoding: .utf8) }
    private var openings: String? { try? String(contentsOf: opened, encoding: .utf8) }

    func testReplacesTheOldAppOnceItHasQuit() throws {
        let old = try run("/bin/sleep", ["1"])
        let swap = try swap(replacing: old)
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertEqual(installed, "old", "the old one is still running")
        XCTAssertNil(openings)

        swap.waitUntilExit()
        XCTAssertFalse(old.isRunning)
        XCTAssertEqual(installed, "new")
        XCTAssertEqual(openings, "OrbDock.app new\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: work.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path + ".bak"))
    }

    /// Otherwise the new one would be opened next to it.
    func testStopsAnOldAppThatWontQuit() throws {
        let old = try run("/bin/sh", ["-c", "trap '' TERM; while :; do sleep 1; done"])
        defer { if old.isRunning { kill(old.processIdentifier, SIGKILL) } }
        try swap(replacing: old).waitUntilExit()
        XCTAssertFalse(old.isRunning)
        XCTAssertEqual(installed, "new")
        XCTAssertEqual(openings, "OrbDock.app new\n")
    }

    func testKeepsTheOldAppWhenTheNewOneCantBeCopied() throws {
        let old = try run("/usr/bin/true", [])
        try FileManager.default.removeItem(at: staged)
        let swap = try swap(replacing: old)
        swap.waitUntilExit()
        XCTAssertNotEqual(swap.terminationStatus, 0)
        XCTAssertEqual(installed, "old")
        XCTAssertEqual(openings, "OrbDock.app old\n")
    }
}
