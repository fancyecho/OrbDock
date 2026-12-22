import AppKit
import XCTest
@testable import OrbDock

final class MenuBarIconTests: XCTestCase {
    func testIsATemplateSoTheMenuBarTintsIt() {
        let image = MenuBarIcon.makeImage()
        XCTAssertTrue(image.isTemplate)
        XCTAssertEqual(image.size, MenuBarIcon.size)
    }

    /// The orb, the part of it under glass and the glass itself must stay three distinct tones;
    /// merged, the mark turns into a hat.
    func testOrbAndGlassKeepDistinctTones() throws {
        let bitmap = try renderAtRetinaScale()
        let orb = alpha(in: bitmap, x: 9, y: 11)
        let submergedOrb = alpha(in: bitmap, x: 9, y: 6.5)
        let glass = alpha(in: bitmap, x: 2.5, y: 5)
        let litEdge = alpha(in: bitmap, x: 9, y: 7.75)

        XCTAssertEqual(orb, 1, accuracy: 0.02)
        XCTAssertEqual(submergedOrb, 0.82, accuracy: 0.02)
        XCTAssertEqual(glass, 0.42, accuracy: 0.02)
        XCTAssertEqual(litEdge, 0, accuracy: 0.02)
    }

    private func renderAtRetinaScale() throws -> NSBitmapImageRep {
        let size = MenuBarIcon.size
        let bitmap = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width) * 2, pixelsHigh: Int(size.height) * 2,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        bitmap.size = size
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        MenuBarIcon.makeImage().draw(in: NSRect(origin: .zero, size: size))
        return bitmap
    }

    /// `x` and `y` are in points from the bottom-left corner; bitmap rows count from the top.
    private func alpha(in bitmap: NSBitmapImageRep, x: CGFloat, y: CGFloat) -> CGFloat {
        bitmap.colorAt(x: Int(x * 2), y: bitmap.pixelsHigh - 1 - Int(y * 2))?.alphaComponent ?? -1
    }
}
