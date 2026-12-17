import XCTest
@testable import OrbDock

final class ReflectionTests: XCTestCase {
    func testTheWaterlineMeetsTheArtworkNotTheTransparentMargin() {
        let geometry = ReflectionGeometry(tileSize: 50, band: 15, scale: 1, contentInset: 0.1)
        // The 5 pt margin, plus its mirrored (squashed) copy, is pulled back behind the icon.
        XCTAssertEqual(geometry.lift, 5 * (1 + ReflectionGeometry.squash), accuracy: 0.001)
        XCTAssertEqual(geometry.length, 15 + geometry.lift, accuracy: 0.001)
        XCTAssertEqual(geometry.fadeStart, geometry.lift / geometry.length, accuracy: 0.001)
    }

    func testAMagnifiedTileStillEndsItsReflectionAtTheEdgeOfTheGlass() {
        let resting = ReflectionGeometry(tileSize: 50, band: 15, scale: 1, contentInset: 0.095)
        let magnified = ReflectionGeometry(tileSize: 50, band: 15, scale: 1.22, contentInset: 0.095)
        // After the tile's scale is applied, the part beyond the waterline spans the same band.
        XCTAssertEqual((magnified.length - magnified.lift) * 1.22, 15, accuracy: 0.001)
        XCTAssertEqual(resting.lift, magnified.lift, accuracy: 0.001)
        XCTAssertLessThan(magnified.length, resting.length)
    }

    func testDegenerateInputsStayFinite() {
        let geometry = ReflectionGeometry(tileSize: 50, band: -3, scale: 0, contentInset: 0)
        XCTAssertEqual(geometry.length, 0)
        XCTAssertEqual(geometry.fadeStart, 0)
    }

    func testTheLakeOnlyRipplesUnderABottomDock() {
        let lake = DockReflectionConfig(style: .lake, edge: .bottom, band: 15, scale: 1)
        XCTAssertEqual(lake.resolvedStyle(rippleAvailable: true), .lake)
        XCTAssertEqual(lake.resolvedStyle(rippleAvailable: false), .mirror)

        for edge in [DockEdge.left, .right] {
            let side = DockReflectionConfig(style: .lake, edge: edge, band: 15, scale: 1)
            XCTAssertEqual(side.resolvedStyle(rippleAvailable: true), .mirror)
        }
    }

    func testMirrorAndOffAreNeverUpgradedOrDropped() {
        for edge in [DockEdge.bottom, .left, .right] {
            XCTAssertEqual(DockReflectionConfig(style: .mirror, edge: edge, band: 15, scale: 1).resolvedStyle(rippleAvailable: true), .mirror)
            XCTAssertEqual(DockReflectionConfig(style: .off, edge: edge, band: 15, scale: 1).resolvedStyle(rippleAvailable: true), .off)
        }
    }
}
