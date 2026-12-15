import AppKit
import Combine
import OSLog
import SwiftUI

extension NSWindow.Level {
    /// The native Dock's window level (above normal and floating windows, below menus).
    static let orbDock = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)))
    static let orbDockPopover = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) + 1)
}

final class DockPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// Hosting view that reacts to the very first click: OrbDock never becomes the active app,
/// so every click on its panels is a "first mouse" click.
final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// An in-flight drag that reshapes the Dock (reordering, pinning, removing).
struct DockDragState: Equatable {
    enum Source: Equatable {
        case dockItem(id: String, wasPinned: Bool)
        case externalApplication(URL)
    }

    let source: Source
    /// Pointer position in panel (SwiftUI) coordinates, for the floating icon.
    var panelPoint: CGPoint
    var targetPinnedIndex: Int?
    var isRemoving: Bool

    var draggedItemID: String? {
        if case .dockItem(let id, _) = source { return id }
        return nil
    }
}

enum DockPanelMetrics {
    /// Room beyond the bar (toward the screen interior) for labels, magnification and drags.
    static let interiorAllowanceBottom: CGFloat = 110
    static let interiorAllowanceSide: CGFloat = 250
    static let barInsetFromScreenEnds: CGFloat = 24
    static let hiddenTravelExtra: CGFloat = 18
    static let keepZoneInterior: CGFloat = 44
    static let keepZoneAlong: CGFloat = 32
    static let triggerSpanMargin: CGFloat = 140
    static let screenCornerExclusion: CGFloat = 6
    static let removeDistance: CGFloat = 64
    static let dragStartDistance: CGFloat = 5
    static let externalPlaceholderID = "orbdock.external-drop-placeholder"
}

/// Owns the Dock panel and turns pointer input into Dock behaviour: when to show and hide,
/// what is hovered, clicks, drag-reordering, file drops and context menus.
final class DockController: ObservableObject {
    @Published private(set) var layout: DockLayout
    @Published private(set) var panelSize: CGSize = .zero
    /// Bar frame in panel (SwiftUI, top-left origin) coordinates.
    @Published private(set) var barFrame: CGRect = .zero
    @Published private(set) var isShown: Bool = false
    @Published private(set) var hoveredSlot: DockSlotKind?
    /// Pointer position along the bar (bar-local), drives the magnification wave.
    @Published private(set) var pointerMainOffset: CGFloat?
    @Published private(set) var pressedSlot: DockSlotKind?
    @Published private(set) var dragState: DockDragState?
    @Published private(set) var dropTarget: DockSlotKind?
    @Published private(set) var isDownloadsOpen: Bool = false

    let settings: OrbDockSettings
    let appManager: AppManager
    let files: FileStackManager
    let accessibility: AccessibilityService
    let systemDock: SystemDockManager
    var onOpenPreferences: (() -> Void)?

    private var panel: DockPanel!
    private var hostingView: FirstMouseHostingView<DockRootView>!
    private let tracker = PointerTracker()
    private let popover = DockPopoverController()
    private let engine: DockVisibilityEngine
    private var pushDetector: EdgePushDetector
    private var hideTimer: Timer?
    private var scheduledHideDeadline: TimeInterval?
    private var obstructionTimer: Timer?
    private var greetingWorkItem: DispatchWorkItem?
    private var currentScreenID: CGDirectDisplayID?
    private var holdReasons = Set<HoldReason>()
    private var pressOrigin: CGPoint?
    private var cancellables = Set<AnyCancellable>()
    private var screenObserver: NSObjectProtocol?
    private let log = Logger(subsystem: "com.orbdock.app", category: "dock")

    private enum HoldReason: Hashable {
        case pressed
        case contextMenu
        case popover
        case drag
        case externalDrop
    }

