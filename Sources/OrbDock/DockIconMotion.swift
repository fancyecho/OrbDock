import AppKit
import SwiftUI

/// Repeating motions a Dock icon makes on its own: the hop of an app asking for attention, and
/// the gentle float of an app launching on the lake.
enum IconMotion: Equatable {
    /// Two hops (a big one, then a small one), then a rest — the native Dock's attention rhythm.
    case attention
    /// A slow rise and fall, like something settling on water while it loads.
    case float

    var period: TimeInterval {
        switch self {
        case .attention: return 1.6
        case .float: return 1.2
        }
    }

    /// How far toward the screen interior the icon is lifted at `time` into the motion, as a
    /// fraction of its size.
    func lift(at time: TimeInterval) -> CGFloat {
        let t = time.truncatingRemainder(dividingBy: period)
        switch self {
        case .attention:
            // Parabolic hops: 0–0.55 s up to 0.5×, 0.55–0.9 s up to 0.18×, then rest.
            if t < 0.55 { return Self.hop(t / 0.55) * 0.5 }
            if t < 0.9 { return Self.hop((t - 0.55) / 0.35) * 0.18 }
            return 0
        case .float:
            return CGFloat((1 - cos(t / period * 2 * .pi)) / 2) * 0.07
        }
    }

    /// When the motion is back at rest after `time`, so stopping never drops an icon mid-air.
    func nextRest(after time: TimeInterval) -> TimeInterval {
        let t = time.truncatingRemainder(dividingBy: period)
        switch self {
        case .attention:
            return t < 0.9 ? time + (0.9 - t) : time
        case .float:
            return time + (period - t)
        }
    }

    private static func hop(_ progress: Double) -> CGFloat {
        CGFloat(4 * progress * (1 - progress))
    }
}

extension View {
    /// Runs `motion` while `isActive`, finishing the hop in flight once it stops.
    func iconMotion(_ motion: IconMotion, isActive: Bool, size: CGFloat, edge: DockEdge) -> some View {
        modifier(IconMotionModifier(motion: motion, isActive: isActive, size: size, edge: edge))
    }
}

private struct IconMotionModifier: ViewModifier {
    let motion: IconMotion
    let isActive: Bool
    let size: CGFloat
    let edge: DockEdge

    @State private var startedAt: Date?

    func body(content: Content) -> some View {
        // The timeline only ticks while the motion runs, so a resting Dock costs nothing.
        TimelineView(.animation(paused: startedAt == nil)) { context in
            content.offset(offset(at: context.date))
        }
        .onChange(of: isActive, initial: true) { _, active in
            active ? start() : settle()
        }
    }

    private func offset(at date: Date) -> CGSize {
        guard let startedAt else { return .zero }
        let lift = motion.lift(at: date.timeIntervalSince(startedAt)) * size
        switch edge {
        case .bottom: return CGSize(width: 0, height: -lift)
        case .left: return CGSize(width: lift, height: 0)
        case .right: return CGSize(width: -lift, height: 0)
        }
    }

    private func start() {
        guard startedAt == nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        startedAt = Date()
    }

    private func settle() {
        guard let started = startedAt else { return }
        let elapsed = Date().timeIntervalSince(started)
        let rest = motion.nextRest(after: elapsed)
        guard rest > elapsed else {
            startedAt = nil
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + (rest - elapsed)) {
            if !isActive, startedAt == started {
                startedAt = nil
            }
        }
    }
}
