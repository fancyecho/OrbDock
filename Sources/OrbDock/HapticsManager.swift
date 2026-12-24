import AppKit
import Foundation

final class HapticsManager {
    static let shared = HapticsManager()

    private var lastHoverTime: Date = .distantPast
    private var lastActionTime: Date = .distantPast
    /// A tile put down lies under the pointer, but one event is one tap: no hover tick follows
    /// this closely on the feedback for something the user did.
    private static let quietAfterAction: TimeInterval = 0.15

    private init() {}

    /// Subtle feedback when hovering across items (rate-limited so fast sweeps feel smooth, never buzzy).
    func hoverTick() {
        let level = OrbDockSettings.shared.hapticIntensity
        guard level == .balanced || level == .crisp else { return }

        let now = Date()
        let minInterval: TimeInterval = (level == .crisp) ? 0.045 : 0.075
        guard now.timeIntervalSince(lastHoverTime) >= minInterval,
              now.timeIntervalSince(lastActionTime) >= Self.quietAfterAction else { return }
        lastHoverTime = now

        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }

    /// Feedback when expanding the launcher.
    func expand() {
        let level = OrbDockSettings.shared.hapticIntensity
        guard level == .crisp else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }

    /// Feedback when a dragged tile finds another place, or something leaves the Dock.
    func snap() {
        let level = OrbDockSettings.shared.hapticIntensity
        guard level != .off else { return }
        let pattern: NSHapticFeedbackManager.FeedbackPattern = (level == .crisp) ? .levelChange : .alignment
        lastActionTime = Date()
        NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
    }

    /// Feedback when something is done: an app opened, a tile touching down in its place.
    func confirm() {
        let level = OrbDockSettings.shared.hapticIntensity
        guard level != .off else { return }
        let pattern: NSHapticFeedbackManager.FeedbackPattern = (level == .crisp) ? .levelChange : .alignment
        lastActionTime = Date()
        NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
    }
}
