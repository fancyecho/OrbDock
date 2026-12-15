import CoreGraphics
import XCTest
@testable import OrbDock

final class EdgePushDetectorTests: XCTestCase {
    private let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)

    private func geometry(
        edge: DockEdge = .bottom,
        span: ClosedRange<CGFloat> = 300...1200,
        others: [CGRect] = []
    ) -> EdgeGeometry {
        EdgeGeometry(edge: edge, screenFrame: screen, triggerSpan: span, otherScreenFrames: others)
    }

    func testPushingIntoTheEdgeRevealsOnceThresholdIsReached() {
        var detector = EdgePushDetector(pushThreshold: 16)
        let geo = geometry()
        let atEdge = CGPoint(x: 700, y: 0)
        XCTAssertFalse(detector.feed(location: atEdge, delta: CGVector(dx: 0, dy: 6), time: 0.00, isDraggingContent: false, geometry: geo))
        XCTAssertFalse(detector.feed(location: atEdge, delta: CGVector(dx: 1, dy: 6), time: 0.02, isDraggingContent: false, geometry: geo))
        XCTAssertTrue(detector.feed(location: atEdge, delta: CGVector(dx: 0, dy: 6), time: 0.04, isDraggingContent: false, geometry: geo))
    }

    func testSlidingAlongTheEdgeIsNotAPush() {
        var detector = EdgePushDetector(pushThreshold: 16)
        let geo = geometry()
        var time: TimeInterval = 0
        for step in 0..<60 {
            let point = CGPoint(x: 400 + CGFloat(step) * 10, y: 0)
            XCTAssertFalse(detector.feed(location: point, delta: CGVector(dx: 10, dy: 1), time: time, isDraggingContent: false, geometry: geo))
            time += 0.016
        }
    }

    func testLeavingTheEdgeResetsTheAccumulatedPush() {
        var detector = EdgePushDetector(pushThreshold: 16)
        let geo = geometry()
        _ = detector.feed(location: CGPoint(x: 700, y: 0), delta: CGVector(dx: 0, dy: 12), time: 0, isDraggingContent: false, geometry: geo)
        _ = detector.feed(location: CGPoint(x: 700, y: 40), delta: CGVector(dx: 0, dy: -40), time: 0.05, isDraggingContent: false, geometry: geo)
        XCTAssertEqual(detector.accumulated, 0)
        XCTAssertFalse(detector.feed(location: CGPoint(x: 700, y: 0), delta: CGVector(dx: 0, dy: 8), time: 0.1, isDraggingContent: false, geometry: geo))
    }

    func testPushDecaysAfterIdling() {
        var detector = EdgePushDetector(pushThreshold: 16)
        let geo = geometry()
        let atEdge = CGPoint(x: 700, y: 0)
        _ = detector.feed(location: atEdge, delta: CGVector(dx: 0, dy: 12), time: 0, isDraggingContent: false, geometry: geo)
        XCTAssertFalse(detector.feed(location: atEdge, delta: CGVector(dx: 0, dy: 6), time: 1.0, isDraggingContent: false, geometry: geo))
    }

    func testTouchModeRevealsOnArrival() {
        var detector = EdgePushDetector(pushThreshold: 0)
        XCTAssertTrue(detector.feed(location: CGPoint(x: 700, y: 0.5), delta: nil, time: 0, isDraggingContent: false, geometry: geometry()))
    }

    func testOutsideTheTriggerSpanNothingHappens() {
        var detector = EdgePushDetector(pushThreshold: 0)
        XCTAssertFalse(detector.feed(location: CGPoint(x: 100, y: 0), delta: nil, time: 0, isDraggingContent: false, geometry: geometry()))
    }

    func testEdgeSharedWithAnotherDisplayIsNotAHardEdge() {
        var detector = EdgePushDetector(pushThreshold: 0)
        let below = CGRect(x: 0, y: -1080, width: 1920, height: 1080)
        XCTAssertFalse(detector.feed(location: CGPoint(x: 700, y: 0), delta: nil, time: 0, isDraggingContent: false, geometry: geometry(others: [below])))
    }

    func testFileDragDwellingAtTheEdgeReveals() {
        var detector = EdgePushDetector(pushThreshold: 16)
        let geo = geometry()
        let atEdge = CGPoint(x: 700, y: 0)
        XCTAssertFalse(detector.feed(location: atEdge, delta: nil, time: 0, isDraggingContent: true, geometry: geo))
        XCTAssertFalse(detector.feed(location: atEdge, delta: nil, time: 0.2, isDraggingContent: true, geometry: geo))
        XCTAssertTrue(detector.feed(location: atEdge, delta: nil, time: 0.35, isDraggingContent: true, geometry: geo))
    }

    func testDwellWithoutADragDoesNotReveal() {
        var detector = EdgePushDetector(pushThreshold: 16)
        let geo = geometry()
        let atEdge = CGPoint(x: 700, y: 0)
        _ = detector.feed(location: atEdge, delta: nil, time: 0, isDraggingContent: false, geometry: geo)
        XCTAssertFalse(detector.feed(location: atEdge, delta: nil, time: 3, isDraggingContent: false, geometry: geo))
    }

    func testRightEdgePushUsesHorizontalTravel() {
        var detector = EdgePushDetector(pushThreshold: 16)
        let geo = geometry(edge: .right, span: 200...800)
        let atEdge = CGPoint(x: screen.maxX - 1, y: 500)
        XCTAssertFalse(detector.feed(location: atEdge, delta: CGVector(dx: 10, dy: 0), time: 0, isDraggingContent: false, geometry: geo))
        XCTAssertTrue(detector.feed(location: atEdge, delta: CGVector(dx: 10, dy: 0), time: 0.02, isDraggingContent: false, geometry: geo))
    }
}

