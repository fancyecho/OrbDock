import SwiftUI
import XCTest
@testable import OrbDock

final class TileGripTests: XCTestCase {
    private let size: CGFloat = 56
    /// The foot of a tile on each edge: the point it grows from.
    private let feet = [CGPoint(x: 0, y: 28), CGPoint(x: -28, y: 0), CGPoint(x: 28, y: 0)]

    /// Where a spot on the tile is drawn, grown around the grip with the tile centred at `center`.
    private func drawn(_ spot: CGPoint, grip: TileGrip, center: CGPoint, scale: CGFloat) -> CGPoint {
        CGPoint(
            x: center.x + grip.point.x + scale * (spot.x - grip.point.x),
            y: center.y + grip.point.y + scale * (spot.y - grip.point.y)
        )
    }

    func testATileLooksTheSameTheMomentItIsTakenHoldOf() {
        let center = CGPoint(x: 400, y: 300)
        let pointer = CGPoint(x: 415, y: 288)
        for foot in feet {
            for scale in [1, 1.22, 2] as [CGFloat] {
                let grip = TileGrip(pointer: pointer, center: center, scale: scale, foot: foot)
                let held = grip.center(under: pointer)
                for spot in [CGPoint(x: -28, y: -28), CGPoint(x: 28, y: 28), .zero] {
                    // On the Dock it is grown from its foot instead.
                    let onDock = CGPoint(
                        x: center.x + foot.x + scale * (spot.x - foot.x),
                        y: center.y + foot.y + scale * (spot.y - foot.y)
                    )
                    let inHand = drawn(spot, grip: grip, center: held, scale: scale)
                    XCTAssertEqual(inHand.x, onDock.x, accuracy: 0.001)
                    XCTAssertEqual(inHand.y, onDock.y, accuracy: 0.001)
                }
                let resting = grip.center(restingAt: center, scale: scale, foot: foot)
                XCTAssertEqual(resting.x, held.x, accuracy: 0.001, "putting it back is the same sum")
                XCTAssertEqual(resting.y, held.y, accuracy: 0.001)
            }
        }
    }

    func testTheGripStaysUnderThePointerAtAnySize() {
        let pointer = CGPoint(x: 90, y: 40)
        let grip = TileGrip(pointer: CGPoint(x: 415, y: 288), center: CGPoint(x: 400, y: 300), scale: 1.22, foot: feet[0])
        for scale in [1, 1.1, 1.25] as [CGFloat] {
            let spot = drawn(grip.point, grip: grip, center: grip.center(under: pointer), scale: scale)
            XCTAssertEqual(spot.x, pointer.x, accuracy: 0.001)
            XCTAssertEqual(spot.y, pointer.y, accuracy: 0.001)
        }
    }

    func testPickingUpNeverShrinksAnOrdinarilyMagnifiedTile() {
        XCTAssertGreaterThan(CarriedTile.liftedScale(from: 1), 1)
        XCTAssertEqual(CarriedTile.liftedScale(from: 1.22), 1.22)
        XCTAssertEqual(CarriedTile.liftedScale(from: 2), 1.25, "a doubled tile would hide the gap")
    }
}

final class TileFlightTests: XCTestCase {
    private func flight(to: CGPoint, velocity: CGVector = .zero) -> TileFlight {
        TileFlight(from: .zero, to: to, velocity: velocity, start: Date())
    }

    func testAFlightStartsWhereAndAsFastAsTheHandLetGo() {
        let flight = flight(to: CGPoint(x: 80, y: 40), velocity: CGVector(dx: 900, dy: -300))
        XCTAssertEqual(flight.position(at: 0), .zero)
        XCTAssertEqual(flight.position(at: -0.01), .zero)
        let soon = flight.position(at: 0.001)
        XCTAssertEqual(soon.x / 0.001, 900, accuracy: 60)
        XCTAssertEqual(soon.y / 0.001, -300, accuracy: 60)
    }

    func testTouchdownIsWhenTheTileReachesItsPlace() {
        for flight in [flight(to: CGPoint(x: 70, y: 30)), flight(to: CGPoint(x: -300, y: 200)),
                       flight(to: CGPoint(x: 60, y: 0), velocity: CGVector(dx: -2500, dy: 800))] {
            let landed = flight.position(at: flight.touchdown)
            XCTAssertLessThan(hypot(landed.x - flight.to.x, landed.y - flight.to.y), 1)
            XCTAssertLessThan(flight.touchdown, 0.5)
        }
        XCTAssertEqual(flight(to: CGPoint(x: 70, y: 30)).touchdown, 0.21, accuracy: 0.03)
        // Let go right above its place, it still takes the time to come down.
        XCTAssertGreaterThan(flight(to: .zero).touchdown, 0.15)
    }
}

final class PointerTrailTests: XCTestCase {
    func testSpeedIsThatOfTheLastMoment() {
        var trail = PointerTrail()
        for step in 0...20 {
            trail.add(CGPoint(x: Double(step) * 10, y: 0), at: Double(step) * 0.01)
        }
        XCTAssertEqual(trail.velocity(at: 0.2).dx, 1000, accuracy: 1)
        XCTAssertEqual(trail.velocity(at: 0.2).dy, 0)
    }

