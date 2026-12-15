import XCTest
@testable import OrbDock

/// Regression: with "离开后保留" set to 1.6 s the Dock still vanished almost immediately,
/// because ordinary trackpad exits counted as "decisive" (fast or far) and skipped the grace period.
final class LingerRegressionTests: XCTestCase {
    func testAnOrdinaryQuickExitStillHonoursTheConfiguredGracePeriod() {
        let engine = DockVisibilityEngine(config: .init(policy: .autoHide, linger: 1.6))
        _ = engine.reveal(at: 0)
        _ = engine.pointerMoved(distance: 0, at: 1.0)
        // A normal flick up to the content: ~2000 pt/s, ending ~300 pt away.
        _ = engine.pointerMoved(distance: 20, at: 1.01)
        _ = engine.pointerMoved(distance: 120, at: 1.06)
        _ = engine.pointerMoved(distance: 300, at: 1.15)
        XCTAssertEqual(engine.hideDeadline ?? 0, 2.61, accuracy: 0.0001)
        XCTAssertEqual(engine.tick(at: 2.0), .none, "still inside the 1.6 s grace period")
        XCTAssertEqual(engine.tick(at: 2.62), .hide)
    }
}