final class DockVisibilityEngineTests: XCTestCase {
    private func engine(_ policy: VisibilityPolicy = .autoHide, linger: TimeInterval = 0.8) -> DockVisibilityEngine {
        DockVisibilityEngine(config: .init(policy: policy, linger: linger))
    }

    func testAutoHideStartsHiddenAndRevealsOnPush() {
        let e = engine()
        XCTAssertFalse(e.isShown)
        XCTAssertEqual(e.reveal(at: 0), .show)
        XCTAssertEqual(e.reveal(at: 0.1), .none)
    }

    func testLeavingTheKeepZoneHidesOnlyAfterTheGracePeriod() {
        let e = engine(linger: 0.8)
        _ = e.reveal(at: 0)
        _ = e.pointerMoved(distance: 0, at: 0.1)
        _ = e.pointerMoved(distance: 20, at: 1.0)
        XCTAssertEqual(e.hideDeadline ?? 0, 1.8, accuracy: 0.0001)
        XCTAssertEqual(e.tick(at: 1.5), .none)
        XCTAssertEqual(e.tick(at: 1.8), .hide)
        XCTAssertFalse(e.isShown)
    }

    func testComingBackCancelsTheHide() {
        let e = engine()
        _ = e.reveal(at: 0)
        _ = e.pointerMoved(distance: 0, at: 0.1)
        _ = e.pointerMoved(distance: 30, at: 0.5)
        _ = e.pointerMoved(distance: 0, at: 0.9)
        XCTAssertNil(e.hideDeadline)
        XCTAssertEqual(e.tick(at: 5), .none)
        XCTAssertTrue(e.isShown)
    }

    func testMovingFarAwayStillGetsTheFullGracePeriod() {
        let e = engine(linger: 1.6)
        _ = e.reveal(at: 0)
        _ = e.pointerMoved(distance: 0, at: 0.1)
        _ = e.pointerMoved(distance: 900, at: 1.0)
        XCTAssertEqual(e.hideDeadline ?? 0, 2.6, accuracy: 0.0001)
    }

    func testTheGracePeriodRunsFromTheMomentThePointerLeft() {
        let e = engine(linger: 0.8)
        _ = e.reveal(at: 0)
        _ = e.pointerMoved(distance: 0, at: 0.1)
        _ = e.pointerMoved(distance: 10, at: 1.0)
        _ = e.pointerMoved(distance: 60, at: 1.5)
        XCTAssertEqual(e.hideDeadline ?? 0, 1.8, accuracy: 0.0001, "wandering further does not extend it")
    }

    func testClickingElsewhereHidesImmediately() {
        let e = engine()
        _ = e.reveal(at: 0)
        XCTAssertEqual(e.outsideClick(), .hide)
    }

    func testTypingHidesImmediately() {
        let e = engine()
        _ = e.reveal(at: 0)
        XCTAssertEqual(e.typing(), .hide)
    }

    func testHeldDockIgnoresLeavingAndClicks() {
        let e = engine()
        _ = e.reveal(at: 0)
        _ = e.setHeld(true, at: 0.1)
        _ = e.pointerMoved(distance: 500, at: 0.2)
        XCTAssertNil(e.hideDeadline)
        XCTAssertEqual(e.outsideClick(), .none)
        _ = e.setHeld(false, at: 1.0)
        XCTAssertEqual(e.hideDeadline ?? 0, 1.8, accuracy: 0.0001)
    }

    func testHotkeySummonWaitsForThePointerToArrive() {
        let e = engine()
        XCTAssertEqual(e.toggleSummon(at: 0), .show)
        _ = e.pointerMoved(distance: 300, at: 0.5)
        XCTAssertNil(e.hideDeadline, "the pointer has not reached the Dock yet")
        _ = e.pointerMoved(distance: 0, at: 1.0)
        _ = e.pointerMoved(distance: 30, at: 1.5)
        XCTAssertNotNil(e.hideDeadline)
        XCTAssertEqual(e.toggleSummon(at: 1.6), .hide)
    }

    func testAlwaysShowNeverHides() {
        let e = engine(.alwaysShow)
        XCTAssertTrue(e.isShown)
        _ = e.pointerMoved(distance: 600, at: 1)
        XCTAssertEqual(e.tick(at: 10), .none)
        XCTAssertEqual(e.outsideClick(), .none)
        XCTAssertEqual(e.toggleSummon(at: 11), .none)
        XCTAssertTrue(e.isShown)
    }

    func testSmartHideYieldsToAWindowAndComesBack() {
        let e = engine(.smartHide)
        XCTAssertTrue(e.isShown)
        _ = e.pointerMoved(distance: 300, at: 0)
        XCTAssertEqual(e.outsideClick(), .none, "unobstructed smart-hide stays put")

        _ = e.setObstructed(true, at: 1)
        XCTAssertEqual(e.hideDeadline ?? 0, 1.3, accuracy: 0.0001)
        XCTAssertEqual(e.tick(at: 1.3), .hide)

        XCTAssertEqual(e.setObstructed(false, at: 2), .show)
        XCTAssertTrue(e.isShown)
    }

    func testSmartHideKeepsTheDockWhileThePointerIsOnIt() {
        let e = engine(.smartHide)
        _ = e.pointerMoved(distance: 0, at: 0)
        _ = e.setObstructed(true, at: 1)
        XCTAssertNil(e.hideDeadline)
        _ = e.pointerMoved(distance: 40, at: 2)
        XCTAssertNotNil(e.hideDeadline)
    }

    func testSwitchingToAlwaysShowRevealsTheDock() {
        let e = engine(.autoHide)
        var config = e.config
        config.policy = .alwaysShow
        XCTAssertEqual(e.updateConfig(config, at: 0), .show)
    }
}
