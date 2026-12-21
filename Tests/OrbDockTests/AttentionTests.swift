import XCTest
@testable import OrbDock

final class AttentionDetectorTests: XCTestCase {
    /// A hidden bottom Dock as macOS reports it: every tile at y 961, just below a 956 pt screen.
    private func bottomRow(bouncing title: String? = nil, lift: CGFloat = 0) -> [SystemDockTile] {
        let apps = ["访达", "Claude", "微信", "QQ", "Notion"].enumerated().map { index, name in
            SystemDockTile(
                path: "/Applications/\(name).app",
                title: name,
                origin: CGPoint(x: 370 + CGFloat(index) * 77, y: name == title ? 961 - lift : 961),
                isRunningApplication: true
            )
        }
        let trash = SystemDockTile(path: nil, title: "废纸篓", origin: CGPoint(x: 800, y: 961), isRunningApplication: false)
        return apps + [trash]
    }

    func testARestingDockAsksForNothing() {
        XCTAssertTrue(AttentionDetector.bouncing(in: bottomRow()).isEmpty)
    }

    func testATileHoppingOutOfTheRowIsAskingForAttention() {
        let bouncing = AttentionDetector.bouncing(in: bottomRow(bouncing: "微信", lift: 103))
        XCTAssertEqual(bouncing.map(\.title), ["微信"])
    }

    func testTheTailEndOfAHopStillCounts() {
        XCTAssertEqual(AttentionDetector.bouncing(in: bottomRow(bouncing: "QQ", lift: 12)).map(\.title), ["QQ"])
        XCTAssertTrue(AttentionDetector.bouncing(in: bottomRow(bouncing: "QQ", lift: 3)).isEmpty, "sub-pixel jitter is not a hop")
    }

    func testSideDocksBounceSideways() {
        let column = (0..<5).map { index in
            SystemDockTile(
                path: "/Applications/App\(index).app",
                title: "App\(index)",
                origin: CGPoint(x: index == 2 ? 90 : -5, y: 200 + CGFloat(index) * 77),
                isRunningApplication: true
            )
        }
        XCTAssertEqual(AttentionDetector.bouncing(in: column).map(\.title), ["App2"])
    }

    func testOnlyRunningAppsCanAsk() {
        var tiles = bottomRow()
        tiles[0] = SystemDockTile(path: "/Applications/访达.app", title: "访达", origin: CGPoint(x: 370, y: 850), isRunningApplication: false)
        XCTAssertTrue(AttentionDetector.bouncing(in: tiles).isEmpty)
    }
}

final class IconMotionTests: XCTestCase {
    func testAttentionHopsTwiceThenRests() {
        let motion = IconMotion.attention
        XCTAssertEqual(motion.lift(at: 0), 0, accuracy: 0.0001)
        XCTAssertEqual(motion.lift(at: 0.275), 0.5, accuracy: 0.001, "top of the big hop")
        XCTAssertEqual(motion.lift(at: 0.725), 0.18, accuracy: 0.001, "top of the small hop")
        XCTAssertEqual(motion.lift(at: 1.2), 0, "resting")
        XCTAssertEqual(motion.lift(at: 1.6 + 0.275), 0.5, accuracy: 0.001, "and again")
    }

    func testStoppingWaitsForTheIconToLand() {
        let attention = IconMotion.attention
        XCTAssertEqual(attention.nextRest(after: 0.3), 0.9, accuracy: 0.0001)
        XCTAssertEqual(attention.nextRest(after: 1.2), 1.2, accuracy: 0.0001, "already resting: stop now")
        XCTAssertEqual(IconMotion.float.nextRest(after: 0.5), 1.2, accuracy: 0.0001)
        XCTAssertEqual(IconMotion.float.lift(at: IconMotion.float.nextRest(after: 0.5)), 0, accuracy: 0.0001)
    }

    func testTheLaunchFloatIsGentle() {
        let peak = stride(from: 0.0, to: 1.2, by: 0.01).map { IconMotion.float.lift(at: $0) }.max() ?? 0
        XCTAssertLessThanOrEqual(peak, 0.08)
        XCTAssertGreaterThan(peak, 0.03)
    }
}
