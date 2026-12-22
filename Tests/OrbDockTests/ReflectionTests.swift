import XCTest
@testable import OrbDock

final class ReflectionTests: XCTestCase {
    func testTheWaterlineMeetsTheArtworkNotTheTransparentMargin() {
        let geometry = ReflectionGeometry(tileSize: 50, band: 15, scale: 1, contentInset: 0.1)
        // The 5 pt margin, plus its mirrored (squashed) copy, is pulled back behind the icon.
        XCTAssertEqual(geometry.lift, 5 * (1 + ReflectionGeometry.squash), accuracy: 0.001)
        XCTAssertEqual(geometry.length, 15 + geometry.lift, accuracy: 0.001)
        // Full strength from its hidden start to the artwork's lower edge.
        let waterline = geometry.fade[1]
        XCTAssertEqual(waterline.location * geometry.length, 5 * ReflectionGeometry.squash, accuracy: 0.001)
        XCTAssertEqual(waterline.opacity, 1)
    }

    func testTheReflectionHasDiedDownWhereTheRunningLightSits() {
        for (tileSize, scale) in [(36, 1), (56, 1), (56, 1.22), (72, 2)] as [(CGFloat, CGFloat)] {
            let geometry = ReflectionGeometry(tileSize: tileSize, band: 15, scale: scale, contentInset: 0.095)
            let locations = geometry.fade.map(\.location)
            XCTAssertEqual(locations, locations.sorted(), "\(tileSize) pt at \(scale)×")
            let atLight = geometry.fade[3]
            XCTAssertEqual(atLight.opacity, ReflectionGeometry.opacityAtLight)
            // Measured on screen from the icon's frame, short of the light's centre at any magnification.
            let distance = (atLight.location * geometry.length - geometry.lift) * scale
            XCTAssertEqual(distance, DockLayoutMetrics.lightDistance - ReflectionGeometry.lightClearance, accuracy: 0.001)
            XCTAssertEqual(geometry.fade.last, .init(location: 1, opacity: 0))
        }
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
        XCTAssertTrue(geometry.fade.allSatisfy { $0.location.isFinite && (0...1).contains($0.location) })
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
