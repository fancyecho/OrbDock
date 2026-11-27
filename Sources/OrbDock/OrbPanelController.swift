import AppKit
import Combine
import SwiftUI

final class OrbPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// Shared exact geometry constants so Panel Frame and SwiftUI Views match to the exact subpixel.
enum PillMetrics {
    static let capsuleBreadth: CGFloat = 64        // Width of vertical pill / Height of horizontal pill
    static let capsulePadding: CGFloat = 10        // Top/bottom (or left/right) inset inside capsule
    static let dragHandleSlot: CGFloat = 16        // Subtle top/leading drag grip inside expanded pill
    static let itemMainExtent: CGFloat = 48        // Height (vertical) or Width (horizontal) per app tile
    static let itemSpacing: CGFloat = 4
    static let dividerSlot: CGFloat = 13           // Hairline divider + symmetric spacing
    static let bgButtonExtent: CGFloat = 38        // Circular background monitor button slot
    static let prefsButtonExtent: CGFloat = 34     // Circular preferences button slot
    static let controlsSpacing: CGFloat = 6

    // Generous transparent canvas around the glass so shadows & liquid glass refraction NEVER clip!
    static let shadowInset: CGFloat = 34
    static let tooltipCrossAllowance: CGFloat = 214
    static let tooltipHorizontalHeight: CGFloat = 48

    static func exactPillMainLength(pinnedCount: Int, transientCount: Int, showDragHandle: Bool) -> CGFloat {
        let totalApps = pinnedCount + transientCount
        let hasSplit = pinnedCount > 0 && transientCount > 0

        var length: CGFloat = capsulePadding * 2
        if showDragHandle {
            length += dragHandleSlot
        }
        if totalApps > 0 {
            length += CGFloat(totalApps) * itemMainExtent
            length += CGFloat(max(totalApps - 1, 0)) * itemSpacing
        }
        if hasSplit {
            length += dividerSlot
        }
        length += dividerSlot + bgButtonExtent + controlsSpacing + prefsButtonExtent
        return length
    }

    static func targetOffsetFromStart(
        target: HoverTarget,
        pinnedCount: Int,
        transientCount: Int,
        showDragHandle: Bool
    ) -> CGFloat {
        let hasSplit = pinnedCount > 0 && transientCount > 0
        let handleOffset: CGFloat = showDragHandle ? dragHandleSlot : 0

        func appCenter(at flatIdx: Int) -> CGFloat {
            var y = capsulePadding + handleOffset + CGFloat(flatIdx) * (itemMainExtent + itemSpacing) + itemMainExtent / 2
            if hasSplit && flatIdx >= pinnedCount {
                y += dividerSlot
            }
            return y
        }

        let totalApps = pinnedCount + transientCount
        var afterApps = capsulePadding + handleOffset
        if totalApps > 0 {
            afterApps += CGFloat(totalApps) * itemMainExtent + CGFloat(max(totalApps - 1, 0)) * itemSpacing
        }
        if hasSplit {
            afterApps += dividerSlot
        }

        switch target {
        case .dragHandle:
            return capsulePadding + dragHandleSlot / 2
        case .app(_, let index):
            return appCenter(at: index)
        case .backgroundMonitor:
            return afterApps + dividerSlot + bgButtonExtent / 2
        case .preferences:
            return afterApps + dividerSlot + bgButtonExtent + controlsSpacing + prefsButtonExtent / 2
        }
    }
}

final class OrbPanelController: ObservableObject {
    @Published var isExpanded: Bool = false
    /// Tracks whether the NSPanel is currently sized/positioned for an expanded launcher
    /// (including during the expand/collapse animations). `CollapsedOrbView` is only rendered
    /// when this is `false`, preventing the resting edge sliver from ever flashing inside the
    /// expanded or radial panel bounds.
    @Published var isPanelInExpandedBounds: Bool = false
    @Published var isHoveredCollapsed: Bool = false
    @Published var isDragging: Bool = false
    @Published var isTemporarySummon: Bool = false
    @Published var hoverTarget: HoverTarget? = nil

    var hoveredItem: DockItem? {
        if case .app(let item, _) = hoverTarget { return item }
        return nil
    }

    var hoveredItemIndex: Int? {
        if case .app(_, let index) = hoverTarget { return index }
        return nil
    }

    let settings: OrbDockSettings
    let appManager: AppManager
    var onOpenPreferences: (() -> Void)?

    private var panel: OrbPanel!
    private var hostingView: NSHostingView<OrbRootView>!
    private var cancellables = Set<AnyCancellable>()

    private var hoverExpandTimer: Timer?
    private var leaveCollapseTimer: Timer?
    private var collapseWorkItem: DispatchWorkItem?
    private var globalClickMonitor: Any?
    private var globalMouseMoveMonitor: Any?
    private var localMouseMoveMonitor: Any?
    private var screenParametersObserver: NSObjectProtocol?
    private var isContextMenuOpen: Bool = false

