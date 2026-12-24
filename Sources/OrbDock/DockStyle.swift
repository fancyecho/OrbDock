import SwiftUI

/// The Dock's whole vocabulary of motion. Four springs, so everything moves like one material.
enum DockMotion {
    /// Keeps up with the pointer: magnification, hover, press.
    static let track = Animation.spring(response: 0.2, dampingFraction: 0.82)
    /// Finds its place without fuss: tiles making room, panels opening, a selection moving.
    static let settle = Animation.spring(settleSpring)
    /// The spring behind `settle`, for a tile's flight, which is computed frame by frame.
    static let settleSpring = Spring(response: 0.3, dampingRatio: 0.85)
    /// Glass on the move: swells a little past its size and comes to rest, like liquid.
    static let flow = Animation.spring(response: 0.38, dampingFraction: 0.75)
    /// How long something moving with `flow` takes to first reach its target: the moment of contact.
    static let flowContact: TimeInterval = 0.22
    /// A small thing arriving with some life in it: a badge, a drop target answering.
    static let pop = Animation.spring(response: 0.3, dampingFraction: 0.65)
}

/// Three sizes of text. Hierarchy comes from weight and tone before it comes from size.
enum DockTextSize: CGFloat {
    /// Labels under things, explanations, metadata.
    case caption = 11
    /// Everything that is read or operated.
    case body = 13
    /// The app's own name, once.
    case title = 22
}

extension Font {
    static func dock(_ size: DockTextSize, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size.rawValue, weight: weight)
    }
}

extension DockEdge {
    /// The side of anything on the Dock that rests against the screen edge: icons grow from it and
    /// panels unfold from it.
    var anchor: UnitPoint {
        switch self {
        case .bottom: return .bottom
        case .left: return .leading
        case .right: return .trailing
        }
    }
}
