import CoreGraphics

/// The native Dock's hover magnification: a smooth bump of scale around the pointer, with the
/// icons pushed apart so magnified neighbours never overlap and the bar stretches to fit.
///
/// Positions are measured along the bar ("main" axis) in bar coordinates.
struct DockMagnifier: Equatable {
    /// Extra scale right under the pointer: 0.22 makes the icon there 1.22× its size.
    let amount: CGFloat
    /// How far the bump reaches on either side of the pointer.
    let reach: CGFloat
    /// Pointer position along the bar, or nil while nothing is magnified.
    let pointer: CGFloat?

    static let none = DockMagnifier(amount: 0, reach: 1, pointer: nil)

    /// How many tiles the bump spans on each side of the pointer.
    static let reachInTiles: CGFloat = 2

    init(amount: CGFloat, reach: CGFloat, pointer: CGFloat?) {
        self.amount = max(0, amount)
        self.reach = max(reach, 1)
        self.pointer = amount > 0 ? pointer : nil
    }

    var isActive: Bool { pointer != nil }

    /// Scale of a tile centred at `position`.
    func scale(at position: CGFloat) -> CGFloat {
        guard let pointer else { return 1 }
        let distance = abs(position - pointer)
        guard distance < reach else { return 1 }
        let eased = (1 + cos(distance / reach * .pi)) / 2
        return 1 + amount * eased
    }

    /// How far a point at rest moves along the bar: all the growth between it and the pointer.
    /// The point under the pointer stays put, so what you aim at doesn't slide away; everything
    /// else shifts outward by exactly the room the magnified icons need.
    func displacement(at position: CGFloat) -> CGFloat {
        guard let pointer else { return 0 }
        let offset = min(max(position - pointer, -reach), reach)
        // ∫ (scale − 1) from the pointer to `position` for the cosine bump.
        return amount / 2 * (offset + reach / .pi * sin(offset / reach * .pi))
    }

    /// How far the bar's two ends move: the start (negative = outward) and the end (positive).
    func endExtension(length: CGFloat) -> (start: CGFloat, end: CGFloat) {
        (displacement(at: 0), displacement(at: length))
    }
}