    // Stored anchor point in screen coordinates (center of the visible resting pill/orb)
    private var restingAnchor: CGPoint = .zero
    private var dragStartMouse: CGPoint = .zero
    private var dragStartAnchor: CGPoint = .zero

    // Generous transparent frames when collapsed so Liquid Glass glow never clips at window bounds
    private let orbPanelSize: CGFloat = 82
    private let edgePanelBreadth: CGFloat = 36
    private let edgePanelLength: CGFloat = 116
    private let snapThreshold: CGFloat = 28

    // Tracks actual visible glass frame in screen coords for crisp exit detection
    private var visibleExpandedGlassRect: CGRect = .zero

    init(settings: OrbDockSettings = .shared, appManager: AppManager = .shared) {
        self.settings = settings
        self.appManager = appManager
        setupPanel()
        restoreOrInitAnchor()
        bindSettings()
        observeScreenChanges()
        applyCollapsedFrame(animated: false)
        updateVisibilityForRestingMode()
    }

    deinit {
        stopExpandedMonitors()
        hoverExpandTimer?.invalidate()
        collapseWorkItem?.cancel()
        if let screenParametersObserver {
            NotificationCenter.default.removeObserver(screenParametersObserver)
        }
    }

    private func observeScreenChanges() {
        screenParametersObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.handleScreenParametersChanged()
        }
    }

    private func handleScreenParametersChanged() {
        guard let screen = activeScreen(near: restingAnchor) else { return }
        if settings.restingMode == .autoMagnetic && settings.snapEdge != .none {
            restingAnchor = snappedAnchor(for: restingAnchor, edge: settings.snapEdge, in: screen.visibleFrame)
        } else {
            restingAnchor = clampedFloatingAnchor(restingAnchor)
        }
        persistAnchor()
        if isExpanded || isPanelInExpandedBounds {
            repositionExpandedPanel(animated: false)
        } else {
            applyCollapsedFrame(animated: false)
        }
    }

    // MARK: - Resolved Adaptive Layout & Transition Anchor

    var effectiveSnapEdge: SnapEdge {
        if settings.restingMode == .autoMagnetic {
            return settings.snapEdge
        }
        return .none
    }

    var resolvedLayout: ResolvedLayout {
        switch settings.layoutMode {
        case .autoAdaptive:
            if !isTemporarySummon && effectiveSnapEdge != .none {
                return .compactPill
            }
            return .radial
        case .radial:
            return .radial
        case .compactPill:
            return .compactPill
        }
    }

    var expansionAnchor: UnitPoint {
        if isTemporarySummon { return .center }
        switch effectiveSnapEdge {
        case .left: return .leading
        case .right: return .trailing
        case .bottom: return .bottom
        case .none: return .center
        }
    }

    var isVerticalPill: Bool {
        if isTemporarySummon { return false }
        if settings.restingMode == .autoMagnetic {
            return settings.snapEdge == .left || settings.snapEdge == .right
        }
        return false
    }

    // MARK: - Panel Setup

    private func setupPanel() {
        panel = OrbPanel(
            contentRect: NSRect(x: 0, y: 0, width: orbPanelSize, height: orbPanelSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = false
        panel.collectionBehavior = [
            .canJoinAllSpaces,
            .fullScreenAuxiliary,
            .stationary,
            .ignoresCycle
        ]

        let rootView = OrbRootView(controller: self, settings: settings, appManager: appManager)
        hostingView = NSHostingView(rootView: rootView)
        hostingView.wantsLayer = true
        hostingView.layer?.backgroundColor = NSColor.clear.cgColor
        panel.contentView = hostingView
    }

    private func bindSettings() {
        settings.$layoutMode
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self, self.isExpanded else { return }
                self.repositionExpandedPanel(animated: true)
            }
            .store(in: &cancellables)

        settings.$maxVisibleTransient
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self, self.isExpanded else { return }
                self.repositionExpandedPanel(animated: true)
            }
            .store(in: &cancellables)

        settings.$restingMode
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] mode in
                guard let self else { return }
                if mode == .floatingOrbOnly && self.settings.snapEdge != .none {
                    self.settings.snapEdge = .none
                    self.restingAnchor = self.clampedFloatingAnchor(self.restingAnchor)
                    self.persistAnchor()
                }
                if !self.isExpanded && !self.isPanelInExpandedBounds {
                    self.applyCollapsedFrame(animated: true)
                    self.updateVisibilityForRestingMode()
                }
            }
            .store(in: &cancellables)

        appManager.$pinnedItems
            .combineLatest(appManager.$runningOnlyItems, appManager.$userBackgroundItems)
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _, _, _ in
                guard let self, self.isExpanded else { return }
                self.repositionExpandedPanel(animated: true)
            }
            .store(in: &cancellables)
    }

    // MARK: - Anchor & Exact Geometry (Zero Shadow Clipping, Zero Empty Tail)

    private func activeScreen(near point: CGPoint? = nil) -> NSScreen? {
        if let point, let match = NSScreen.screens.first(where: { $0.frame.contains(point) }) {
            return match
        }
        return NSScreen.main ?? NSScreen.screens.first
    }

    private func restoreOrInitAnchor() {
        guard let screen = activeScreen() else { return }
        let vf = screen.visibleFrame
        if settings.hasSavedAnchor {
            let candidate = CGPoint(x: settings.savedAnchorX, y: settings.savedAnchorY)
            if settings.restingMode == .autoMagnetic && settings.snapEdge != .none {
                let targetVF = activeScreen(near: candidate)?.visibleFrame ?? vf
                restingAnchor = snappedAnchor(for: candidate, edge: settings.snapEdge, in: targetVF)
            } else {
                restingAnchor = clampedFloatingAnchor(candidate)
            }
        } else {
            settings.snapEdge = .right
            restingAnchor = CGPoint(x: vf.maxX - edgePanelBreadth / 2, y: vf.midY)
            persistAnchor()
        }
    }

    private func persistAnchor() {
        settings.savedAnchorX = Double(restingAnchor.x)
        settings.savedAnchorY = Double(restingAnchor.y)
        settings.hasSavedAnchor = true
    }

    private func clampedFloatingAnchor(_ point: CGPoint) -> CGPoint {
        guard let vf = activeScreen(near: point)?.visibleFrame else { return point }
        let pad: CGFloat = 28
        let x = min(max(point.x, vf.minX + pad), vf.maxX - pad)
        let y = min(max(point.y, vf.minY + pad), vf.maxY - pad)
        return CGPoint(x: x, y: y)
    }

    private func snappedAnchor(for point: CGPoint, edge: SnapEdge, in vf: CGRect) -> CGPoint {
        switch edge {
        case .left:
            let y = min(max(point.y, vf.minY + edgePanelLength / 2 + 8), vf.maxY - edgePanelLength / 2 - 8)
            return CGPoint(x: vf.minX + edgePanelBreadth / 2, y: y)
        case .right:
            let y = min(max(point.y, vf.minY + edgePanelLength / 2 + 8), vf.maxY - edgePanelLength / 2 - 8)
            return CGPoint(x: vf.maxX - edgePanelBreadth / 2, y: y)
        case .bottom:
            let x = min(max(point.x, vf.minX + edgePanelLength / 2 + 8), vf.maxX - edgePanelLength / 2 - 8)
            return CGPoint(x: x, y: vf.minY + edgePanelBreadth / 2)
        case .none:
            return clampedFloatingAnchor(point)
        }
    }

    func collapsedSize() -> CGSize {
        switch effectiveSnapEdge {
        case .left, .right:
            return CGSize(width: edgePanelBreadth, height: edgePanelLength)
        case .bottom:
            return CGSize(width: edgePanelLength, height: edgePanelBreadth)
        case .none:
            return CGSize(width: orbPanelSize, height: orbPanelSize)
        }
    }

    var showPillDragHandle: Bool {
        !isTemporarySummon && settings.restingMode != .hotkeyOnly
    }

    var pillNeedsScroll: Bool {
        let visibleTransient = appManager.visibleRunningOnlyItems
        let exact = PillMetrics.exactPillMainLength(
            pinnedCount: appManager.pinnedItems.count,
            transientCount: visibleTransient.count,
            showDragHandle: showPillDragHandle
        )
        return exact > maxPillMainLength
    }

    var maxPillMainLength: CGFloat {
        guard let vf = activeScreen(near: restingAnchor)?.visibleFrame else {
            return isVerticalPill ? 700 : 1000
        }
        return isVerticalPill ? (vf.height - 96) : (vf.width - 110)
    }

    var currentPillMainLength: CGFloat {
        let visibleTransient = appManager.visibleRunningOnlyItems
        let exact = PillMetrics.exactPillMainLength(
            pinnedCount: appManager.pinnedItems.count,
            transientCount: visibleTransient.count,
            showDragHandle: showPillDragHandle
        )
        return min(exact, maxPillMainLength)
    }

    func expandedPanelSize() -> CGSize {
        let shadow = PillMetrics.shadowInset
        switch resolvedLayout {
        case .radial:
            let metrics = RadialLayoutMetrics.compute(
                pinnedCount: appManager.pinnedItems.count,
                runningOnlyCount: appManager.visibleRunningOnlyItems.count
            )
            let dim = metrics.totalDiameter + shadow * 2
            return CGSize(width: dim, height: dim)

        case .compactPill:
            let pillLen = currentPillMainLength
            if isVerticalPill {
                let width = shadow + PillMetrics.tooltipCrossAllowance + 12 + PillMetrics.capsuleBreadth + shadow
                let height = pillLen + shadow * 2
                return CGSize(width: width, height: height)
            } else {
                let width = pillLen + shadow * 2
                let height = shadow + PillMetrics.tooltipHorizontalHeight + PillMetrics.capsuleBreadth + shadow
                return CGSize(width: width, height: height)
            }
        }
    }

    private func computeExpandedFrame(around anchor: CGPoint) -> CGRect {
        let size = expandedPanelSize()
        let vf = activeScreen(near: anchor)?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let shadow = PillMetrics.shadowInset
        let edgeVisualGap: CGFloat = 10 // Crisp 10pt visual breathing gap between glass capsule and screen edge

        var originX: CGFloat
        var originY: CGFloat

        if resolvedLayout == .compactPill && !isTemporarySummon {
            switch effectiveSnapEdge {
            case .right:
                // Position so the visible right edge of the glass capsule sits exactly 10pt inside vf.maxX
                // Note: the invisible right shadow canvas extends cleanly to/past vf.maxX without clipping!
                originX = vf.maxX - (size.width - shadow) - edgeVisualGap
                originY = anchor.y - size.height / 2
                // Clamp visible capsule inside vertical screen bounds
                originY = min(max(originY, vf.minY - shadow + 12), vf.maxY - size.height + shadow - 12)

            case .left:
                originX = vf.minX - shadow + edgeVisualGap
                originY = anchor.y - size.height / 2
                originY = min(max(originY, vf.minY - shadow + 12), vf.maxY - size.height + shadow - 12)

            case .bottom:
                originX = anchor.x - size.width / 2
                originX = min(max(originX, vf.minX - shadow + 12), vf.maxX - size.width + shadow - 12)
                originY = vf.minY - shadow + edgeVisualGap

            case .none:
                originX = anchor.x - size.width / 2
                originY = anchor.y - size.height / 2
                originX = min(max(originX, vf.minX - shadow + 12), vf.maxX - size.width + shadow - 12)
                originY = min(max(originY, vf.minY - shadow + 12), vf.maxY - size.height + shadow - 12)
            }
        } else {
            originX = anchor.x - size.width / 2
            originY = anchor.y - size.height / 2
            originX = min(max(originX, vf.minX - shadow + 14), vf.maxX - size.width + shadow - 14)
            originY = min(max(originY, vf.minY - shadow + 14), vf.maxY - size.height + shadow - 14)
        }

        let frame = CGRect(x: round(originX), y: round(originY), width: round(size.width), height: round(size.height))

        // Record exact visible glass bounding rect in screen coords for razor-accurate mouse exit detection
        if resolvedLayout == .radial {
            visibleExpandedGlassRect = frame.insetBy(dx: shadow, dy: shadow)
        } else if isVerticalPill {
            let pillH = currentPillMainLength
            let pillX = effectiveSnapEdge == .left
                ? (frame.minX + shadow)
                : (frame.maxX - shadow - PillMetrics.capsuleBreadth)
            visibleExpandedGlassRect = CGRect(x: pillX, y: frame.minY + shadow, width: PillMetrics.capsuleBreadth, height: pillH)
        } else {
            let pillW = currentPillMainLength
            visibleExpandedGlassRect = CGRect(x: frame.minX + shadow, y: frame.minY + shadow, width: pillW, height: PillMetrics.capsuleBreadth)
        }

        return frame
    }

    private func applyCollapsedFrame(animated: Bool, display: Bool = true) {
        let size = collapsedSize()
        let frame = CGRect(
            x: round(restingAnchor.x - size.width / 2),
            y: round(restingAnchor.y - size.height / 2),
            width: size.width,
            height: size.height
        )
        panel.setFrame(frame, display: display, animate: animated)
    }

    private func repositionExpandedPanel(animated: Bool) {
        let anchor = isTemporarySummon ? CGPoint(x: panel.frame.midX, y: panel.frame.midY) : restingAnchor
        let frame = computeExpandedFrame(around: anchor)
        panel.setFrame(frame, display: true, animate: animated)
    }

    private func updateVisibilityForRestingMode() {
        if settings.restingMode == .hotkeyOnly && !isExpanded && !isPanelInExpandedBounds {
            panel.orderOut(nil)
        } else {
            panel.orderFrontRegardless()
        }
    }

    // MARK: - Expand / Collapse / Summon

    func expand(at customAnchor: CGPoint? = nil, temporarySummon: Bool = false) {
        hoverExpandTimer?.invalidate()
        hoverExpandTimer = nil
        collapseWorkItem?.cancel()
        collapseWorkItem = nil

        if isExpanded && !temporarySummon { return }
        let wasAlreadyExpanded = isExpanded

        appManager.refresh()
        leaveCollapseTimer?.invalidate()
        leaveCollapseTimer = nil

        // 1) Synchronously tear down CollapsedOrbView BEFORE resizing/moving the panel,
        //    so the resting edge sliver NEVER flashes inside the expanded or radial bounds.
        var noAnim = Transaction()
        noAnim.disablesAnimations = true
        withTransaction(noAnim) {
            isPanelInExpandedBounds = true
            isTemporarySummon = temporarySummon
            hoverTarget = nil
            if wasAlreadyExpanded {
                isExpanded = false
            }
        }

        let anchor = customAnchor ?? restingAnchor
        let targetFrame = computeExpandedFrame(around: anchor)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hostingView.layoutSubtreeIfNeeded()
        panel.setFrame(targetFrame, display: true, animate: false)
        CATransaction.commit()

        panel.orderFrontRegardless()
        HapticsManager.shared.expand()

        let triggerExpandAnimation = { [weak self] in
            guard let self, self.isPanelInExpandedBounds else { return }
            withAnimation(.spring(response: 0.25, dampingFraction: 0.84)) {
                self.isExpanded = true
            }
        }
        if wasAlreadyExpanded {
            DispatchQueue.main.async(execute: triggerExpandAnimation)
        } else {
            triggerExpandAnimation()
        }

        startExpandedMonitors()
    }

    func collapse() {
        hoverExpandTimer?.invalidate()
        hoverExpandTimer = nil
        collapseWorkItem?.cancel()
        collapseWorkItem = nil
        stopExpandedMonitors()

        guard isExpanded else {
            if isPanelInExpandedBounds {
                finishCollapseToRestingState()
            } else {
                updateVisibilityForRestingMode()
            }
            return
        }

        hoverTarget = nil

        // Keep `isPanelInExpandedBounds == true` throughout the 0.14s fade-out so
        // `CollapsedOrbView` is NEVER mounted inside the expanded/radial panel bounds.
        withAnimation(.easeIn(duration: 0.14)) {
            isExpanded = false
        }

        let workItem = DispatchWorkItem { [weak self] in
            guard let self, !self.isExpanded else { return }
            self.collapseWorkItem = nil
            self.finishCollapseToRestingState()
        }
        collapseWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16, execute: workItem)
    }

    private func finishCollapseToRestingState() {
        isTemporarySummon = false
        isHoveredCollapsed = false

        if settings.restingMode == .hotkeyOnly {
            panel.orderOut(nil)
            var noAnim = Transaction()
            noAnim.disablesAnimations = true
            withTransaction(noAnim) {
                isPanelInExpandedBounds = false
            }
        } else {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            hostingView.layoutSubtreeIfNeeded()
            applyCollapsedFrame(animated: false, display: true)
            CATransaction.commit()

            panel.orderFrontRegardless()
            withAnimation(.easeOut(duration: 0.12)) {
                isPanelInExpandedBounds = false
            }
        }
    }

    func summonAtCursor() {
        if isExpanded && isTemporarySummon {
            collapse()
            return
        }
        let mouse = NSEvent.mouseLocation
        expand(at: mouse, temporarySummon: true)
    }

    func setHoverTarget(_ target: HoverTarget?) {
        guard hoverTarget != target else { return }
        if target != nil {
            HapticsManager.shared.hoverTick()
        }
        withAnimation(.spring(response: 0.20, dampingFraction: 0.82)) {
            hoverTarget = target
        }
    }

    // MARK: - Collapsed Orb Hover & Drag

    func handleCollapsedMouseEntered() {
        guard !isExpanded, !isDragging else { return }
        withAnimation(.spring(response: 0.22, dampingFraction: 0.78)) {
            isHoveredCollapsed = true
        }

        guard settings.triggerMode == .hoverAndClick else { return }

        hoverExpandTimer?.invalidate()
        let delay = max(0.0, Double(settings.hoverDelayMs) / 1000.0)
        if delay <= 0.01 {
            expand(temporarySummon: false)
        } else {
            hoverExpandTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
                guard let self, self.isHoveredCollapsed, !self.isDragging, !self.isExpanded else { return }
                self.expand(temporarySummon: false)
            }
        }
    }

    func handleCollapsedMouseExited() {
        hoverExpandTimer?.invalidate()
        hoverExpandTimer = nil
        if !isDragging {
            withAnimation(.easeOut(duration: 0.18)) {
                isHoveredCollapsed = false
            }
        }
    }

    /// Runs a 120Hz AppKit event-tracking drag loop initiated from an expanded view's drag handle.
    /// Never drops drag events even as SwiftUI morphs from expanded launcher back to collapsed orb/pill.
    func runExpandedDragSession() {
        hoverExpandTimer?.invalidate()
        hoverExpandTimer = nil

        let startMouse = NSEvent.mouseLocation
        var startedDragging = false

        while true {
            guard let event = NSApp.nextEvent(
                matching: [.leftMouseDragged, .leftMouseUp],
                until: .distantFuture,
                inMode: .eventTracking,
                dequeue: true
            ) else { break }

            if event.type == .leftMouseUp {
                if startedDragging {
                    isDragging = false
                    isHoveredCollapsed = false
                    persistAnchor()
                    applyCollapsedFrame(animated: false)
                }
                break
            }

            if event.type == .leftMouseDragged {
                let currentMouse = NSEvent.mouseLocation
                if !startedDragging {
                    if hypot(currentMouse.x - startMouse.x, currentMouse.y - startMouse.y) < 3 {
                        continue
                    }
                    startedDragging = true
                    collapseWorkItem?.cancel()
                    collapseWorkItem = nil
                    stopExpandedMonitors()

                    var noAnim = Transaction()
                    noAnim.disablesAnimations = true
                    withTransaction(noAnim) {
                        isTemporarySummon = false
                        hoverTarget = nil
                        isHoveredCollapsed = true
                        isDragging = true
                        isExpanded = false
                        isPanelInExpandedBounds = true
                    }

                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    hostingView.layoutSubtreeIfNeeded()
                    restingAnchor = clampedFloatingAnchor(currentMouse)
                    dragStartMouse = currentMouse
                    dragStartAnchor = restingAnchor
                    if settings.restingMode == .autoMagnetic && settings.snapEdge != .none {
                        settings.snapEdge = .none
                    }
                    applyCollapsedFrame(animated: false, display: true)
                    CATransaction.commit()

                    withTransaction(noAnim) {
                        isPanelInExpandedBounds = false
                    }
                    HapticsManager.shared.snap()
                } else {
                    continueDrag()
                }
            }
        }
    }

    func beginDrag() {
        hoverExpandTimer?.invalidate()
        hoverExpandTimer = nil
        dragStartMouse = NSEvent.mouseLocation
        dragStartAnchor = restingAnchor
        isDragging = false
    }

    func continueDrag() {
        let currentMouse = NSEvent.mouseLocation
        let dx = currentMouse.x - dragStartMouse.x
        let dy = currentMouse.y - dragStartMouse.y
        if !isDragging && hypot(dx, dy) < 4 {
            return
        }
        isDragging = true
        hoverExpandTimer?.invalidate()

        let rawAnchor = CGPoint(x: dragStartAnchor.x + dx, y: dragStartAnchor.y + dy)
        guard let vf = activeScreen(near: currentMouse)?.visibleFrame else { return }
        let previousEdge = settings.snapEdge
        let nextEdge: SnapEdge

        if settings.restingMode == .autoMagnetic {
            if rawAnchor.x - vf.minX <= snapThreshold {
                nextEdge = .left
                restingAnchor = snappedAnchor(for: rawAnchor, edge: .left, in: vf)
            } else if vf.maxX - rawAnchor.x <= snapThreshold {
                nextEdge = .right
                restingAnchor = snappedAnchor(for: rawAnchor, edge: .right, in: vf)
            } else if rawAnchor.y - vf.minY <= snapThreshold {
                nextEdge = .bottom
                restingAnchor = snappedAnchor(for: rawAnchor, edge: .bottom, in: vf)
            } else {
                nextEdge = .none
                restingAnchor = clampedFloatingAnchor(rawAnchor)
            }
        } else {
            nextEdge = .none
            restingAnchor = clampedFloatingAnchor(rawAnchor)
        }

        if previousEdge != nextEdge {
            settings.snapEdge = nextEdge
            HapticsManager.shared.snap()
        }

        applyCollapsedFrame(animated: false)
    }

    func endDrag() {
        if isDragging {
            isDragging = false
            persistAnchor()
            applyCollapsedFrame(animated: false)
        } else {
            expand(temporarySummon: false)
        }
    }

    // MARK: - Expanded Dismissal Monitors

    private func startExpandedMonitors() {
        stopExpandedMonitors()

        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard let self, self.isExpanded, !self.isContextMenuOpen else { return }
            let loc = NSEvent.mouseLocation
            if !self.visibleExpandedGlassRect.insetBy(dx: -16, dy: -16).contains(loc) {
                DispatchQueue.main.async {
                    self.collapse()
                }
            }
        }

        globalMouseMoveMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged, .rightMouseDragged]) { [weak self] _ in
            DispatchQueue.main.async {
                self?.evaluateCursorPositionForAutoCollapse()
            }
        }

        localMouseMoveMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged, .rightMouseDragged]) { [weak self] event in
            self?.evaluateCursorPositionForAutoCollapse()
            return event
        }
    }

    private func stopExpandedMonitors() {
        leaveCollapseTimer?.invalidate()
        leaveCollapseTimer = nil
        if let monitor = globalClickMonitor {
            NSEvent.removeMonitor(monitor)
            globalClickMonitor = nil
        }
        if let monitor = globalMouseMoveMonitor {
            NSEvent.removeMonitor(monitor)
            globalMouseMoveMonitor = nil
        }
        if let monitor = localMouseMoveMonitor {
            NSEvent.removeMonitor(monitor)
            localMouseMoveMonitor = nil
        }
    }

    private func evaluateCursorPositionForAutoCollapse() {
        guard isExpanded, !isContextMenuOpen else {
            leaveCollapseTimer?.invalidate()
            leaveCollapseTimer = nil
            return
        }

        let mouse = NSEvent.mouseLocation
        let isInside: Bool
        if resolvedLayout == .radial {
            let center = CGPoint(x: visibleExpandedGlassRect.midX, y: visibleExpandedGlassRect.midY)
            let radius = visibleExpandedGlassRect.width / 2 + 28
            isInside = hypot(mouse.x - center.x, mouse.y - center.y) <= radius
        } else {
            isInside = visibleExpandedGlassRect.insetBy(dx: -26, dy: -24).contains(mouse)
        }

        if isInside {
            leaveCollapseTimer?.invalidate()
            leaveCollapseTimer = nil
        } else if leaveCollapseTimer == nil {
            leaveCollapseTimer = Timer.scheduledTimer(withTimeInterval: 0.22, repeats: false) { [weak self] _ in
                guard let self else { return }
                self.leaveCollapseTimer = nil
                guard self.isExpanded, !self.isContextMenuOpen else { return }
                let nowMouse = NSEvent.mouseLocation
                let stillInside: Bool
                if self.resolvedLayout == .radial {
                    let center = CGPoint(x: self.visibleExpandedGlassRect.midX, y: self.visibleExpandedGlassRect.midY)
                    let radius = self.visibleExpandedGlassRect.width / 2 + 28
                    stillInside = hypot(nowMouse.x - center.x, nowMouse.y - center.y) <= radius
                } else {
                    stillInside = self.visibleExpandedGlassRect.insetBy(dx: -26, dy: -24).contains(nowMouse)
                }
                if !stillInside {
                    self.collapse()
                }
            }
        }
    }

    // MARK: - App Actions & Native Menus

    func handleAppLeftClick(_ item: DockItem, event: NSEvent? = nil) {
        HapticsManager.shared.confirm()
        let mods = event?.modifierFlags ?? NSEvent.modifierFlags
        appManager.activateOrLaunch(item, modifiers: mods)
        collapse()
    }

    func openPreferences() {
        collapse()
        onOpenPreferences?()
    }

    func showOverflowAndBackgroundMenu(event: NSEvent, in view: NSView) {
        isContextMenuOpen = true
        leaveCollapseTimer?.invalidate()
        leaveCollapseTimer = nil
        appManager.refresh()

        let menu = NSMenu(title: "后台与更多运行中")

        let overflow = appManager.overflowRunningOnlyItems
        if !overflow.isEmpty {
            let header = NSMenuItem(title: "其他运行中的窗口应用（\(overflow.count)）", action: nil, keyEquivalent: "")
            header.isEnabled = false
            menu.addItem(header)

            for item in overflow {
                menu.addItem(makeInteractiveAppMenuItem(for: item, subtitleTag: nil))
            }
            menu.addItem(.separator())
        }

        let pinnedBg = appManager.pinnedItems.filter { $0.isRunning && $0.isBackgroundOnly }
        let bgApps = appManager.userBackgroundItems
        let totalBg = pinnedBg.count + bgApps.count

        let bgHeader = NSMenuItem(
            title: totalBg == 0
                ? "后台 / 菜单栏运行中（暂无用户后台应用）"
                : "后台 / 菜单栏运行中（\(totalBg) · 可固定持续监控）",
            action: nil,
            keyEquivalent: ""
        )
        bgHeader.isEnabled = false
        menu.addItem(bgHeader)

        for item in pinnedBg {
            menu.addItem(makeInteractiveAppMenuItem(for: item, subtitleTag: "后台运行中 · 已固定"))
        }
        for item in bgApps {
            menu.addItem(makeInteractiveAppMenuItem(for: item, subtitleTag: "后台运行中"))
        }

        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: "添加指定应用到固定监控…") { [weak self] in
            self?.collapse()
            self?.appManager.promptAndPinApp()
        })
        menu.addItem(ClosureMenuItem(title: "打开 OrbDock 偏好设置…") { [weak self] in
            self?.openPreferences()
        })

        NSMenu.popUpContextMenu(menu, with: event, for: view)
        isContextMenuOpen = false
    }

    private func makeInteractiveAppMenuItem(for item: DockItem, subtitleTag: String?) -> NSMenuItem {
        let title = subtitleTag != nil ? "\(item.name)  ·  \(subtitleTag!)" : item.name
        let menuItem = ClosureMenuItem(title: title) { [weak self] in
            self?.handleAppLeftClick(item)
        }
        let iconCopy = item.icon.copy() as? NSImage ?? item.icon
        iconCopy.size = NSSize(width: 18, height: 18)
        menuItem.image = iconCopy

        let sub = NSMenu()
        sub.addItem(ClosureMenuItem(title: item.isBackgroundOnly ? "打开 / 唤起窗口" : "切换到此应用") { [weak self] in
            self?.handleAppLeftClick(item)
        })
        sub.addItem(ClosureMenuItem(title: item.isPinned ? "取消固定" : "固定到 OrbDock（持续监控）") { [weak self] in
            self?.appManager.togglePin(item)
        })
        sub.addItem(ClosureMenuItem(title: "在访达中显示") { [weak self] in
            self?.appManager.revealInFinder(item)
            self?.collapse()
        })
        sub.addItem(.separator())
        sub.addItem(ClosureMenuItem(title: "退出 \(item.name)") { [weak self] in
            self?.appManager.quitApp(item, force: false)
        })
        sub.addItem(ClosureMenuItem(title: "强制退出") { [weak self] in
            self?.appManager.quitApp(item, force: true)
        })
        menuItem.submenu = sub
        return menuItem
    }

    func showAppContextMenu(for item: DockItem, event: NSEvent, in view: NSView) {
        isContextMenuOpen = true
        leaveCollapseTimer?.invalidate()
        leaveCollapseTimer = nil

        let menu = NSMenu(title: item.name)

        let statusText: String
        if item.isRunning {
            if item.isBackgroundOnly {
                statusText = item.isPinned ? "\(item.name) · 后台/菜单栏运行中（已固定）" : "\(item.name) · 后台运行中"
            } else {
                statusText = item.isPinned ? "\(item.name) · 运行中（已固定）" : "\(item.name) · 运行中（临时）"
            }
        } else {
            statusText = "\(item.name) · 未启动"
        }
        let headerItem = NSMenuItem(title: statusText, action: nil, keyEquivalent: "")
        headerItem.isEnabled = false
        menu.addItem(headerItem)
        menu.addItem(.separator())

        let openItem = ClosureMenuItem(title: item.isRunning ? (item.isBackgroundOnly ? "唤起 / 重新打开" : "切换到此应用") : "打开应用") { [weak self] in
            self?.handleAppLeftClick(item)
        }
        menu.addItem(openItem)

        if item.isRunning && !item.isHidden && !item.isBackgroundOnly {
            let hideItem = ClosureMenuItem(title: "隐藏应用（⌥ 点击）") { [weak self] in
                self?.appManager.hideApp(item)
            }
            menu.addItem(hideItem)
        }

        menu.addItem(.separator())

        if item.isPinned {
            let unpinItem = ClosureMenuItem(title: "取消固定（退出后不显示）") { [weak self] in
                self?.appManager.togglePin(item)
            }
            menu.addItem(unpinItem)

            let movePrev = ClosureMenuItem(title: "向前调整顺序") { [weak self] in
                self?.appManager.movePinnedItem(item, offset: -1)
            }
            let moveNext = ClosureMenuItem(title: "向后调整顺序") { [weak self] in
                self?.appManager.movePinnedItem(item, offset: 1)
            }
            menu.addItem(movePrev)
            menu.addItem(moveNext)
        } else {
            let pinItem = ClosureMenuItem(title: "固定在 OrbDock 中（保留并监控）") { [weak self] in
                self?.appManager.togglePin(item)
            }
            menu.addItem(pinItem)
        }

        let revealItem = ClosureMenuItem(title: "在访达中显示（⌘ 点击）") { [weak self] in
            self?.appManager.revealInFinder(item)
            self?.collapse()
        }
        menu.addItem(revealItem)

        if item.isRunning {
            menu.addItem(.separator())
            let quitItem = ClosureMenuItem(title: "退出 \(item.name)") { [weak self] in
                self?.appManager.quitApp(item, force: false)
            }
            menu.addItem(quitItem)

            let forceQuitItem = ClosureMenuItem(title: "强制退出") { [weak self] in
                self?.appManager.quitApp(item, force: true)
            }
            menu.addItem(forceQuitItem)
        }

        NSMenu.popUpContextMenu(menu, with: event, for: view)
        isContextMenuOpen = false
    }

    func showCollapsedContextMenu(event: NSEvent, in view: NSView) {
        hoverExpandTimer?.invalidate()
        isContextMenuOpen = true

        let menu = NSMenu(title: "OrbDock")

        for mode in LayoutMode.allCases {
            let item = ClosureMenuItem(title: mode.displayName) { [weak self] in
                self?.settings.layoutMode = mode
            }
            item.state = settings.layoutMode == mode ? .on : .off
            menu.addItem(item)
        }

        menu.addItem(.separator())

        menu.addItem(ClosureMenuItem(title: "偏好设置与系统 Dock 接管…") { [weak self] in
            self?.openPreferences()
        })

        menu.addItem(ClosureMenuItem(title: "添加固定监控应用…") { [weak self] in
            self?.appManager.promptAndPinApp()
        })

        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: "退出 OrbDock") {
            NSApp.terminate(nil)
        })

        NSMenu.popUpContextMenu(menu, with: event, for: view)
        isContextMenuOpen = false
    }
}

final class ClosureMenuItem: NSMenuItem {
    private let callback: () -> Void

    init(title: String, callback: @escaping () -> Void) {
        self.callback = callback
        super.init(title: title, action: #selector(runCallback), keyEquivalent: "")
        self.target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func runCallback() {
        callback()
    }
}
