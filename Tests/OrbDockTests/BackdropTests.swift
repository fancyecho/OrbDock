import CoreGraphics
import XCTest
@testable import OrbDock

final class FullScreenProbeTests: XCTestCase {
    /// A MacBook with a camera housing: full-screen and maximised windows are the same size there.
    private let screen = CGRect(x: 0, y: 0, width: 1470, height: 956)
    private let belowHousing = CGRect(x: 0, y: 0, width: 1470, height: 924)

    private func fills(_ window: CGRect, _ isSystemFullScreen: Bool) -> Bool {
        FullScreenProbe.fills(window: window, screen: screen, topInset: 32, isSystemFullScreen: isSystemFullScreen)
    }

    func testAMaximisedWindowIsNotFullScreen() {
        XCTAssertFalse(fills(belowHousing, false))
        XCTAssertTrue(fills(belowHousing, true))
    }

    func testAPlayerCoveringTheWholeDisplayCountsByItself() {
        XCTAssertTrue(fills(screen, false))
    }

    func testEachHalfOfASplitViewCounts() {
        XCTAssertTrue(fills(CGRect(x: 0, y: 0, width: 733, height: 924), true))
    }

    func testAFullScreenAppOnAnotherDisplayDoesNotCount() {
        XCTAssertFalse(fills(CGRect(x: 1470, y: 0, width: 1920, height: 1080), true))
    }

    func testAPaletteOfAFullScreenAppDoesNotCount() {
        XCTAssertFalse(fills(CGRect(x: 200, y: 300, width: 400, height: 300), true))
    }
}

final class ClearGlassBackdropTests: XCTestCase {
    private let bar = CGRect(x: 300, y: 6, width: 800, height: 80)

    func testAWindowUnderTheIconsFrostsTheGlassButASliverDoesNot() {
        XCTAssertTrue(WindowOverlapProbe.coversEnough(CGRect(x: 0, y: 0, width: 1470, height: 924), of: bar))
        XCTAssertTrue(WindowOverlapProbe.coversEnough(CGRect(x: 1000, y: 40, width: 400, height: 500), of: bar))
        XCTAssertFalse(WindowOverlapProbe.coversEnough(CGRect(x: 300, y: 80, width: 800, height: 600), of: bar))
        XCTAssertFalse(WindowOverlapProbe.coversEnough(CGRect(x: 0, y: 200, width: 1470, height: 700), of: bar))
    }

    @available(macOS 26.0, *)
    func testTheDesktopStaysCrispAndFrostSwitchesTheBlurOn() throws {
        for isDark in [false, true] {
            let clear = ClearDockGlassView.tuning(isDark: isDark, frost: 0)
            let frosted = ClearDockGlassView.tuning(isDark: isDark, frost: 1)
            XCTAssertEqual(Set(clear.keys), Set(frosted.keys))
            XCTAssertLessThan(try XCTUnwrap(clear["inputBlurRadius"]), 1)
            XCTAssertGreaterThan(try XCTUnwrap(frosted["inputBlurRadius"]), 3)
            // A radius alone does nothing: clear glass keeps its blur at zero opacity.
            for depth in 0..<4 {
                XCTAssertEqual(clear["inputBlurOpacity\(depth)"], 0)
                XCTAssertEqual(frosted["inputBlurOpacity\(depth)"], 1)
            }
            XCTAssertLessThan(try XCTUnwrap(frosted["inputFaceColorMatrixWhite"]), 1, "white icons stand off a white page")
        }
    }

    func testThePanelsAlwaysWearActiveGlassButNeverTakeTheKeyboard() {
        let panel = DockPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        XCTAssertTrue(panel.hasKeyAppearance())
        XCTAssertFalse(panel.canBecomeKey)
        XCTAssertFalse(panel.isKeyWindow)
    }

    func testMarksTakeTheirToneFromTheBackdropWithoutFlickering() {
        // Hovering around the middle keeps whatever tone there was.
        for luma in [0.44, 0.5, 0.54] {
            XCTAssertTrue(BackdropTone.isDark(luma: luma, was: true), "\(luma)")
            XCTAssertFalse(BackdropTone.isDark(luma: luma, was: false), "\(luma)")
        }
        XCTAssertFalse(BackdropTone.isDark(luma: 0.7, was: true))
        XCTAssertTrue(BackdropTone.isDark(luma: 0.3, was: false))
    }
}
