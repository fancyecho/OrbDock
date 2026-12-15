import CoreGraphics
import Foundation

// MARK: - Edge Geometry

/// Describes the screen edge the Dock lives on, in global Cocoa coordinates (origin bottom-left).
struct EdgeGeometry: Equatable {
    static let tolerance: CGFloat = 1.5

    let edge: DockEdge
    let screenFrame: CGRect
    /// Range along the edge (x for bottom, y for left/right) where pushing reveals the Dock.
    let triggerSpan: ClosedRange<CGFloat>
    /// Frames of the other displays; an edge shared with a neighbouring display is not a hard edge.
    let otherScreenFrames: [CGRect]

    func isAtEdge(_ point: CGPoint) -> Bool {
        let t = Self.tolerance
        switch edge {
        case .bottom:
            return point.y <= screenFrame.minY + t && point.x >= screenFrame.minX && point.x <= screenFrame.maxX
        case .left:
            return point.x <= screenFrame.minX + t && point.y >= screenFrame.minY && point.y <= screenFrame.maxY
        case .right:
            return point.x >= screenFrame.maxX - t && point.y >= screenFrame.minY && point.y <= screenFrame.maxY
        }
    }

    func isInTriggerSpan(_ point: CGPoint) -> Bool {
        triggerSpan.contains(edge.isVertical ? point.y : point.x)
    }

    /// False where another display continues past this edge (the pointer would simply cross over).
    func isHardEdge(at point: CGPoint) -> Bool {
        let probe: CGPoint
        switch edge {
        case .bottom: probe = CGPoint(x: point.x, y: screenFrame.minY - 2)
        case .left: probe = CGPoint(x: screenFrame.minX - 2, y: point.y)
        case .right: probe = CGPoint(x: screenFrame.maxX + 2, y: point.y)
        }
        return !otherScreenFrames.contains { $0.contains(probe) }
    }

    /// Splits a pointer delta into travel into the edge and travel along it (magnitudes).
    func components(of delta: CGVector) -> (perpendicular: CGFloat, along: CGFloat) {
        edge.isVertical ? (abs(delta.dx), abs(delta.dy)) : (abs(delta.dy), abs(delta.dx))
    }
}

// MARK: - Edge Push Detection

/// Turns raw pointer motion at a screen edge into a "the user wants the Dock" signal.
///
/// The pointer is clamped at the edge, but mouse deltas keep reporting motion, so continued
/// travel into the edge is a clear expression of intent — unlike merely touching it on the
/// way to a scroll bar. During a file drag (no deltas available while another app owns the
/// drag) a short dwell at the edge counts too, so files can be dropped onto the Dock.
struct EdgePushDetector {
    var pushThreshold: CGFloat
    var dragDwell: TimeInterval = 0.3
    var idleReset: TimeInterval = 0.6

    private(set) var accumulated: CGFloat = 0
    private var lastPushTime: TimeInterval?
    private var arrivedAt: TimeInterval?

    init(pushThreshold: CGFloat) {
        self.pushThreshold = pushThreshold
    }

    mutating func reset() {
        accumulated = 0
        lastPushTime = nil
        arrivedAt = nil
    }

    /// - Returns: `true` once the user has expressed intent to reveal the Dock.
    mutating func feed(
        location: CGPoint,
        delta: CGVector?,
        time: TimeInterval,
        isDraggingContent: Bool,
        geometry: EdgeGeometry
    ) -> Bool {
        guard geometry.isAtEdge(location),
              geometry.isInTriggerSpan(location),
              geometry.isHardEdge(at: location) else {
            reset()
            return false
        }

        if arrivedAt == nil {
            arrivedAt = time
        }
        if pushThreshold <= 0 {
            return true
        }

        if let delta {
            let (perpendicular, along) = geometry.components(of: delta)
            if let lastPushTime, time - lastPushTime > idleReset {
                accumulated = 0
            }
            if perpendicular > 0, perpendicular * 2 >= along {
                accumulated += perpendicular
                lastPushTime = time
            } else if along > 0 {
                // Sliding along the edge is not a push; let stray jitter bleed away.
                accumulated = max(0, accumulated - along * 0.25)
            }
        }

        if accumulated >= pushThreshold {
            return true
        }
        if isDraggingContent, let arrivedAt, time - arrivedAt >= dragDwell {
            return true
        }
        return false
    }
}

// MARK: - Visibility Engine

enum VisibilityDecision: Equatable {
    case none
    case show
    case hide
}

/// Decides when the Dock shows and hides. Pure logic with injected time so every rule is testable.
///
/// The Dock hides on *intent to leave* rather than on geometry: a generous keep-zone around the
/// bar, a grace period after leaving it, an immediate hide when the user commits elsewhere
/// (clicking another window, typing), and a fast hide only when the pointer is flung far away.
final class DockVisibilityEngine {
    struct Config: Equatable {
        var policy: VisibilityPolicy
        var linger: TimeInterval
        /// Pointer speed away from the Dock (pt/s) treated as a decisive exit.
        var fastLeaveSpeed: CGFloat = 1400
        /// Distance from the keep-zone beyond which the user has clearly moved on.
        var farDistance: CGFloat = 260
        var decisiveLeaveDelay: TimeInterval = 0.12
        /// Delay before smart-hide yields to a window that moved over the Dock.
        var obstructionDelay: TimeInterval = 0.3
    }

