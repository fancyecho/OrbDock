import AppKit
import Combine
import OSLog
import SwiftUI

extension NSWindow.Level {
    /// The native Dock's window level (above normal and floating windows, below menus).
    static let orbDock = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)))
    /// Just beneath the Dock: a stack's window reaches over the bar with nothing but its shadow,
    /// which must fall behind the glass and never take a click meant for an icon.
    static let orbDockPopover = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) - 1)
}

/// The window class of everything OrbDock floats over the screen: the Dock, its stacks.
final class DockPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// Liquid Glass dims itself in windows that aren't active: it loses its bright rim and outer
    /// refraction, and gains a blur and a milky veil. These panels never become key, so without
    /// this they would always wear that lesser glass. Like the native Dock, they are never
    /// "inactive": their glass is always at its best.
    ///
    /// AppKit asks this (undeclared) method for a window's look only; it changes nothing about
    /// where the keyboard goes. Should it ever stop asking, the glass merely dims again.
    @objc func hasKeyAppearance() -> Bool { true }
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
        /// A folder stack being moved along the Dock, or dragged out of it.
        case dockFolder(path: String)
        case externalApplication(URL)
        /// A folder dragged in from Finder, about to become a stack.
        case externalFolder(URL)
    }

    let source: Source
    /// Pointer position in panel (SwiftUI) coordinates, for the floating icon.
    var panelPoint: CGPoint
    var targetPinnedIndex: Int?
    var targetFolderIndex: Int?
    var isRemoving: Bool

    var draggedItemID: String? {
        if case .dockItem(let id, _) = source { return id }
        return nil
    }

    var draggedFolderPath: String? {
        if case .dockFolder(let path) = source { return path }
        return nil
    }
}

enum DockPanelMetrics {
    /// Room beyond the bar (toward the screen interior) for labels, magnification and drags.
    static let interiorAllowanceBottom: CGFloat = 250
    static let interiorAllowanceSide: CGFloat = 290
    static let barInsetFromScreenEnds: CGFloat = 24
    static let keepZoneInterior: CGFloat = 44
    static let keepZoneAlong: CGFloat = 32
    static let triggerSpanMargin: CGFloat = 140
    static let screenCornerExclusion: CGFloat = 6
    static let removeDistance: CGFloat = 64
    static let dragStartDistance: CGFloat = 5
    static let externalPlaceholderID = "orbdock.external-drop-placeholder"
    static let externalFolderPlaceholderID = "orbdock.external-folder-placeholder"
    /// The tray panel explains itself only for the first few openings.
    static let trayHintLimit = 3
    /// Hover time on a running app before its windows grow out of the icon.
    static let stripDwell: TimeInterval = 0.42
    static let stripCloseDelay: TimeInterval = 0.28
    static let stripGap: CGFloat = 14
    static let stripEdgeInset: CGFloat = 10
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
    /// The stack tile (Downloads or Tray) whose panel is currently open.
    @Published private(set) var openStack: DockSlotKind?
    @Published private(set) var windowStrip: WindowStripState?
    /// An app fills the Dock's screen, so nothing of a hidden Dock may show over it.
    @Published private(set) var isUnderFullScreenApp = false
    /// Windows lie under the bar rather than bare desktop: see-through glass frosts over.
    @Published private(set) var isOverWindow = false
    /// The tile chosen with the keyboard, which draws a focus ring.
    @Published private(set) var keyboardSlot: DockSlotKind?

    let settings: OrbDockSettings
    let appManager: AppManager
    let files: FileStackManager
    let accessibility: AccessibilityService
    let systemDock: SystemDockManager
    let previews: WindowPreviewService
    let badges: DockBadgeService
    let attention: DockAttentionService
    var onOpenPreferences: ((PreferencesTab?) -> Void)?
    var onClosePreferences: (() -> Void)?

    private var panel: DockPanel!
    private var hostingView: FirstMouseHostingView<DockRootView>!
    private let tracker = PointerTracker()
    private let popover = DockPopoverController()
    private let engine: DockVisibilityEngine
    private var pushDetector: EdgePushDetector
    private var hideTimer: Timer?
    private var scheduledHideDeadline: TimeInterval?
    private var obstructionTimer: Timer?
    private var backdropTimer: Timer?
    private var fullScreenChecks: [DispatchWorkItem] = []
    private var presentationObservation: NSKeyValueObservation?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var greetingWorkItem: DispatchWorkItem?
    private var currentScreenID: CGDirectDisplayID?
    private var holdReasons = Set<HoldReason>()
    private var pressOrigin: CGPoint?
    private var cancellables = Set<AnyCancellable>()
    private var screenObserver: NSObjectProtocol?
    private var stripWindows: [AppWindowInfo] = []
    private var stripDwellWork: DispatchWorkItem?
    private var stripCloseWork: DispatchWorkItem?
    private var stripToken = 0
    /// Whether the open tray panel carries its usage hint, which adds to its height.
    private var openTrayShowsHint = false
    /// What the file drag over a folder stack would do if dropped now.
    private var folderDropAction: FolderDrop.Action?
    private var keyCatcher: DockKeyCatcher?
    private var typeSelect = DockTypeSelect()
    private var isClosingPopoverByKey = false
    private var accessibilityTiles: [DockSlotKind: DockAccessibilityElement] = [:]
    private var accessibilityCards: (strip: [WindowCardModel]?, elements: [DockAccessibilityElement]) = (nil, [])
    private let log = Logger(subsystem: "com.orbdock.app", category: "dock")

    private enum HoldReason: Hashable {
        case pressed
        case contextMenu
        case popover
        case drag
        case externalDrop
        case keyboard
    }