    func testAHandThatStoppedThrowsNothing() {
        var trail = PointerTrail()
        trail.add(.zero, at: 0)
        trail.add(CGPoint(x: 100, y: 0), at: 0.02)
        XCTAssertEqual(trail.velocity(at: 0.2), .zero)
        XCTAssertEqual(PointerTrail().velocity(at: 1), .zero)
    }
}

final class RemovalTests: XCTestCase {
    private let line = DockPanelMetrics.removeDistance

    func testARestingHandOnTheLineDoesNotFlicker() {
        var state = DockDragState(source: .dockItem(id: "a", wasPinned: true))
        state.setInteriorDistance(line - 1, at: 0)
        XCTAssertFalse(state.isRemoving)
        state.setInteriorDistance(line + 1, at: 1)
        XCTAssertTrue(state.isRemoving)
        for tremor in [-1, 1, -3, 2, -8] as [CGFloat] {
            state.setInteriorDistance(line + tremor, at: 2)
            XCTAssertEqual(state.outSince, 1)
        }
        state.setInteriorDistance(line - DockLayoutMetrics.dragMargin * 2 - 1, at: 3)
        XCTAssertFalse(state.isRemoving)
    }

    func testNothingLeavesTheDockBeforeItHasSaidSo() {
        var state = DockDragState(source: .dockFolder(path: "/a"))
        XCTAssertFalse(state.removesTile(at: 10))
        state.setInteriorDistance(line + 100, at: 10)
        XCTAssertFalse(state.removesTile(at: 10.05), "flicked out and let go")
        XCTAssertTrue(state.removesTile(at: 10 + DockDragState.removalNotice))
    }

    func testAnAppThatIsOnlyRunningCannotBeCarriedOffTheDock() {
        var state = DockDragState(source: .dockItem(id: "a", wasPinned: false))
        state.setInteriorDistance(line + 100, at: 10)
        XCTAssertNotNil(state.outSince)
        XCTAssertFalse(state.isRemoving)
        XCTAssertFalse(state.removesTile(at: 60))
    }

    func testOnlyTheDocksOwnTilesAreCarried() {
        XCTAssertEqual(DockDragState(source: .dockItem(id: "a", wasPinned: false)).draggedKind, .app("a"))
        XCTAssertEqual(DockDragState(source: .dockFolder(path: "/a")).draggedKind, .folder("/a"))
        XCTAssertNil(DockDragState(source: .externalApplication(URL(fileURLWithPath: "/A.app"))).draggedKind)
    }
}

final class MotionContactTests: XCTestCase {
    func testFlowContactIsWhenTheSpringFirstReachesItsTarget() {
        let flow = Spring(response: 0.38, dampingRatio: 0.75)
        XCTAssertEqual(flow.value(target: 1.0, time: DockMotion.flowContact), 1, accuracy: 0.02)
        XCTAssertLessThan(flow.value(target: 1.0, time: DockMotion.flowContact - 0.05), 0.95)
    }
}

final class RunningOrderTests: XCTestCase {
    func testDraggedAppsTradePositionsAmongThemselvesOnly() {
        let order = ["pinned": 0, "a": 1, "b": 4, "c": 6, "elsewhere": 5]
        let arranged = AppManager.arranging(["c", "a", "b"], in: order)
        XCTAssertEqual(arranged, ["c": 1, "a": 4, "b": 6])
        XCTAssertEqual(AppManager.arranging(["a", "b", "c"], in: order), ["a": 1, "b": 4, "c": 6], "already in order")
        XCTAssertEqual(AppManager.arranging(["a", "new"], in: order), ["a": 1], "an app without a position is left out")
    }
}

final class ContextMenuPlacementTests: XCTestCase {
    /// A context menu opens where a stack's panel does, and must leave its tile and the edge clear.
    func testAMenuClearsItsTileAndTheScreenEdgeOnEverySide() {
        let visible = CGRect(x: 0, y: 0, width: 1470, height: 920)
        let menu = CGSize(width: 130, height: 110)
        let tiles: [(DockEdge, CGRect)] = [
            (.bottom, CGRect(x: 700, y: 6, width: 64, height: 74)),
            (.bottom, CGRect(x: 1400, y: 6, width: 64, height: 74)),
            (.left, CGRect(x: 6, y: 440, width: 74, height: 64)),
            (.left, CGRect(x: 6, y: 10, width: 74, height: 64)),
            (.right, CGRect(x: 1390, y: 440, width: 74, height: 64)),
        ]
        for (edge, tile) in tiles {
            let frame = DockPopoverPlacement.windowFrame(size: menu, anchor: tile, edge: edge, visible: visible, margin: 0)
            XCTAssertFalse(frame.intersects(tile.insetBy(dx: -8, dy: -8)), "\(edge) covers its tile")
            XCTAssertTrue(visible.contains(frame), "\(edge) leaves the screen")
        }
    }
}