    init(
        settings: OrbDockSettings = .shared,
        appManager: AppManager = .shared,
        files: FileStackManager = .shared,
        accessibility: AccessibilityService = .shared,
        systemDock: SystemDockManager = .shared
    ) {
        self.settings = settings
        self.appManager = appManager
        self.files = files
        self.accessibility = accessibility
        self.systemDock = systemDock
        self.engine = DockVisibilityEngine(config: .init(
            policy: settings.visibilityPolicy,
            linger: settings.lingerDuration.seconds
        ))
        self.pushDetector = EdgePushDetector(pushThreshold: settings.revealSensitivity.pushDistance)
        self.layout = DockLayout.make(DockLayoutInput(
            edge: settings.dockEdge,
            iconSize: CGFloat(settings.iconSize),
            pinnedIDs: [],
            runningIDs: [],
            trayIDs: [],
            showDownloads: false,
            showTrash: false,
            maxLength: 1000
        ))
        self.isShown = engine.isShown

        setupPanel()
        applyGeometry()
        bind()
        startTracking()
        updateObstructionMonitoring()
        greet()
    }

    deinit {
        tracker.stop()
        hideTimer?.invalidate()
        obstructionTimer?.invalidate()
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
        }
    }

    // MARK: - Panel

    private func setupPanel() {
        panel = DockPanel(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .orbDock
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]

        hostingView = FirstMouseHostingView(rootView: DockRootView(controller: self))
        hostingView.sizingOptions = []
        hostingView.wantsLayer = true
        hostingView.layer?.backgroundColor = NSColor.clear.cgColor
        panel.contentView = hostingView
        panel.orderFrontRegardless()
    }

    private var currentScreen: NSScreen {
        if let id = currentScreenID, let screen = NSScreen.screens.first(where: { $0.displayID == id }) {
            return screen
        }
        return NSScreen.screens.first ?? NSScreen.main ?? NSScreen()
    }

    private func screen(containing point: CGPoint) -> NSScreen? {
        NSScreen.screens.first { $0.frame.insetBy(dx: -1, dy: -1).contains(point) }
    }

    /// Range along the edge the bar may occupy on a screen (bottom: full width; sides: below the menu bar).
    private func mainRange(on screen: NSScreen) -> ClosedRange<CGFloat> {
        let frame = screen.frame
        switch settings.dockEdge {
        case .bottom: return frame.minX...frame.maxX
        case .left, .right: return frame.minY...max(frame.minY + 1, screen.visibleFrame.maxY)
        }
    }

    private func panelFrame(on screen: NSScreen) -> CGRect {
        let frame = screen.frame
        let range = mainRange(on: screen)
        let depth = DockLayoutMetrics.edgeGap
            + DockLayoutMetrics.thickness(forIconSize: CGFloat(settings.iconSize))
        switch settings.dockEdge {
        case .bottom:
            return CGRect(x: frame.minX, y: frame.minY, width: frame.width,
                          height: depth + DockPanelMetrics.interiorAllowanceBottom)
        case .left:
            return CGRect(x: frame.minX, y: range.lowerBound,
                          width: depth + DockPanelMetrics.interiorAllowanceSide,
                          height: range.upperBound - range.lowerBound)
        case .right:
            let width = depth + DockPanelMetrics.interiorAllowanceSide
            return CGRect(x: frame.maxX - width, y: range.lowerBound,
                          width: width, height: range.upperBound - range.lowerBound)
        }
    }

    private func barFrame(for layout: DockLayout, in panelSize: CGSize) -> CGRect {
        let size = layout.size
        let gap = DockLayoutMetrics.edgeGap
        let origin: CGPoint
        switch layout.edge {
        case .bottom:
            origin = CGPoint(x: ((panelSize.width - size.width) / 2).rounded(),
                             y: panelSize.height - gap - size.height)
        case .left:
            origin = CGPoint(x: gap, y: ((panelSize.height - size.height) / 2).rounded())
        case .right:
            origin = CGPoint(x: panelSize.width - gap - size.width,
                             y: ((panelSize.height - size.height) / 2).rounded())
        }
        return CGRect(origin: origin, size: size)
    }

    /// Recomputes layout and panel placement from the current state.
    private func applyGeometry() {
        let screen = currentScreen
        currentScreenID = screen.displayID
        let frame = panelFrame(on: screen)
        if panel.frame != frame {
            panel.setFrame(frame, display: true)
        }
        if panelSize != frame.size {
            panelSize = frame.size
        }
        recomputeLayout()
    }

    private func recomputeLayout() {
        let newLayout = DockLayout.make(layoutInput(preview: dragState))
        let newBar = barFrame(for: newLayout, in: panelSize)
        if newLayout != layout { layout = newLayout }
        if newBar != barFrame { barFrame = newBar }
    }

    private var maxBarLength: CGFloat {
        let range = mainRange(on: currentScreen)
        return (range.upperBound - range.lowerBound) - DockPanelMetrics.barInsetFromScreenEnds * 2
    }

    private func layoutInput(preview: DockDragState?) -> DockLayoutInput {
        var pinned = appManager.pinnedItems.map(\.id)
        var running = settings.showRunningApps ? appManager.runningOnlyItems.map(\.id) : []
        let tray = settings.showTray ? appManager.trayItems.map(\.id) : []

        if let preview {
            switch preview.source {
            case .dockItem(let id, let wasPinned):
                if wasPinned {
                    pinned.removeAll { $0 == id }
                } else if preview.targetPinnedIndex != nil {
                    running.removeAll { $0 == id }
                }
                if let index = preview.targetPinnedIndex {
                    pinned.insert(id, at: min(max(index, 0), pinned.count))
                }
            case .externalApplication:
                if let index = preview.targetPinnedIndex {
                    pinned.insert(DockPanelMetrics.externalPlaceholderID, at: min(max(index, 0), pinned.count))
                }
            }
        }

        return DockLayoutInput(
            edge: settings.dockEdge,
            iconSize: CGFloat(settings.iconSize),
            pinnedIDs: pinned,
            runningIDs: running,
            trayIDs: tray,
            showDownloads: settings.showDownloads,
            showTrash: settings.showTrash,
            maxLength: maxBarLength
        )
    }

    /// Layout without any drag preview: the stable reference for drag targeting.
    private var baseLayout: DockLayout {
        DockLayout.make(layoutInput(preview: nil))
    }

    // MARK: - Coordinate Conversion

    private func glassRectOnScreen(for layout: DockLayout? = nil) -> CGRect {
        let bar = layout.map { barFrame(for: $0, in: panelSize) } ?? barFrame
        let panelFrame = panel.frame
        return CGRect(
            x: panelFrame.minX + bar.minX,
            y: panelFrame.maxY - bar.maxY,
            width: bar.width,
            height: bar.height
        )
    }

    private func barLocal(_ screenPoint: CGPoint, in layout: DockLayout? = nil) -> CGPoint {
        let glass = glassRectOnScreen(for: layout)
        return CGPoint(x: screenPoint.x - glass.minX, y: glass.maxY - screenPoint.y)
    }

    private func panelLocal(_ screenPoint: CGPoint) -> CGPoint {
        CGPoint(x: screenPoint.x - panel.frame.minX, y: panel.frame.maxY - screenPoint.y)
    }

    /// Slot frame converted to screen coordinates (for anchoring popovers).
    private func screenRect(of slot: DockSlot) -> CGRect {
        let glass = glassRectOnScreen()
        return CGRect(
            x: glass.minX + slot.frame.minX,
            y: glass.maxY - slot.frame.maxY,
            width: slot.frame.width,
            height: slot.frame.height
        )
    }

    /// Generous zone around the bar (reaching the screen edge) where the Dock never starts hiding.
    private var keepZone: CGRect {
        let glass = glassRectOnScreen()
        let screen = currentScreen.frame
        let along = DockPanelMetrics.keepZoneAlong
        let interior = DockPanelMetrics.keepZoneInterior
        switch settings.dockEdge {
        case .bottom:
            return CGRect(x: glass.minX - along, y: screen.minY,
                          width: glass.width + along * 2, height: glass.maxY + interior - screen.minY)
        case .left:
            return CGRect(x: screen.minX, y: glass.minY - along,
                          width: glass.maxX + interior - screen.minX, height: glass.height + along * 2)
        case .right:
            return CGRect(x: glass.minX - interior, y: glass.minY - along,
                          width: screen.maxX - glass.minX + interior, height: glass.height + along * 2)
        }
    }

    private func keepZoneDistance(_ point: CGPoint) -> CGFloat {
        let zone = keepZone
        let dx = max(zone.minX - point.x, 0, point.x - zone.maxX)
        let dy = max(zone.minY - point.y, 0, point.y - zone.maxY)
        return hypot(dx, dy)
    }

    /// Extra reach toward the screen interior covered by magnified icons.
    var interiorLift: CGFloat {
        settings.magnifyOnHover ? (layout.iconSize * 0.24).rounded() : 0
    }

    /// Area that receives clicks: the glass bar plus the space magnified icons grow into.
    private var interactiveRect: CGRect {
        var rect = glassRectOnScreen().insetBy(dx: -2, dy: -2)
        let lift = interiorLift
        switch settings.dockEdge {
        case .bottom:
            rect.size.height += lift
        case .left:
            rect.size.width += lift
        case .right:
            rect.origin.x -= lift
            rect.size.width += lift
        }
        return rect
    }

    /// Slot under a screen point; points over a magnified icon's overhang map back onto the bar.
    private func slot(atScreenPoint point: CGPoint) -> DockSlot? {
        var local = barLocal(point)
        let limit = layout.thickness - 0.5
        if layout.isVertical {
            local.x = min(max(local.x, 0.5), limit)
        } else {
            local.y = min(max(local.y, 0.5), limit)
        }
        return layout.slot(at: local)
    }

    private func edgeGeometry(for screen: NSScreen) -> EdgeGeometry {
        let range = mainRange(on: screen)
        let center = (range.lowerBound + range.upperBound) / 2
        let halfSpan = layout.length / 2 + DockPanelMetrics.triggerSpanMargin
        let exclusion = DockPanelMetrics.screenCornerExclusion
        let lower = max(center - halfSpan, range.lowerBound + exclusion)
        let upper = min(center + halfSpan, range.upperBound - exclusion)
        return EdgeGeometry(
            edge: settings.dockEdge,
            screenFrame: screen.frame,
            triggerSpan: lower...max(lower, upper),
            otherScreenFrames: NSScreen.screens.filter { $0 != screen }.map(\.frame)
        )
    }

    // MARK: - Bindings

    private func bind() {
        let geometryTriggers: [AnyPublisher<Void, Never>] = [
            settings.$dockEdge.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            settings.$iconSize.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            settings.$showRunningApps.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            settings.$showTray.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            settings.$showDownloads.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            settings.$showTrash.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            appManager.$pinnedItems.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            appManager.$runningOnlyItems.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            appManager.$trayItems.dropFirst().map { _ in () }.eraseToAnyPublisher()
        ]
        Publishers.MergeMany(geometryTriggers)
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.applyGeometry() }
            .store(in: &cancellables)

        settings.$dockEdge
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.closePopover()
                self?.pushDetector.reset()
            }
            .store(in: &cancellables)

        Publishers.CombineLatest(settings.$visibilityPolicy, settings.$lingerDuration)
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] policy, linger in
                guard let self else { return }
                var config = self.engine.config
                config.policy = policy
                config.linger = linger.seconds
                self.apply(self.engine.updateConfig(config, at: Self.now))
                self.updateObstructionMonitoring()
            }
            .store(in: &cancellables)

        settings.$revealSensitivity
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] sensitivity in
                self?.pushDetector.pushThreshold = sensitivity.pushDistance
                self?.pushDetector.reset()
            }
            .store(in: &cancellables)

        accessibility.$isTrusted
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.tracker.updateKeyMonitoring(enabled: true) }
            .store(in: &cancellables)

        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.applyGeometry()
        }

        popover.onClose = { [weak self] in
            guard let self else { return }
            self.isDownloadsOpen = false
            self.release(.popover)
        }
    }

    // MARK: - Pointer Tracking

    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    private func startTracking() {
        tracker.onSample = { [weak self] sample in
            self?.handle(sample)
        }
        tracker.onOutsideMouseDown = { [weak self] point in
            self?.handleOutsideMouseDown(at: point)
        }
        tracker.onOutsideKeyDown = { [weak self] in
            guard let self, self.settings.hideOnTyping else { return }
            self.closePopover()
            self.apply(self.engine.typing())
        }
        tracker.start()
    }

    private func handle(_ sample: PointerSample) {
        detectEdgeReveal(sample)
        updatePointerInteraction(at: sample.location)
        apply(engine.pointerMoved(distance: keepZoneDistance(sample.location), at: sample.time))
    }

    private func detectEdgeReveal(_ sample: PointerSample) {
        guard let screen = screen(containing: sample.location) else {
            pushDetector.reset()
            return
        }
        let isOtherScreen = screen.displayID != currentScreenID
        guard !isShown || isOtherScreen else {
            pushDetector.reset()
            return
        }
        // Holding a button without dragging content (scroll bars, window moves, selections)
        // never summons the Dock.
        guard !sample.isButtonDown || sample.isDraggingContent else {
            pushDetector.reset()
            return
        }
        let triggered = pushDetector.feed(
            location: sample.location,
            delta: sample.delta,
            time: sample.time,
            isDraggingContent: sample.isDraggingContent,
            geometry: edgeGeometry(for: screen)
        )
        guard triggered else { return }
        pushDetector.reset()

        if isOtherScreen {
            log.debug("Moving Dock to display \(screen.displayID ?? 0)")
            if isShown {
                setShown(false, animated: false)
                _ = engine.forceHide()
            }
            currentScreenID = screen.displayID
            applyGeometry()
        }
        apply(engine.reveal(at: sample.time))
    }

    /// Hover, magnification and whether the panel should receive mouse events.
    private func updatePointerInteraction(at point: CGPoint) {
        guard isShown else {
            setPanelInteractive(false)
            setHover(nil, mainOffset: nil)
            return
        }
        let isMouseSessionActive = pressedSlot != nil || dragState != nil
        let inside = interactiveRect.contains(point)
        if !isMouseSessionActive {
            setPanelInteractive(inside)
        }
        guard inside, dragState == nil, !holdReasons.contains(.contextMenu) else {
            setHover(nil, mainOffset: nil)
            return
        }
        setHover(slot(atScreenPoint: point)?.kind, mainOffset: layout.mainOffset(of: barLocal(point)))
    }

    private func setPanelInteractive(_ interactive: Bool) {
        if panel.ignoresMouseEvents == interactive {
            panel.ignoresMouseEvents = !interactive
        }
    }

    private func setHover(_ slot: DockSlotKind?, mainOffset: CGFloat?) {
        if hoveredSlot != slot {
            if slot != nil { HapticsManager.shared.hoverTick() }
            withAnimation(.spring(response: 0.22, dampingFraction: 0.86)) {
                hoveredSlot = slot
            }
        }
        if pointerMainOffset != mainOffset {
            pointerMainOffset = mainOffset
        }
    }

    private func handleOutsideMouseDown(at point: CGPoint) {
        if popover.isShown && !popover.contains(point) {
            closePopover()
        }
        guard !interactiveRect.contains(point) else { return }
        apply(engine.outsideClick())
    }

    // MARK: - Visibility

    /// Hotkey: show the Dock in place, or tuck it away.
    func toggleSummon() {
        apply(engine.toggleSummon(at: Self.now))
    }

    private func apply(_ decision: VisibilityDecision) {
        switch decision {
        case .none: break
        case .show: setShown(true, animated: true)
        case .hide: setShown(false, animated: true)
        }
        scheduleHideTimer()
    }

    private func setShown(_ shown: Bool, animated: Bool) {
        guard shown != isShown else { return }
        log.debug("Dock \(shown ? "shown" : "hidden")")
        if shown {
            files.activate()
            panel.orderFrontRegardless()
            HapticsManager.shared.expand()
        } else {
            closePopover()
            setHover(nil, mainOffset: nil)
            setPanelInteractive(false)
        }
        if animated {
            let animation: Animation = shown
                ? .spring(response: 0.34, dampingFraction: 0.82)
                : .easeIn(duration: 0.18)
            withAnimation(animation) { isShown = shown }
        } else {
            isShown = shown
        }
        if shown {
            updatePointerInteraction(at: NSEvent.mouseLocation)
        }
    }

    private func scheduleHideTimer() {
        guard let deadline = engine.hideDeadline else {
            hideTimer?.invalidate()
            hideTimer = nil
            scheduledHideDeadline = nil
            return
        }
        guard deadline != scheduledHideDeadline else { return }
        hideTimer?.invalidate()
        scheduledHideDeadline = deadline
        let interval = max(0, deadline - Self.now)
        let timer = Timer(timeInterval: interval, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.hideTimer = nil
            self.scheduledHideDeadline = nil
            self.apply(self.engine.tick(at: Self.now))
        }
        RunLoop.main.add(timer, forMode: .common)
        hideTimer = timer
    }

    private func hold(_ reason: HoldReason) {
        let wasEmpty = holdReasons.isEmpty
        holdReasons.insert(reason)
        if wasEmpty {
            apply(engine.setHeld(true, at: Self.now))
        }
    }

    private func release(_ reason: HoldReason) {
        guard holdReasons.remove(reason) != nil, holdReasons.isEmpty else { return }
        let now = Self.now
        apply(engine.setHeld(false, at: now))
        let point = NSEvent.mouseLocation
        apply(engine.pointerMoved(distance: keepZoneDistance(point), at: now))
        updatePointerInteraction(at: point)
    }

    /// Briefly shows an auto-hiding Dock at launch so the user sees where it lives.
    private func greet() {
        guard settings.visibilityPolicy == .autoHide else { return }
        apply(engine.reveal(at: Self.now))
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.keepZoneDistance(NSEvent.mouseLocation) > 0 else { return }
            self.apply(self.engine.forceHide())
        }
        greetingWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6, execute: work)
    }

    // MARK: - Smart Hide

    private func updateObstructionMonitoring() {
        obstructionTimer?.invalidate()
        obstructionTimer = nil
        guard settings.visibilityPolicy == .smartHide else {
            apply(engine.setObstructed(false, at: Self.now))
            return
        }
        evaluateObstruction()
        let timer = Timer(timeInterval: 0.4, repeats: true) { [weak self] _ in
            self?.evaluateObstruction()
        }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
        obstructionTimer = timer
    }

    private func evaluateObstruction() {
        let obstructed = WindowOverlapProbe.frontmostAppOverlaps(glassRectOnScreen().insetBy(dx: -4, dy: -4))
        apply(engine.setObstructed(obstructed, at: Self.now))
    }

    // MARK: - Mouse Input From The Bar

    func mouseDown(event: NSEvent, in view: NSView) {
        let slot = slot(atScreenPoint: NSEvent.mouseLocation)
        if event.modifierFlags.contains(.control) {
            showContextMenu(for: slot?.kind, event: event, in: view)
            return
        }
        if popover.isShown && slot?.kind != .downloads {
            closePopover()
        }
        pressOrigin = NSEvent.mouseLocation
        hold(.pressed)
        withAnimation(.easeOut(duration: 0.08)) {
            pressedSlot = slot?.kind
        }
    }

    func mouseDragged(event: NSEvent) {
        guard let pressed = pressedSlot, let origin = pressOrigin else { return }
        let point = NSEvent.mouseLocation
        if dragState == nil {
            guard hypot(point.x - origin.x, point.y - origin.y) > DockPanelMetrics.dragStartDistance,
                  let id = pressed.appID,
                  let item = appManager.item(withID: id) else { return }
            hold(.drag)
            setHover(nil, mainOffset: nil)
            dragState = DockDragState(
                source: .dockItem(id: id, wasPinned: item.isPinned),
                panelPoint: panelLocal(point),
                targetPinnedIndex: item.isPinned ? layout.pinnedInsertionIndex(
                    forMainOffset: layout.mainOffset(of: barLocal(point)), excluding: id
                ) : nil,
                isRemoving: false
            )
        }
        updateItemDrag(to: point)
    }

    func mouseUp(event: NSEvent) {
        defer {
            pressOrigin = nil
            withAnimation(.easeOut(duration: 0.12)) { pressedSlot = nil }
            release(.pressed)
        }
        if dragState != nil {
            finishItemDrag()
            return
        }
        guard let pressed = pressedSlot,
              slot(atScreenPoint: NSEvent.mouseLocation)?.kind == pressed else { return }
        performClick(on: pressed, modifiers: event.modifierFlags)
    }

    func rightMouseDown(event: NSEvent, in view: NSView) {
        showContextMenu(for: slot(atScreenPoint: NSEvent.mouseLocation)?.kind, event: event, in: view)
    }

    private func performClick(on kind: DockSlotKind, modifiers: NSEvent.ModifierFlags) {
        switch kind {
        case .app(let id), .tray(let id):
            guard let item = appManager.item(withID: id) else { return }
            HapticsManager.shared.confirm()
            appManager.activateOrLaunch(item, modifiers: modifiers)
        case .downloads:
            toggleDownloads()
        case .trash:
            HapticsManager.shared.confirm()
            files.openTrash()
        }
    }

    // MARK: - Drag Reordering

    private func updateItemDrag(to point: CGPoint) {
        guard var state = dragState, case .dockItem(let id, let wasPinned) = state.source else { return }
        let base = baseLayout
        let local = barLocal(point, in: base)
        let interior = base.interiorDistance(of: local)
        let main = base.mainOffset(of: local)

        state.panelPoint = panelLocal(point)
        state.isRemoving = wasPinned && interior > DockPanelMetrics.removeDistance

        let previousTarget = state.targetPinnedIndex
        if state.isRemoving {
            state.targetPinnedIndex = nil
        } else if wasPinned {
            state.targetPinnedIndex = base.pinnedInsertionIndex(forMainOffset: main, excluding: id)
        } else {
            let overPinned = main <= base.pinnedSectionEnd + base.tileExtent / 2
                && interior < DockPanelMetrics.removeDistance
            state.targetPinnedIndex = overPinned
                ? base.pinnedInsertionIndex(forMainOffset: main, excluding: nil)
                : nil
        }
        if previousTarget != state.targetPinnedIndex {
            HapticsManager.shared.snap()
        }

        withAnimation(.spring(response: 0.26, dampingFraction: 0.84)) {
            dragState = state
            recomputeLayout()
        }
    }

    private func finishItemDrag() {
        guard let state = dragState, case .dockItem(let id, let wasPinned) = state.source else {
            clearDrag()
            return
        }
        if let item = appManager.item(withID: id) {
            if wasPinned && state.isRemoving {
                appManager.unpin(item)
                HapticsManager.shared.snap()
            } else if let index = state.targetPinnedIndex {
                if wasPinned {
                    appManager.movePinned(item, toVisibleIndex: index)
                } else {
                    appManager.pin(item, at: index)
                }
                HapticsManager.shared.confirm()
            }
        }
        clearDrag()
    }

    private func clearDrag() {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) {
            dragState = nil
            recomputeLayout()
        }
        release(.drag)
    }

    // MARK: - File Drops From Other Apps

    func draggingUpdated(urls: [URL], windowPoint: CGPoint, allowedOperations: NSDragOperation) -> NSDragOperation {
        guard !urls.isEmpty else { return [] }
        hold(.externalDrop)
        let screenPoint = panel.convertPoint(toScreen: windowPoint)
        let base = baseLayout
        let local = barLocal(screenPoint, in: base)

        let applications = urls.filter { $0.pathExtension == "app" }
        let hitKind = base.slot(at: local)?.kind
        if applications.count == urls.count, hitKind != .trash, let app = applications.first,
           !isAlreadyPinned(app) {
            let index = base.pinnedInsertionIndex(forMainOffset: base.mainOffset(of: local), excluding: nil)
            let state = DockDragState(
                source: .externalApplication(app),
                panelPoint: panelLocal(screenPoint),
                targetPinnedIndex: index,
                isRemoving: false
            )
            if state != dragState {
                withAnimation(.spring(response: 0.26, dampingFraction: 0.84)) {
                    dragState = state
                    dropTarget = nil
                    recomputeLayout()
                }
            }
            return .copy
        }

        if dragState != nil {
            withAnimation(.spring(response: 0.26, dampingFraction: 0.84)) {
                dragState = nil
                recomputeLayout()
            }
        }
        let target = layout.slot(at: barLocal(screenPoint))?.kind
        let operation: NSDragOperation
        switch target {
        case .app?:
            operation = .copy
        case .trash?:
            operation = allowedOperations.contains(.move) ? .move : .generic
        default:
            operation = []
        }
        let newTarget = operation.isEmpty ? nil : target
        if dropTarget != newTarget {
            withAnimation(.spring(response: 0.2, dampingFraction: 0.8)) { dropTarget = newTarget }
        }
        return operation
    }

    func performDrop(urls: [URL]) -> Bool {
        defer { endExternalDrop() }
        if let state = dragState, case .externalApplication(let url) = state.source {
            appManager.pinApplication(at: url, index: state.targetPinnedIndex)
            HapticsManager.shared.confirm()
            return true
        }
        switch dropTarget {
        case .app(let id)?:
            guard let item = appManager.item(withID: id) else { return false }
            appManager.open(urls, with: item)
            HapticsManager.shared.confirm()
            return true
        case .trash?:
            files.moveToTrash(urls)
            HapticsManager.shared.confirm()
            return true
        default:
            return false
        }
    }

    func endExternalDrop() {
        withAnimation(.spring(response: 0.26, dampingFraction: 0.84)) {
            dropTarget = nil
            if case .externalApplication? = dragState?.source {
                dragState = nil
            }
            recomputeLayout()
        }
        release(.externalDrop)
    }

    private func isAlreadyPinned(_ url: URL) -> Bool {
        let bundleID = Bundle(url: url)?.bundleIdentifier
        return appManager.pinnedItems.contains { item in
            if let bundleID, item.bundleID == bundleID { return true }
            return item.appURL.standardizedFileURL == url.standardizedFileURL
        }
    }

    // MARK: - Downloads Stack

    func toggleDownloads() {
        if popover.isShown {
            closePopover()
            return
        }
        guard let slot = layout.slot(for: .downloads) else { return }
        files.refreshDownloads()
        hold(.popover)
        isDownloadsOpen = true
        let content = DownloadsStackView(
            files: files,
            theme: settings.appearanceTheme,
            onOpen: { [weak self] entry in
                self?.files.open(entry)
                self?.closePopover()
            },
            onReveal: { [weak self] entry in
                self?.files.reveal(entry)
                self?.closePopover()
            },
            onTrash: { [weak self] entry in
                self?.files.moveToTrash([entry.url])
            },
            onOpenFolder: { [weak self] in
                self?.files.openDownloadsFolder()
                self?.closePopover()
            }
        )
        popover.show(
            content: content,
            size: DownloadsStackView.preferredSize(entryCount: files.downloads.count),
            anchor: screenRect(of: slot),
            edge: settings.dockEdge,
            screen: currentScreen
        )
    }

    func closePopover() {
        guard popover.isShown else { return }
        popover.close()
    }

    // MARK: - Context Menus

    private func showContextMenu(for kind: DockSlotKind?, event: NSEvent, in view: NSView) {
        closePopover()
        let menu: NSMenu
        switch kind {
        case .app(let id)?:
            guard let item = appManager.item(withID: id) else { return }
            menu = DockMenus.appMenu(for: item, controller: self)
        case .tray(let id)?:
            guard let item = appManager.item(withID: id) else { return }
            menu = DockMenus.trayMenu(for: item, controller: self)
        case .downloads?:
            menu = DockMenus.downloadsMenu(controller: self)
        case .trash?:
            menu = DockMenus.trashMenu(controller: self)
        case nil:
            menu = DockMenus.dockMenu(controller: self)
        }
        hold(.contextMenu)
        setHover(nil, mainOffset: nil)
        NSMenu.popUpContextMenu(menu, with: event, for: view)
        release(.contextMenu)
    }

    func openPreferences() {
        closePopover()
        onOpenPreferences?()
    }
}

// MARK: - Helpers

extension NSScreen {
    var displayID: CGDirectDisplayID? {
        deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }
}

/// Checks whether a window of the frontmost app covers a screen rectangle (Cocoa coordinates).
/// Uses only window bounds, which need no Screen Recording permission.
enum WindowOverlapProbe {
    static func frontmostAppOverlaps(_ rect: CGRect) -> Bool {
        guard let frontmost = NSWorkspace.shared.frontmostApplication,
              frontmost.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              let primaryHeight = NSScreen.screens.first?.frame.maxY,
              let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return false }

        let pid = frontmost.processIdentifier
        for window in info {
            guard (window[kCGWindowOwnerPID as String] as? pid_t) == pid,
                  (window[kCGWindowLayer as String] as? Int) == 0,
                  (window[kCGWindowAlpha as String] as? Double ?? 1) > 0.01,
                  let boundsDict = window[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary) else { continue }
            // Quartz window bounds use a top-left origin on the primary display.
            let cocoa = CGRect(x: bounds.minX, y: primaryHeight - bounds.maxY, width: bounds.width, height: bounds.height)
            if cocoa.intersects(rect) {
                return true
            }
        }
        return false
    }
}