    init(
        settings: OrbDockSettings = .shared,
        appManager: AppManager = .shared,
        files: FileStackManager = .shared,
        accessibility: AccessibilityService = .shared,
        systemDock: SystemDockManager = .shared,
        previews: WindowPreviewService = .shared,
        badges: DockBadgeService = .shared,
        attention: DockAttentionService = .shared
    ) {
        self.settings = settings
        self.appManager = appManager
        self.files = files
        self.accessibility = accessibility
        self.systemDock = systemDock
        self.previews = previews
        self.badges = badges
        self.attention = attention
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
            folderIDs: [],
            showTrash: false,
            maxLength: 1000
        ))
        self.isShown = engine.isShown

        setupPanel()
        applyGeometry()
        bind()
        startTracking()
        updateObstructionMonitoring()
        updateBackdropMonitoring()
        watchForFullScreenApps()
        greet()
    }

    deinit {
        tracker.stop()
        hideTimer?.invalidate()
        obstructionTimer?.invalidate()
        backdropTimer?.invalidate()
        workspaceObservers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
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
        reanchorStrip()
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
            case .externalFolder, .dockFolder:
                break // Placed by folderIDs(preview:).
            }
        }

        return DockLayoutInput(
            edge: settings.dockEdge,
            iconSize: CGFloat(settings.iconSize),
            pinnedIDs: pinned,
            runningIDs: running,
            trayIDs: tray,
            folderIDs: folderIDs(preview: preview),
            showTrash: settings.showTrash,
            maxLength: maxBarLength
        )
    }

    /// Folder stacks that still exist on disk.
    private var visibleFolders: [String] {
        settings.folderStacks.filter { path in
            var isDirectory: ObjCBool = false
            return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
        }
    }

    /// The visible stacks, arranged as the drag in progress would leave them.
    private func folderIDs(preview: DockDragState?) -> [String] {
        var folders = visibleFolders
        switch preview?.source {
        case .externalFolder?:
            folders.append(DockPanelMetrics.externalFolderPlaceholderID)
        case .dockFolder(let path)?:
            folders.removeAll { $0 == path }
            if let index = preview?.targetFolderIndex {
                folders.insert(path, at: min(max(index, 0), folders.count))
            }
        default:
            break
        }
        return folders
    }

    private var folderStacks: [FolderStack] {
        settings.folderStacks.map { FolderStack(path: $0, sortMode: settings.sortMode(forFolder: $0)) }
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
        let shift = magnifier.displacement(at: slot.mainCenter(vertical: layout.isVertical))
        let frame = layout.isVertical ? slot.frame.offsetBy(dx: 0, dy: shift) : slot.frame.offsetBy(dx: shift, dy: 0)
        return CGRect(
            x: glass.minX + frame.minX,
            y: glass.maxY - frame.maxY,
            width: frame.width,
            height: frame.height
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
        let barDistance = Self.distance(from: point, to: keepZone)
        guard let strip = stripKeepRect else { return barDistance }
        return min(barDistance, Self.distance(from: point, to: strip))
    }

    private static func distance(from point: CGPoint, to rect: CGRect) -> CGFloat {
        let dx = max(rect.minX - point.x, 0, point.x - rect.maxX)
        let dy = max(rect.minY - point.y, 0, point.y - rect.maxY)
        return hypot(dx, dy)
    }

    /// Extra reach toward the screen interior covered by magnified icons.
    var interiorLift: CGFloat {
        let amount = settings.effectiveMagnification
        return amount > 0 ? (layout.iconSize * (amount + 0.02)).rounded() : 0
    }

    /// The hover magnification right now: every tile's scale and how far it is pushed aside.
    var magnifier: DockMagnifier {
        guard dragState == nil, let pointer = pointerMainOffset else { return .none }
        return DockMagnifier(
            amount: settings.effectiveMagnification,
            reach: layout.tileExtent * DockMagnifier.reachInTiles,
            pointer: pointer
        )
    }

    /// A slot's centre as drawn, pushed aside by the magnification (bar coordinates).
    func displayedCenter(of slot: DockSlot) -> CGPoint {
        let shift = magnifier.displacement(at: slot.mainCenter(vertical: layout.isVertical))
        return layout.isVertical
            ? CGPoint(x: slot.iconCenter.x, y: slot.iconCenter.y + shift)
            : CGPoint(x: slot.iconCenter.x + shift, y: slot.iconCenter.y)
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
            settings.$folderStacks.dropFirst().map { _ in () }.eraseToAnyPublisher(),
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
                self?.closeStrip(animated: false)
                self?.pushDetector.reset()
            }
            .store(in: &cancellables)

        Publishers.CombineLatest(settings.$folderStacks, settings.$folderSortModes)
            .receive(on: RunLoop.main)
            .sink { [weak self] _, _ in
                guard let self else { return }
                self.files.setFolders(self.folderStacks)
                if let open = self.openStack?.folderPath, !self.settings.folderStacks.contains(open) {
                    self.closePopover()
                }
            }
            .store(in: &cancellables)

        settings.$showWindowPreviews
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] enabled in
                if !enabled { self?.closeStrip(animated: true) }
            }
            .store(in: &cancellables)

        // Attention is watched even while the Dock is hidden: that is when it matters most.
        settings.$showAttention
            .receive(on: RunLoop.main)
            .sink { [weak self] enabled in
                if enabled { self?.attention.start() } else { self?.attention.stop() }
            }
            .store(in: &cancellables)

        settings.$showBadges
            .receive(on: RunLoop.main)
            .sink { [weak self] enabled in
                guard let self else { return }
                if enabled && self.isShown { self.badges.start() } else if !enabled { self.badges.stop() }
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
            self?.checkForFullScreenApp()
        }

        settings.$appearanceTheme
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.updateBackdropMonitoring() }
            .store(in: &cancellables)

        // An open panel follows its content: rows come and go as files are deleted or apps quit.
        // These fire just before the change is published, so the window and content move together.
        files.$contents
            .dropFirst()
            .sink { [weak self] contents in
                guard let self, let path = self.openStack?.folderPath else { return }
                self.popover.resize(to: FolderStackView.preferredSize(entryCount: contents[path]?.count ?? 0))
            }
            .store(in: &cancellables)
        appManager.$trayItems
            .dropFirst()
            .sink { [weak self] items in
                guard let self, self.openStack == .trayStack else { return }
                self.popover.resize(to: TrayStackView.preferredSize(itemCount: items.count, showsHint: self.openTrayShowsHint))
            }
            .store(in: &cancellables)

        popover.onClose = { [weak self] in
            guard let self else { return }
            self.openStack = nil
            self.release(.popover)
            // A file was opened, or the click went elsewhere: that is the end of it.
            if !self.isClosingPopoverByKey { self.endKeyboard() }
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
        let insideStrip = stripRectOnScreen?.contains(point) ?? false
        if !isMouseSessionActive {
            setPanelInteractive(inside || insideStrip)
        }
        updateStripPointer(at: point, isOverBar: inside)
        guard inside, dragState == nil, !holdReasons.contains(.contextMenu) else {
            // A nudge of the mouse elsewhere doesn't undo what the arrow keys chose.
            if keyboardSlot == nil { setHover(nil, mainOffset: nil) }
            return
        }
        // On the Dock itself the pointer takes over, and hides it again on leaving as usual.
        endKeyboard()
        setHover(slot(atScreenPoint: point)?.kind, mainOffset: layout.mainOffset(of: barLocal(point)))
    }

    private func setPanelInteractive(_ interactive: Bool) {
        if panel.ignoresMouseEvents == interactive {
            panel.ignoresMouseEvents = !interactive
        }
    }

    private func setHover(_ slot: DockSlotKind?, mainOffset: CGFloat?, byKeyboard: Bool = false) {
        if hoveredSlot != slot {
            if slot != nil { HapticsManager.shared.hoverTick() }
            withAnimation(DockMotion.track) {
                hoveredSlot = slot
            }
            if !byKeyboard { hoverChangedForStrip(slot) }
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

    /// Hotkey: show the Dock in place and hand it the keyboard, or tuck it away. A Dock that is
    /// always on screen just takes and gives back the keyboard.
    func toggleSummon() {
        if isUsingKeyboard {
            leaveByKeyboard()
            return
        }
        let decision = engine.toggleSummon(at: Self.now)
        apply(decision)
        if decision != .hide, isShown { beginKeyboard() }
    }

    // MARK: - Keyboard

    private var isUsingKeyboard: Bool { holdReasons.contains(.keyboard) }

    private func beginKeyboard() {
        let catcher = keyCatcher ?? DockKeyCatcher()
        keyCatcher = catcher
        catcher.onKey = { [weak self] event in self?.handleKey(event) }
        catcher.onLoseKeyboard = { [weak self] in
            guard let self, self.isUsingKeyboard else { return }
            self.endKeyboard()
            self.apply(self.engine.outsideClick())
        }
        typeSelect.reset()
        hold(.keyboard)
        let glass = glassRectOnScreen()
        catcher.take(at: CGPoint(x: glass.midX, y: glass.midY))
    }

    /// Gives the keyboard back to the app in front.
    private func endKeyboard() {
        guard isUsingKeyboard else { return }
        if keyboardSlot != nil {
            keyboardSlot = nil
            setHover(nil, mainOffset: nil)
        }
        release(.keyboard)
        keyCatcher?.orderOut(nil)
    }

    private func leaveByKeyboard() {
        endKeyboard()
        apply(engine.forceHide())
    }

    private func handleKey(_ event: NSEvent) {
        guard let command = DockKeyCommand(
            keyCode: Int(event.keyCode),
            characters: event.charactersIgnoringModifiers ?? "",
            modifiers: event.modifierFlags
        ) else { return }
        perform(command, modifiers: event.modifierFlags)
    }

    func perform(_ command: DockKeyCommand, modifiers: NSEvent.ModifierFlags = []) {
        let kinds = layout.slots.map(\.kind)
        guard isUsingKeyboard, !kinds.isEmpty else { return }
        let current = keyboardSlot.flatMap(kinds.firstIndex)
        // The first arrow lands on the app in use, so its neighbours are one press away.
        let start = kinds.firstIndex { kind in kind.appID.flatMap(appManager.item)?.isActive ?? false } ?? 0

        switch command {
        case .previous: select(kinds[current.map { ($0 + kinds.count - 1) % kinds.count } ?? start])
        case .next: select(kinds[current.map { ($0 + 1) % kinds.count } ?? start])
        case .first: select(kinds[0])
        case .last: select(kinds[kinds.count - 1])
        case .type(let text):
            let query = typeSelect.append(text, at: Self.now)
            if let index = DockTypeSelect.match(query, in: kinds.map(searchNames)) { select(kinds[index]) }
        case .dismiss:
            if popover.isShown { closePopoverByKey() } else { leaveByKeyboard() }
        case .open:
            guard let kind = keyboardSlot else { return }
            if kind.isStack {
                isClosingPopoverByKey = true
                toggleStack(kind)
                isClosingPopoverByKey = false
            } else {
                endKeyboard()
                performClick(on: kind, modifiers: modifiers)
                apply(engine.forceHide())
            }
        }
    }

    private func select(_ kind: DockSlotKind) {
        guard let slot = layout.slot(for: kind) else { return }
        if popover.isShown, openStack != kind { closePopoverByKey() }
        keyboardSlot = kind
        setHover(kind, mainOffset: slot.mainCenter(vertical: layout.isVertical), byKeyboard: true)
        let spoken = [title(of: kind), accessibilityValue(of: kind)].compactMap { $0 }.joined(separator: "，")
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
            .announcement: spoken, .priority: NSAccessibilityPriorityLevel.high.rawValue,
        ])
    }

    private func closePopoverByKey() {
        isClosingPopoverByKey = true
        closePopover()
        isClosingPopoverByKey = false
    }

    private func searchNames(for kind: DockSlotKind) -> [String] {
        let fileName: String?
        if let id = kind.appID {
            fileName = appManager.item(withID: id)?.appURL.deletingPathExtension().lastPathComponent
        } else {
            fileName = kind.folderPath.map { ($0 as NSString).lastPathComponent }
        }
        return [title(of: kind), fileName].compactMap { $0 }
    }

    // MARK: - Names & Accessibility

    /// A tile's name, for its label, VoiceOver and type-to-select.
    func title(of kind: DockSlotKind) -> String? {
        switch kind {
        case .app(let id):
            return appManager.item(withID: id)?.name
        case .trayStack:
            return "菜单栏应用 · \(appManager.trayItems.count)"
        case .folder(let path):
            guard path != DockPanelMetrics.externalFolderPlaceholderID else { return nil }
            return FileManager.default.displayName(atPath: path)
        case .trash:
            return "废纸篓"
        }
    }

    private func accessibilityValue(of kind: DockSlotKind) -> String? {
        switch kind {
        case .app(let id):
            guard let item = appManager.item(withID: id) else { return nil }
            return DockTileDescription.value(
                for: item,
                badge: settings.showBadges ? badges.badge(for: item) : nil,
                isLaunching: appManager.launchingIDs.contains(id),
                isRequestingAttention: settings.showAttention && attention.isRequesting(item)
            )
        case .folder: return "文件夹堆栈"
        case .trash: return files.isTrashFull ? "有内容" : "空"
        case .trayStack: return nil
        }
    }

    /// The Dock's tiles as buttons for VoiceOver and other assistive technologies. A tile keeps its
    /// element for as long as it is on the Dock, so VoiceOver's cursor stays put as others move.
    func accessibilityTiles(in view: NSView) -> [DockAccessibilityElement] {
        guard isShown else { return [] }
        let kinds = layout.slots.map(\.kind).filter { title(of: $0) != nil }
        accessibilityTiles = accessibilityTiles.filter { kinds.contains($0.key) }
        return kinds.map { kind in
            if let known = accessibilityTiles[kind] { return known }
            let element = DockAccessibilityElement(parent: view, source: .init(
                label: { [weak self] in self?.title(of: kind) },
                value: { [weak self] in self?.accessibilityValue(of: kind) },
                frame: { [weak self] in self?.layout.slot(for: kind).map { self?.screenRect(of: $0) ?? .zero } ?? .zero },
                press: { [weak self] in self?.performClick(on: kind, modifiers: []) },
                showMenu: { [weak self, weak view] in
                    // Menus block until dismissed; let the assistive request return first.
                    DispatchQueue.main.async {
                        guard let self, let view, let slot = self.layout.slot(for: kind) else { return }
                        self.showAccessibilityMenu(for: slot, in: view)
                    }
                }
            ))
            accessibilityTiles[kind] = element
            return element
        }
    }

    private func showAccessibilityMenu(for slot: DockSlot, in view: NSView) {
        guard let window = view.window else { return }
        let rect = screenRect(of: slot)
        let point = window.convertPoint(fromScreen: CGPoint(x: rect.midX, y: rect.midY))
        guard let event = NSEvent.mouseEvent(
            with: .rightMouseDown, location: point, modifierFlags: [], timestamp: Self.now,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ) else { return }
        showContextMenu(for: slot.kind, event: event, in: view)
    }

    /// The open window strip's previews as buttons.
    func accessibilityWindowCards(in view: NSView) -> [DockAccessibilityElement] {
        guard let strip = windowStrip, strip.phase == .open else {
            accessibilityCards = (nil, [])
            return []
        }
        if accessibilityCards.strip == strip.cards { return accessibilityCards.elements }
        let elements = zip(strip.cards, strip.layout.cards).map { card, geometry in
            let place: String?
            switch card.location {
            case .current: place = nil
            case .minimized: place = "已最小化"
            case .otherSpace: place = "在其他桌面"
            }
            return DockAccessibilityElement(parent: view, source: .init(
                label: { card.title },
                value: { place },
                frame: { [weak self] in
                    guard let self, let current = self.windowStrip else { return .zero }
                    return self.panelRectToScreen(geometry.frame.offsetBy(dx: current.frame.minX, dy: current.frame.minY))
                },
                press: { [weak self] in self?.focusWindow(card, of: strip) }
            ))
        }
        accessibilityCards = (strip.cards, elements)
        return elements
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
            if settings.showBadges { badges.start() }
            panel.orderFrontRegardless()
            HapticsManager.shared.expand()
        } else {
            endKeyboard()
            closePopover()
            closeStrip(animated: false)
            badges.stop()
            setHover(nil, mainOffset: nil)
            setPanelInteractive(false)
            checkForFullScreenApp()
        }
        if animated {
            let animation: Animation = shown
                ? DockMotion.settle
                : .easeIn(duration: 0.18)
            withAnimation(animation) { isShown = shown }
        } else {
            isShown = shown
        }
        updateBackdropMonitoring()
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

    // MARK: - What Lies Under The Bar

    /// See-through glass is only legible over the desktop. While such a bar is on screen, watch for
    /// windows under it, so the glass can frost over before their text runs through the icons.
    private func updateBackdropMonitoring() {
        backdropTimer?.invalidate()
        backdropTimer = nil
        guard isShown, settings.appearanceTheme == .clearGlass else { return }
        evaluateBackdrop()
        let timer = Timer(timeInterval: 0.4, repeats: true) { [weak self] _ in
            self?.evaluateBackdrop()
        }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
        backdropTimer = timer
    }

    private func evaluateBackdrop() {
        // Reduce Transparency asks for the same calm ground wherever the Dock is.
        let over = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
            || WindowOverlapProbe.anyWindowLies(under: glassRectOnScreen())
        if over != isOverWindow { isOverWindow = over }
    }

    // MARK: - Full-Screen Apps

    /// Nothing polls for this: apps enter and leave full screen with a change of Space, of active
    /// app, or of the system's presentation options.
    private func watchForFullScreenApps() {
        let center = NSWorkspace.shared.notificationCenter
        workspaceObservers = [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didActivateApplicationNotification].map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.checkForFullScreenApp()
            }
        }
        presentationObservation = NSApp.observe(\.currentSystemPresentationOptions) { [weak self] _, _ in
            DispatchQueue.main.async { self?.checkForFullScreenApp() }
        }
        checkForFullScreenApp()
    }

    /// Checks now, and again once the window has finished zooming in or out.
    private func checkForFullScreenApp() {
        fullScreenChecks.forEach { $0.cancel() }
        fullScreenChecks = [0, 0.4, 1.2].map { delay in
            let check = DispatchWorkItem { [weak self] in
                guard let self else { return }
                let covered = FullScreenProbe.isFullScreen(on: self.currentScreen)
                if covered != self.isUnderFullScreenApp { self.isUnderFullScreenApp = covered }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: check)
            return check
        }
    }

    // MARK: - Mouse Input From The Bar

    func mouseDown(event: NSEvent, in view: NSView) {
        endKeyboard()
        let slot = slot(atScreenPoint: NSEvent.mouseLocation)
        if event.modifierFlags.contains(.control) {
            showContextMenu(for: slot?.kind, event: event, in: view)
            return
        }
        if popover.isShown && slot?.kind != openStack {
            closePopover()
        }
        closeStrip(animated: true)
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
                  let source = dragSource(for: pressed) else { return }
            hold(.drag)
            closePopover()
            closeStrip(animated: false)
            setHover(nil, mainOffset: nil)
            dragState = DockDragState(source: source, panelPoint: panelLocal(point), isRemoving: false)
            updateItemDrag(to: point, isPickup: true)
            return
        }
        updateItemDrag(to: point)
    }

    /// Apps and folder stacks can be picked up; the tray and the Trash stay put.
    private func dragSource(for kind: DockSlotKind) -> DockDragState.Source? {
        switch kind {
        case .app(let id):
            guard !appManager.isSelf(id), let item = appManager.item(withID: id) else { return nil }
            return .dockItem(id: id, wasPinned: item.isPinned)
        case .folder(let path):
            return .dockFolder(path: path)
        case .trayStack, .trash:
            return nil
        }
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
        case .app(let id):
            HapticsManager.shared.confirm()
            if appManager.isSelf(id) {
                openPreferences()
                return
            }
            guard let item = appManager.item(withID: id) else { return }
            appManager.activateOrLaunch(item, modifiers: modifiers)
        case .trayStack, .folder:
            toggleStack(kind)
        case .trash:
            HapticsManager.shared.confirm()
            files.openTrash()
        }
    }

    // MARK: - Drag Reordering

    private func updateItemDrag(to point: CGPoint, isPickup: Bool = false) {
        guard var state = dragState else { return }
        let base = baseLayout
        let local = barLocal(point, in: base)
        let interior = base.interiorDistance(of: local)
        let main = base.mainOffset(of: local)

        state.panelPoint = panelLocal(point)
        let previous = dragState

        switch state.source {
        case .dockItem(let id, let wasPinned):
            state.isRemoving = wasPinned && interior > DockPanelMetrics.removeDistance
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
        case .dockFolder(let path):
            state.isRemoving = interior > DockPanelMetrics.removeDistance
            state.targetFolderIndex = state.isRemoving
                ? nil
                : base.folderInsertionIndex(forMainOffset: main, excluding: path)
        case .externalApplication, .externalFolder:
            return // Follow the system's drag session instead (draggingUpdated).
        }
        // Lifting a tile out of its own place is not a move yet, so it gives no tick.
        if !isPickup, previous?.targetPinnedIndex != state.targetPinnedIndex
            || previous?.targetFolderIndex != state.targetFolderIndex {
            HapticsManager.shared.snap()
        }

        withAnimation(DockMotion.settle) {
            dragState = state
            recomputeLayout()
        }
    }

    private func finishItemDrag() {
        guard let state = dragState else { return }
        switch state.source {
        case .dockItem(let id, let wasPinned):
            guard let item = appManager.item(withID: id) else { break }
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
        case .dockFolder(let path):
            if state.isRemoving {
                settings.removeFolderStack(path)
                HapticsManager.shared.snap()
            } else if let index = state.targetFolderIndex {
                settings.moveFolderStack(path, toVisibleIndex: index, among: visibleFolders)
                HapticsManager.shared.confirm()
            }
        case .externalApplication, .externalFolder:
            break
        }
        clearDrag()
    }

    private func clearDrag() {
        withAnimation(DockMotion.settle) {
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
        let hit = base.slot(at: local)
        let hitKind = hit?.kind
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
                withAnimation(DockMotion.settle) {
                    dragState = state
                    dropTarget = nil
                    recomputeLayout()
                }
            }
            return .copy
        }

        // A single folder dropped anywhere but an app or the Trash becomes a stack, like the native
        // Dock — unless it is held right over a stack that can take it in.
        let entersStack: Bool
        if let hit, let path = hit.kind.folderPath, base.isOverMiddle(of: hit, mainOffset: base.mainOffset(of: local)) {
            entersStack = Self.folderDropAction(for: urls, into: path, allowed: allowedOperations) != nil
        } else {
            entersStack = false
        }
        if urls.count == 1, let folder = urls.first, Self.isPlainFolder(folder), !entersStack,
           hitKind?.appID == nil, hitKind != .trash, !settings.folderStacks.contains(folder.standardizedFileURL.path) {
            let state = DockDragState(
                source: .externalFolder(folder),
                panelPoint: panelLocal(screenPoint),
                targetPinnedIndex: nil,
                isRemoving: false
            )
            if state != dragState {
                withAnimation(DockMotion.settle) {
                    dragState = state
                    dropTarget = nil
                    recomputeLayout()
                }
            }
            return .link
        }

        if dragState != nil {
            withAnimation(DockMotion.settle) {
                dragState = nil
                recomputeLayout()
            }
        }
        let target = layout.slot(at: barLocal(screenPoint))?.kind
        let operation: NSDragOperation
        switch target {
        case .app(let id)?:
            operation = appManager.isSelf(id) ? [] : .copy
        case .trash?:
            operation = allowedOperations.contains(.move) ? .move : .generic
        case .folder(let path)?:
            folderDropAction = Self.folderDropAction(for: urls, into: path, allowed: allowedOperations)
            switch folderDropAction {
            case .move?: operation = allowedOperations.contains(.move) ? .move : .generic
            case .copy?: operation = .copy
            case nil: operation = []
            }
        default:
            operation = []
        }
        let newTarget = operation.isEmpty ? nil : target
        if dropTarget != newTarget {
            withAnimation(DockMotion.track) { dropTarget = newTarget }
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
        if let state = dragState, case .externalFolder(let url) = state.source {
            addFolderStack(url)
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
        case .folder(let path)?:
            guard let action = folderDropAction else { return false }
            files.drop(urls, into: path, action: action) { [weak self] failures in
                self?.reportFailedDrop(failures, into: path)
            }
            HapticsManager.shared.confirm()
            return true
        default:
            return false
        }
    }

    func endExternalDrop() {
        withAnimation(DockMotion.settle) {
            dropTarget = nil
            switch dragState?.source {
            case .externalApplication?, .externalFolder?:
                dragState = nil
            default:
                break
            }
            recomputeLayout()
        }
        release(.externalDrop)
    }

    private static func folderDropAction(for urls: [URL], into path: String, allowed: NSDragOperation) -> FolderDrop.Action? {
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        let accepted = FolderDrop.accepted(urls, into: folder)
        guard !accepted.isEmpty else { return nil }
        return FolderDrop.action(allowed: allowed, isSameVolume: FolderDrop.isSameVolume(accepted, as: folder))
    }

    private func reportFailedDrop(_ failures: [(url: URL, error: Error)], into path: String) {
        guard let first = failures.first else { return }
        let folder = FileManager.default.displayName(atPath: path)
        let alert = NSAlert()
        alert.messageText = failures.count == 1
            ? "没能把“\(first.url.lastPathComponent)”放进“\(folder)”"
            : "有 \(failures.count) 个项目没能放进“\(folder)”"
        alert.informativeText = first.error.localizedDescription
        alert.alertStyle = .warning
        alert.addButton(withTitle: "好")
        NSApp.activate()
        alert.window.level = .modalPanel
        alert.runModal()
    }

    func addFolderStack(_ url: URL) {
        let path = url.standardizedFileURL.path
        guard !settings.folderStacks.contains(path) else { return }
        settings.folderStacks.append(path)
    }

    private static func isPlainFolder(_ url: URL) -> Bool {
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        return (values?.isDirectory ?? false) && !(values?.isPackage ?? false)
    }

    private func isAlreadyPinned(_ url: URL) -> Bool {
        let bundleID = Bundle(url: url)?.bundleIdentifier
        return appManager.pinnedItems.contains { item in
            if let bundleID, item.bundleID == bundleID { return true }
            return item.appURL.standardizedFileURL == url.standardizedFileURL
        }
    }

    // MARK: - Window Strip

    private var stripMaxLength: CGFloat {
        let inset = DockPanelMetrics.stripEdgeInset * 2
        return layout.isVertical ? panelSize.height - inset : panelSize.width - inset
    }

    /// Strip frame in screen coordinates, while it is open.
    private var stripRectOnScreen: CGRect? {
        guard let strip = windowStrip, strip.phase == .open else { return nil }
        return panelRectToScreen(strip.frame)
    }

    /// The strip plus the corridor between it and the bar: moving through it keeps the strip open.
    private var stripKeepRect: CGRect? {
        guard let strip = stripRectOnScreen else { return nil }
        let glass = glassRectOnScreen()
        let corridor: CGRect
        switch settings.dockEdge {
        case .bottom:
            corridor = CGRect(x: strip.minX, y: glass.maxY - 4, width: strip.width, height: max(0, strip.minY - glass.maxY) + 8)
        case .left:
            corridor = CGRect(x: glass.maxX - 4, y: strip.minY, width: max(0, strip.minX - glass.maxX) + 8, height: strip.height)
        case .right:
            corridor = CGRect(x: strip.maxX - 4, y: strip.minY, width: max(0, glass.minX - strip.maxX) + 8, height: strip.height)
        }
        return strip.union(corridor).insetBy(dx: -10, dy: -10)
    }

    private func panelRectToScreen(_ rect: CGRect) -> CGRect {
        let frame = panel.frame
        return CGRect(x: frame.minX + rect.minX, y: frame.maxY - rect.maxY, width: rect.width, height: rect.height)
    }

    private func stripLocal(_ screenPoint: CGPoint, in rect: CGRect) -> CGPoint {
        CGPoint(x: screenPoint.x - rect.minX, y: rect.maxY - screenPoint.y)
    }

    /// Where the strip sits (beyond the hovered icon) and the droplet it grows from (on the bar).
    private func stripFrames(for size: CGSize, anchor slot: DockSlot) -> (frame: CGRect, bud: CGRect) {
        let bar = barFrame
        let gap = DockPanelMetrics.stripGap + interiorLift
        let inset = DockPanelMetrics.stripEdgeInset
        // The droplet floats where the name label sits, never touching the bar.
        let budGap: CGFloat = 10 + interiorLift
        let center = displayedCenter(of: slot)
        switch layout.edge {
        case .bottom:
            let centerX = bar.minX + center.x
            let x = min(max(centerX - size.width / 2, inset), panelSize.width - size.width - inset)
            let frame = CGRect(x: x, y: bar.minY - gap - size.height, width: size.width, height: size.height)
            return (frame, CGRect(x: centerX - 18, y: bar.minY - budGap - 14, width: 36, height: 14))
        case .left:
            let centerY = bar.minY + center.y
            let y = min(max(centerY - size.height / 2, inset), panelSize.height - size.height - inset)
            let frame = CGRect(x: bar.maxX + gap, y: y, width: size.width, height: size.height)
            return (frame, CGRect(x: bar.maxX + budGap, y: centerY - 18, width: 14, height: 36))
        case .right:
            let centerY = bar.minY + center.y
            let y = min(max(centerY - size.height / 2, inset), panelSize.height - size.height - inset)
            let frame = CGRect(x: bar.minX - gap - size.width, y: y, width: size.width, height: size.height)
            return (frame, CGRect(x: bar.minX - budGap - 14, y: centerY - 18, width: 14, height: 36))
        }
    }

    private func reanchorStrip() {
        guard var strip = windowStrip else { return }
        guard let slot = layout.slot(for: .app(strip.appID)) else {
            closeStrip(animated: false)
            return
        }
        let frames = stripFrames(for: strip.layout.size, anchor: slot)
        guard frames.frame != strip.frame || frames.bud != strip.budFrame else { return }
        strip.frame = frames.frame
        strip.budFrame = frames.bud
        windowStrip = strip
    }

    /// Hovering a running app starts the dwell; once a strip is open, moving to another
    /// running app switches immediately and the glass morphs across.
    private func hoverChangedForStrip(_ slot: DockSlotKind?) {
        stripDwellWork?.cancel()
        stripDwellWork = nil
        guard settings.showWindowPreviews, dragState == nil,
              case .app(let id)? = slot, !appManager.isSelf(id),
              let item = appManager.item(withID: id),
              item.isRunning, !item.isBackgroundOnly else { return }
        if let strip = windowStrip, strip.appID == id, strip.phase == .open {
            cancelStripClose()
            return
        }
        if windowStrip != nil {
            openStrip(forAppID: id)
            return
        }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.hoveredSlot == .app(id) else { return }
            self.openStrip(forAppID: id)
        }
        stripDwellWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + DockPanelMetrics.stripDwell, execute: work)
    }

    private func openStrip(forAppID id: String) {
        guard isShown, dragState == nil, !holdReasons.contains(.contextMenu),
              let item = appManager.item(withID: id), let pid = item.pid else { return }
        stripToken += 1
        let token = stripToken
        previews.loadWindows(pid: pid, appName: item.name) { [weak self] snapshot in
            guard let self, token == self.stripToken, self.isShown else { return }
            self.presentStrip(appID: id, appName: item.name, pid: pid, snapshot: snapshot)
        }
    }

    private func presentStrip(appID: String, appName: String, pid: pid_t, snapshot: WindowPreviewService.Snapshot) {
        guard !snapshot.cards.isEmpty, let slot = layout.slot(for: .app(appID)) else {
            if windowStrip?.appID == appID { closeStrip(animated: true) }
            return
        }
        stripWindows = snapshot.axWindows
        let stripLayout = WindowStripLayout.make(
            aspectRatios: snapshot.cards.map(\.aspectRatio),
            vertical: layout.isVertical,
            maxLength: stripMaxLength
        )
        let frames = stripFrames(for: stripLayout.size, anchor: slot)
        var state = WindowStripState(
            appID: appID,
            appName: appName,
            pid: pid,
            cards: Array(snapshot.cards.prefix(stripLayout.cards.count)),
            layout: stripLayout,
            frame: frames.frame,
            budFrame: frames.bud,
            phase: .open,
            hoveredCard: nil,
            isHoveringClose: false
        )
        cancelStripClose()

        if let existing = windowStrip, existing.phase == .open {
            if existing.appID == appID {
                state.hoveredCard = existing.hoveredCard.flatMap { $0 < state.cards.count ? $0 : nil }
            }
            withAnimation(DockMotion.settle) {
                windowStrip = state
            }
            return
        }

        // Start as a droplet on the bar, then let the glass grow into the strip.
        state.phase = .bud
        windowStrip = state
        DispatchQueue.main.async { [weak self] in
            guard let self, var current = self.windowStrip, current.appID == appID, current.phase == .bud else { return }
            current.phase = .open
            withAnimation(DockMotion.flow) {
                self.windowStrip = current
            }
        }
    }

    func closeStrip(animated: Bool) {
        stripToken += 1
        stripDwellWork?.cancel()
        stripDwellWork = nil
        cancelStripClose()
        previews.cancelLoading()
        guard var strip = windowStrip else { return }
        guard animated, strip.phase == .open else {
            windowStrip = nil
            stripWindows = []
            return
        }
        strip.phase = .bud
        strip.hoveredCard = nil
        withAnimation(.easeIn(duration: 0.18)) {
            windowStrip = strip
        }
        let appID = strip.appID
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self, let current = self.windowStrip, current.appID == appID, current.phase == .bud else { return }
            withAnimation(.easeOut(duration: 0.12)) {
                self.windowStrip = nil
            }
            self.stripWindows = []
        }
    }

    private func scheduleStripClose() {
        guard stripCloseWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            self?.stripCloseWork = nil
            self?.closeStrip(animated: true)
        }
        stripCloseWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + DockPanelMetrics.stripCloseDelay, execute: work)
    }

    private func cancelStripClose() {
        stripCloseWork?.cancel()
        stripCloseWork = nil
    }

    /// Card hover inside the strip, and whether the pointer still belongs to it.
    private func updateStripPointer(at point: CGPoint, isOverBar: Bool) {
        guard var strip = windowStrip, strip.phase == .open, let rect = stripRectOnScreen else { return }

        let local = stripLocal(point, in: rect)
        let index = rect.contains(point) ? strip.layout.cardIndex(at: local) : nil
        let onClose = index.map { strip.layout.isCloseButton(at: local, card: $0) } ?? false
        if strip.hoveredCard != index || strip.isHoveringClose != onClose {
            if index != nil && index != strip.hoveredCard { HapticsManager.shared.hoverTick() }
            strip.hoveredCard = index
            strip.isHoveringClose = onClose
            withAnimation(DockMotion.track) {
                windowStrip = strip
            }
        }

        // Over the strip, the corridor, or any running app (which switches the strip): stay.
        let overRunningApp = isOverBar && isOverRunningWindowApp(point)
        if overRunningApp || (stripKeepRect?.contains(point) ?? false) {
            cancelStripClose()
        } else {
            scheduleStripClose()
        }
    }

    private func isOverRunningWindowApp(_ point: CGPoint) -> Bool {
        guard case .app(let id)? = slot(atScreenPoint: point)?.kind,
              let item = appManager.item(withID: id) else { return false }
        return item.isRunning && !item.isBackgroundOnly
    }

    private func stripWindow(for card: WindowCardModel) -> AppWindowInfo? {
        guard let index = card.axIndex, stripWindows.indices.contains(index) else { return nil }
        return stripWindows[index]
    }

    private func stripCard(at screenPoint: CGPoint) -> (index: Int, onClose: Bool)? {
        guard let strip = windowStrip, strip.phase == .open, let rect = stripRectOnScreen else { return nil }
        let local = stripLocal(screenPoint, in: rect)
        guard let index = strip.layout.cardIndex(at: local), strip.cards.indices.contains(index) else { return nil }
        return (index, strip.layout.isCloseButton(at: local, card: index))
    }

    func stripMouseUp(event: NSEvent) {
        guard let strip = windowStrip, let hit = stripCard(at: NSEvent.mouseLocation) else { return }
        let card = strip.cards[hit.index]
        if hit.onClose, stripWindow(for: card) != nil {
            closeWindow(card, of: strip)
        } else {
            focusWindow(card, of: strip)
        }
    }

    func stripRightMouseDown(event: NSEvent, in view: NSView) {
        guard let strip = windowStrip, let hit = stripCard(at: NSEvent.mouseLocation) else { return }
        let card = strip.cards[hit.index]
        let menu = NSMenu(title: card.title)
        menu.addItem(ClosureMenuItem(title: "切换到此窗口") { [weak self] in self?.focusWindow(card, of: strip) })
        if let window = stripWindow(for: card) {
            let minimized = card.location == .minimized
            menu.addItem(ClosureMenuItem(title: minimized ? "取消最小化" : "最小化") { [weak self] in
                self?.accessibility.setMinimized(window, !minimized)
                self?.refreshStrip(appID: strip.appID, after: 0.35)
            })
            menu.addItem(.separator())
            menu.addItem(ClosureMenuItem(title: "关闭窗口") { [weak self] in self?.closeWindow(card, of: strip) })
        }
        hold(.contextMenu)
        NSMenu.popUpContextMenu(menu, with: event, for: view)
        release(.contextMenu)
    }

    private func focusWindow(_ card: WindowCardModel, of strip: WindowStripState) {
        HapticsManager.shared.confirm()
        if let window = stripWindow(for: card) {
            accessibility.focus(window, pid: strip.pid)
        } else if !accessibility.activate(pid: strip.pid), let item = appManager.item(withID: strip.appID) {
            appManager.activateOrLaunch(item)
        }
        closeStrip(animated: true)
    }

    private func closeWindow(_ card: WindowCardModel, of strip: WindowStripState) {
        guard let window = stripWindow(for: card) else { return }
        accessibility.close(window)
        HapticsManager.shared.snap()
        refreshStrip(appID: strip.appID, after: 0.35)
    }

    private func refreshStrip(appID: String, after delay: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.windowStrip?.appID == appID else { return }
            self.openStrip(forAppID: appID)
        }
    }

    // MARK: - Downloads Stack

    /// Opens (or closes) the panel of a stack tile. Opening one stack closes the other.
    func toggleStack(_ kind: DockSlotKind) {
        closeStrip(animated: false)
        let wasOpen = openStack
        if popover.isShown {
            closePopover()
        }
        guard wasOpen != kind, let slot = layout.slot(for: kind) else { return }
        HapticsManager.shared.confirm()
        hold(.popover)
        openStack = kind
        switch kind {
        case .folder(let path):
            showFolderPanel(path: path, anchor: slot)
        case .trayStack:
            showTrayPanel(anchor: slot)
        case .app, .trash:
            break
        }
    }

    private func showTrayPanel(anchor slot: DockSlot) {
        let showsHint = settings.trayHintShows < DockPanelMetrics.trayHintLimit
        if showsHint {
            settings.trayHintShows += 1
        }
        openTrayShowsHint = showsHint
        let content = TrayStackView(
            appManager: appManager,
            theme: settings.appearanceTheme,
            showsHint: showsHint,
            onOpenMenu: { [weak self] item in
                self?.closePopover()
                HapticsManager.shared.confirm()
                self?.appManager.activateOrLaunch(item)
            },
            onShowApp: { [weak self] item in
                self?.closePopover()
                self?.appManager.reopenApp(item)
            },
            onPin: { [weak self] item in
                self?.appManager.pin(item, at: nil)
            },
            onHide: { [weak self] item in
                self?.appManager.hideFromTray(item)
            },
            onQuit: { [weak self] item in
                self?.appManager.quitApp(item, force: false)
            },
            onManage: { [weak self] in
                self?.openPreferences(tab: .content)
            }
        )
        popover.show(
            content: content,
            size: TrayStackView.preferredSize(itemCount: appManager.trayItems.count, showsHint: showsHint),
            anchor: screenRect(of: slot),
            edge: settings.dockEdge,
            screen: currentScreen
        )
    }

    private func showFolderPanel(path: String, anchor slot: DockSlot) {
        let folder = FolderStack(path: path, sortMode: settings.sortMode(forFolder: path))
        files.refresh(folderAt: path)
        let content = FolderStackView(
            folder: folder,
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
                self?.files.openFolder(path)
                self?.closePopover()
            }
        )
        popover.show(
            content: content,
            size: FolderStackView.preferredSize(entryCount: files.entries(for: path).count),
            anchor: screenRect(of: slot),
            edge: settings.dockEdge,
            screen: currentScreen
        )
    }

    func closePopover() {
        guard popover.isShown else { return }
        popover.close()
    }

    // MARK: - Trash

    /// Emptying the Trash is irreversible, so it always goes through an explicit confirmation.
    func confirmEmptyTrash() {
        let alert = NSAlert()
        alert.messageText = "要清倒废纸篓吗？"
        alert.informativeText = "废纸篓中的所有项目都会被永久抹掉，此操作无法撤销。"
        alert.alertStyle = .warning
        let confirm = alert.addButton(withTitle: "清倒废纸篓")
        confirm.hasDestructiveAction = true
        alert.addButton(withTitle: "取消")
        NSApp.activate()
        alert.window.level = .modalPanel
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        files.emptyTrash { succeeded in
            guard !succeeded else {
                HapticsManager.shared.confirm()
                return
            }
            let failure = NSAlert()
            failure.messageText = "没能清倒废纸篓"
            failure.informativeText = "请在「系统设置 → 隐私与安全性 → 自动化」中允许 OrbDock 控制“访达”，然后再试一次。"
            failure.alertStyle = .informational
            failure.addButton(withTitle: "打开系统设置")
            failure.addButton(withTitle: "好")
            failure.window.level = .modalPanel
            if failure.runModal() == .alertFirstButtonReturn {
                PrivacySettingsPane.automation.open()
            }
        }
    }

    // MARK: - Context Menus

    private func showContextMenu(for kind: DockSlotKind?, event: NSEvent, in view: NSView) {
        endKeyboard()
        closePopover()
        closeStrip(animated: false)
        let menu: NSMenu
        switch kind {
        case .app(let id)? where appManager.isSelf(id):
            menu = DockMenus.selfMenu(controller: self)
        case .app(let id)?:
            guard let item = appManager.item(withID: id) else { return }
            menu = DockMenus.appMenu(for: item, controller: self)
        case .trayStack?:
            menu = DockMenus.trayStackMenu(controller: self)
        case .folder(let path)?:
            menu = DockMenus.folderMenu(path: path, controller: self)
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

    func openPreferences(tab: PreferencesTab? = nil) {
        closePopover()
        onOpenPreferences?(tab)
    }

    func closePreferences() {
        onClosePreferences?()
    }
}

// MARK: - Helpers

extension NSScreen {
    var displayID: CGDirectDisplayID? {
        deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }
}

/// The ordinary windows on screen right now, by bounds alone, which need no Screen Recording permission.
struct OnScreenWindow {
    let pid: pid_t
    /// Cocoa coordinates (origin bottom-left of the primary display).
    let frame: CGRect

    static func all() -> [OnScreenWindow] {
        guard let primaryHeight = NSScreen.screens.first?.frame.maxY,
              let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return [] }
        return info.compactMap { window in
            guard let pid = window[kCGWindowOwnerPID as String] as? pid_t,
                  (window[kCGWindowLayer as String] as? Int) == 0,
                  (window[kCGWindowAlpha as String] as? Double ?? 1) > 0.01,
                  let boundsDict = window[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary) else { return nil }
            // Quartz window bounds use a top-left origin on the primary display.
            return OnScreenWindow(
                pid: pid,
                frame: CGRect(x: bounds.minX, y: primaryHeight - bounds.maxY, width: bounds.width, height: bounds.height)
            )
        }
    }
}