    var config: Config {
        didSet { reconcilePinnedVisibility() }
    }

    private(set) var isShown: Bool = false
    private(set) var hideDeadline: TimeInterval?
    private(set) var isSummoned: Bool = false
    private(set) var isObstructed: Bool = false
    private(set) var isHeld: Bool = false

    private var hasEnteredSinceReveal = false
    private var lastDistance: (time: TimeInterval, distance: CGFloat)?
    private var lastKnownDistance: CGFloat = .infinity

    init(config: Config) {
        self.config = config
        isShown = isPinnedVisible
    }

    /// True when the policy keeps the Dock on screen regardless of the pointer.
    var isPinnedVisible: Bool {
        switch config.policy {
        case .alwaysShow: return true
        case .smartHide: return !isObstructed
        case .autoHide: return false
        }
    }

    private var canAutoHide: Bool {
        isShown && !isPinnedVisible && !isHeld
    }

    // MARK: Inputs

    /// The user pushed against the edge (or used the hotkey with `summoned`).
    func reveal(at now: TimeInterval, summoned: Bool = false) -> VisibilityDecision {
        if isShown {
            if summoned { isSummoned = true }
            return .none
        }
        isShown = true
        isSummoned = summoned
        hasEnteredSinceReveal = false
        hideDeadline = nil
        lastDistance = nil
        return .show
    }

    /// Feed the pointer's distance from the keep-zone (0 when inside it).
    func pointerMoved(distance: CGFloat, at now: TimeInterval) -> VisibilityDecision {
        defer {
            lastDistance = (now, distance)
            lastKnownDistance = distance
        }
        guard canAutoHide else {
            if isShown { hideDeadline = nil }
            return .none
        }
        if distance <= 0 {
            hasEnteredSinceReveal = true
            hideDeadline = nil
            return .none
        }
        if isSummoned && !hasEnteredSinceReveal {
            // Shown by hotkey away from the edge: wait for the pointer to come over.
            return .none
        }

        var candidate = now + config.linger
        if distance >= config.farDistance {
            candidate = now + config.decisiveLeaveDelay
        } else if let last = lastDistance, now > last.time, distance > last.distance {
            let speed = (distance - last.distance) / CGFloat(now - last.time)
            if speed >= config.fastLeaveSpeed {
                candidate = now + config.decisiveLeaveDelay
            }
        }
        hideDeadline = min(hideDeadline ?? .infinity, candidate)
        return .none
    }

    /// Call when `hideDeadline` passes.
    func tick(at now: TimeInterval) -> VisibilityDecision {
        guard let deadline = hideDeadline, now >= deadline else { return .none }
        hideDeadline = nil
        guard canAutoHide, lastKnownDistance > 0 else { return .none }
        return hide()
    }

    /// A click landed somewhere other than the Dock or its popovers.
    func outsideClick() -> VisibilityDecision {
        guard canAutoHide else { return .none }
        return hide()
    }

    /// The user started typing in another app.
    func typing() -> VisibilityDecision {
        guard canAutoHide else { return .none }
        return hide()
    }

    /// Hotkey: show the Dock where it lives, or put it away.
    func toggleSummon(at now: TimeInterval) -> VisibilityDecision {
        if config.policy == .alwaysShow { return .none }
        if isShown {
            guard !isPinnedVisible else { return .none }
            return hide()
        }
        return reveal(at: now, summoned: true)
    }

    func setObstructed(_ obstructed: Bool, at now: TimeInterval) -> VisibilityDecision {
        guard obstructed != isObstructed else { return .none }
        isObstructed = obstructed
        guard config.policy == .smartHide else { return .none }
        if !obstructed {
            hideDeadline = nil
            if !isShown {
                isShown = true
                isSummoned = false
                return .show
            }
            return .none
        }
        if isShown && !isHeld && lastKnownDistance > 0 && !isSummoned {
            hideDeadline = min(hideDeadline ?? .infinity, now + config.obstructionDelay)
        }
        return .none
    }

    /// Menus, popovers and drags hold the Dock open.
    func setHeld(_ held: Bool, at now: TimeInterval) -> VisibilityDecision {
        guard held != isHeld else { return .none }
        isHeld = held
        if held {
            hideDeadline = nil
        } else if canAutoHide && lastKnownDistance > 0 {
            hideDeadline = now + config.linger
        }
        return .none
    }

    /// Forces the Dock away (e.g. the user picked "hide" from a menu).
    func forceHide() -> VisibilityDecision {
        guard isShown, !isPinnedVisible else { return .none }
        return hide()
    }

    // MARK: Internals

    private func hide() -> VisibilityDecision {
        isShown = false
        isSummoned = false
        hideDeadline = nil
        hasEnteredSinceReveal = false
        return .hide
    }

    private func reconcilePinnedVisibility() {
        if isPinnedVisible {
            isShown = true
            hideDeadline = nil
        }
    }

    /// Applies a config change and reports whether visibility flipped.
    func updateConfig(_ newConfig: Config, at now: TimeInterval) -> VisibilityDecision {
        let wasShown = isShown
        config = newConfig
        if isShown && !isPinnedVisible && !isHeld && lastKnownDistance > 0 {
            hideDeadline = min(hideDeadline ?? .infinity, now + config.linger)
        }
        if isShown != wasShown {
            return isShown ? .show : .hide
        }
        return .none
    }
}
