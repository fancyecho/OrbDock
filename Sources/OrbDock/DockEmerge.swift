import AppKit
import SwiftUI

// MARK: - Geometry

/// The thin strip a hidden Dock leaves at the screen edge.
enum EdgeHintGeometry {
    static let length: CGFloat = 46
    static let thickness: CGFloat = 4
    /// How far the strip's centre sits from the screen edge.
    static let inset: CGFloat = 3.5

    /// Centre of the strip in panel coordinates.
    static func center(bar: CGRect, panel: CGSize, edge: DockEdge) -> CGPoint {
        switch edge {
        case .bottom: return CGPoint(x: bar.midX, y: panel.height - inset)
        case .left: return CGPoint(x: inset, y: bar.midY)
        case .right: return CGPoint(x: panel.width - inset, y: bar.midY)
        }
    }
}

/// How the bar's glass grows out of the edge strip and shrinks back into it.
enum DockEmergeGeometry {
    /// The collapsed glass is a touch thicker than the strip: Liquid Glass thinner than this
    /// renders as a smear rather than a drop.
    static let collapsedThickness: CGFloat = 5

    /// The glass while hidden, in the bar's own coordinates: a drop sitting where the edge strip
    /// is, so revealing reads as the strip swelling into the Dock.
    static func collapsedRect(bar: CGRect, panel: CGSize, edge: DockEdge) -> CGRect {
        let center = EdgeHintGeometry.center(bar: bar, panel: panel, edge: edge)
        let local = CGPoint(x: center.x - bar.minX, y: center.y - bar.minY)
        let size = edge.isVertical
            ? CGSize(width: collapsedThickness, height: EdgeHintGeometry.length)
            : CGSize(width: EdgeHintGeometry.length, height: collapsedThickness)
        return CGRect(x: local.x - size.width / 2, y: local.y - size.height / 2, width: size.width, height: size.height)
    }

    /// 0 for the tile at the middle of the bar, 1 for the tiles at its ends — the order in which
    /// icons surface as the glass spreads outward from the strip.
    static func spreadOrder(mainCenter: CGFloat, barLength: CGFloat) -> Double {
        guard barLength > 0 else { return 0 }
        let half = barLength / 2
        return Double(min(1, abs(mainCenter - half) / half))
    }
}

// MARK: - Shape

/// The bar's outline at any size: its corner radius follows its thickness, so the same shape
/// is a capsule-like drop when collapsed and the Dock's rounded bar when open.
struct DockBarShape: InsettableShape {
    static let radiusRatio: CGFloat = 0.42

    var insetAmount: CGFloat = 0

    func path(in rect: CGRect) -> Path {
        let radius = min(rect.width, rect.height) * Self.radiusRatio
        return RoundedRectangle(cornerRadius: max(0, radius - insetAmount), style: .continuous)
            .path(in: rect.insetBy(dx: insetAmount, dy: insetAmount))
    }

    func inset(by amount: CGFloat) -> DockBarShape {
        var shape = self
        shape.insetAmount += amount
        return shape
    }
}

// MARK: - Motion

enum DockEmergeMotion {
    /// A little overshoot, so the glass swells past its size and settles like liquid.
    static let grow = Animation.spring(response: 0.42, dampingFraction: 0.74)
    static let shrink = Animation.easeIn(duration: 0.2)

    static var reduceMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }
}

extension View {
    /// Surfaces a tile (or divider) as the glass spreads under it, and sinks it back toward the
    /// edge before the glass shrinks away.
    func dockEmerge(isShown: Bool, order: Double, edge: DockEdge) -> some View {
        modifier(DockEmergeModifier(isShown: isShown, order: order, edge: edge))
    }
}

private struct DockEmergeModifier: ViewModifier {
    let isShown: Bool
    let order: Double
    let edge: DockEdge

    func body(content: Content) -> some View {
        let still = DockEmergeMotion.reduceMotion
        content
            .scaleEffect(isShown || still ? 1 : 0.55, anchor: edgeAnchor)
            .offset(isShown || still ? .zero : sink)
            .opacity(isShown ? 1 : 0)
            .animation(animation(still: still), value: isShown)
    }

    private func animation(still: Bool) -> Animation {
        if still { return .easeInOut(duration: 0.2) }
        return isShown
            ? .spring(response: 0.36, dampingFraction: 0.72).delay(0.05 + order * 0.1)
            : .easeIn(duration: 0.11)
    }

    private var edgeAnchor: UnitPoint {
        switch edge {
        case .bottom: return .bottom
        case .left: return .leading
        case .right: return .trailing
        }
    }

    private var sink: CGSize {
        let distance: CGFloat = 12
        switch edge {
        case .bottom: return CGSize(width: 0, height: distance)
        case .left: return CGSize(width: -distance, height: 0)
        case .right: return CGSize(width: distance, height: 0)
        }
    }
}