/// Checks what the Dock's place on screen has under it.
enum WindowOverlapProbe {
    /// Whether a window of the frontmost app covers part of `rect`.
    static func frontmostAppOverlaps(_ rect: CGRect) -> Bool {
        guard let frontmost = NSWorkspace.shared.frontmostApplication,
              frontmost.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return false }
        return OnScreenWindow.all().contains { $0.pid == frontmost.processIdentifier && $0.frame.intersects(rect) }
    }

    /// Whether any app's window — OrbDock's own Preferences included — lies under `rect`. A sliver
    /// at the edge of the bar doesn't count: nothing there is behind an icon.
    static func anyWindowLies(under rect: CGRect) -> Bool {
        OnScreenWindow.all().contains { coversEnough($0.frame, of: rect) }
    }

    static func coversEnough(_ window: CGRect, of rect: CGRect) -> Bool {
        let overlap = window.intersection(rect)
        return overlap.width >= 12 && overlap.height >= 12
    }
}

/// Tells a full-screen app (a film, a game, a full-screen window) from a merely maximised one.
enum FullScreenProbe {
    /// - Parameters:
    ///   - topInset: The camera housing's height, which full-screen windows stay below.
    ///   - isSystemFullScreen: The active app is in macOS's own full-screen mode.
    static func fills(window: CGRect, screen: CGRect, topInset: CGFloat, isSystemFullScreen: Bool) -> Bool {
        let tolerance: CGFloat = 1
        // Some players and games cover the whole display themselves, menu bar and all.
        if window.insetBy(dx: -tolerance, dy: -tolerance).contains(screen) { return true }
        // In macOS's full-screen mode the window may share the screen (Split View), so only its
        // height counts. A maximised window can be just as tall, hence the check.
        return isSystemFullScreen
            && window.intersects(screen)
            && window.minY <= screen.minY + tolerance
            && window.maxY >= screen.maxY - topInset - tolerance
    }

    static func isFullScreen(on screen: NSScreen) -> Bool {
        guard let frontmost = NSWorkspace.shared.frontmostApplication else { return false }
        let isSystemFullScreen = NSApp.currentSystemPresentationOptions.contains(.fullScreen)
        return OnScreenWindow.all().contains { window in
            window.pid == frontmost.processIdentifier && fills(
                window: window.frame,
                screen: screen.frame,
                topInset: screen.safeAreaInsets.top,
                isSystemFullScreen: isSystemFullScreen
            )
        }
    }
}
