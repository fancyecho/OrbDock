import AppKit
import Foundation

final class HapticsManager {
    static let shared = HapticsManager()

    private var lastHoverTime: Date = .distantPast

    private init() {}

    /// Subtle feedback when hovering across items (rate-limited so fast sweeps feel smooth, never buzzy).
    func hoverTick() {
        let level = OrbDockSettings.shared.hapticIntensity
        guard level == .balanced || level == .crisp else { return }

        let now = Date()
        let minInterval: TimeInterval = (level == .crisp) ? 0.045 : 0.075
        guard now.timeIntervalSince(lastHoverTime) >= minInterval else { return }
        lastHoverTime = now

        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }

    /// Feedback when expanding the launcher.
    func expand() {
        let level = OrbDockSettings.shared.hapticIntensity
        guard level == .crisp else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }

    /// Feedback when magnetically snapping onto or pulling off a screen edge during drag.
    func snap() {
        let level = OrbDockSettings.shared.hapticIntensity
        guard level != .off else { return }
        let pattern: NSHapticFeedbackManager.FeedbackPattern = (level == .crisp) ? .levelChange : .alignment
        NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
    }

    /// Feedback when clicking an app to launch/activate.
    func confirm() {
        let level = OrbDockSettings.shared.hapticIntensity
        guard level != .off else { return }
        let pattern: NSHapticFeedbackManager.FeedbackPattern = (level == .crisp) ? .levelChange : .alignment
        NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
    }
}
