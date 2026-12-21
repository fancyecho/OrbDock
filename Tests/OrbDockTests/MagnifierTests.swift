import XCTest
@testable import OrbDock

final class MagnifierTests: XCTestCase {
    private let extent: CGFloat = 58
    private var reach: CGFloat { extent * DockMagnifier.reachInTiles }

    func testTheIconUnderThePointerGetsTheFullAmountAndFarIconsNone() {
        let magnifier = DockMagnifier(amount: 0.8, reach: reach, pointer: 300)
        XCTAssertEqual(magnifier.scale(at: 300), 1.8, accuracy: 0.0001)
        XCTAssertEqual(magnifier.scale(at: 300 + reach), 1, accuracy: 0.0001)
        XCTAssertEqual(magnifier.scale(at: 0), 1)
        XCTAssertLessThan(magnifier.scale(at: 330), magnifier.scale(at: 310))
    }

    func testWhatYouAimAtStaysPutAndTheRestMakeRoom() {
        let magnifier = DockMagnifier(amount: 0.8, reach: reach, pointer: 300)
        XCTAssertEqual(magnifier.displacement(at: 300), 0, accuracy: 0.0001)
        XCTAssertLessThan(magnifier.displacement(at: 240), 0, "left of the pointer moves left")
        XCTAssertGreaterThan(magnifier.displacement(at: 360), 0, "right of the pointer moves right")
        // Beyond the bump everything shifts by the same total, half the growth on each side.
        XCTAssertEqual(magnifier.displacement(at: 900), 0.8 * reach / 2, accuracy: 0.0001)
        XCTAssertEqual(magnifier.displacement(at: -50), -0.8 * reach / 2, accuracy: 0.0001)
    }

    func testMagnifiedNeighboursNeverOverlap() {
        let iconSize: CGFloat = 50
        for amount in stride(from: CGFloat(0.1), through: 1.0, by: 0.1) {
            for pointer in stride(from: CGFloat(0), through: 600, by: 7) {
                let magnifier = DockMagnifier(amount: amount, reach: reach, pointer: pointer)
                let centers = (0..<12).map { CGFloat($0) * extent + extent / 2 }
                for (a, b) in zip(centers, centers.dropFirst()) {
                    let gap = (b + magnifier.displacement(at: b)) - (a + magnifier.displacement(at: a))
                    let needed = iconSize * (magnifier.scale(at: a) + magnifier.scale(at: b)) / 2
                    XCTAssertGreaterThanOrEqual(gap + 0.5, needed, "amount \(amount), pointer \(pointer)")
                }
            }
        }
    }

    func testTheTileUnderThePointerIsTheSameBeforeAndAfterMagnifying() {
        // Hit testing uses rest positions; that is only right if the drawn tile under the pointer
        // is the one whose resting span holds the pointer.
        let magnifier = DockMagnifier(amount: 1.0, reach: reach, pointer: 0)
        for pointer in stride(from: CGFloat(1), through: 580, by: 3) {
            // Right on a boundary the pointer sits in the few points of gap between two
            // magnified icons; either neighbour is a fair answer there.
            let fromBoundary = pointer.truncatingRemainder(dividingBy: extent)
            if fromBoundary < 3 || fromBoundary > extent - 3 { continue }
            let m = DockMagnifier(amount: magnifier.amount, reach: reach, pointer: pointer)
            let restIndex = Int(pointer / extent)
            let center = CGFloat(restIndex) * extent + extent / 2
            let drawnCenter = center + m.displacement(at: center)
            let halfWidth = extent * m.scale(at: center) / 2
            XCTAssertLessThanOrEqual(abs(pointer - drawnCenter), halfWidth + 0.5, "pointer \(pointer)")
        }
    }

    func testTheBarStretchesByTheGrowthOnEachSide() {
        let magnifier = DockMagnifier(amount: 0.5, reach: reach, pointer: 400)
        let ends = magnifier.endExtension(length: 800)
        XCTAssertEqual(ends.start, -0.5 * reach / 2, accuracy: 0.0001)
        XCTAssertEqual(ends.end, 0.5 * reach / 2, accuracy: 0.0001)
        XCTAssertEqual(DockMagnifier.none.endExtension(length: 800).start, 0)
    }

    func testNoPointerOrNoAmountMeansNoMagnification() {
        XCTAssertFalse(DockMagnifier(amount: 0, reach: reach, pointer: 100).isActive)
        XCTAssertEqual(DockMagnifier(amount: 0.6, reach: reach, pointer: nil).scale(at: 100), 1)
    }

    func testTheSettingIsClampedAndOnlyAppliesWhenMagnifyingIsOn() {
        let suite = "orbdock.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(5.0, forKey: "orbdock.dock.magnification")
        let settings = OrbDockSettings(defaults: defaults)
        XCTAssertEqual(settings.magnification, OrbDockSettings.magnificationRange.upperBound)
        settings.magnifyOnHover = false
        XCTAssertEqual(settings.effectiveMagnification, 0)
    }
}
