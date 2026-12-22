import AppKit

/// The menu bar glyph: the app icon's mark — an orb resting in a pane of Dock glass — in one color.
///
/// The glass is drawn with opacity rather than outlines. A solid or outlined pane turns the
/// silhouette into a bowler hat at 18 pt; a translucent one keeps the orb's full circle readable.
enum MenuBarIcon {
    static let size = NSSize(width: 18, height: 18)

    /// Edges sit on whole or half points so they stay crisp on Retina displays.
    private static let orb = CGRect(x: 4, y: 5, width: 10, height: 10)
    private static let pane = CGRect(x: 0.5, y: 3, width: 17, height: 4.5)
    /// The gap between the orb and the pane's top, which reads as the glass's lit edge.
    private static let litEdgeHeight: CGFloat = 0.5
    private static let glassOpacity: CGFloat = 0.42
    private static let submergedOrbOpacity: CGFloat = 0.82

    static func makeImage() -> NSImage {
        let image = NSImage(size: size, flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            draw(in: context, bounds: rect)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "OrbDock"
        return image
    }

    private static func draw(in context: CGContext, bounds: CGRect) {
        let waterline = pane.maxY + litEdgeHeight
        context.saveGState()
        context.clip(to: CGRect(x: bounds.minX, y: waterline, width: bounds.width, height: bounds.maxY - waterline))
        fill(orb, opacity: 1, in: context)
        context.restoreGState()

        context.saveGState()
        context.addPath(CGPath(roundedRect: pane, cornerWidth: pane.height / 2, cornerHeight: pane.height / 2, transform: nil))
        context.clip()
        context.setFillColor(gray: 0, alpha: glassOpacity)
        context.fill(pane)
        // Replace the glass under the orb instead of stacking on it, so each tone is exact.
        context.setBlendMode(.copy)
        fill(orb, opacity: submergedOrbOpacity, in: context)
        context.restoreGState()
    }

    private static func fill(_ circle: CGRect, opacity: CGFloat, in context: CGContext) {
        context.setFillColor(gray: 0, alpha: opacity)
        context.fillEllipse(in: circle)
    }
}
