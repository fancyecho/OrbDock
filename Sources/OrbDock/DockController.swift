import AppKit
import Combine
import OSLog
import SwiftUI

extension NSWindow.Level {
    /// The native Dock's window level (above normal and floating windows, below menus).
    static let orbDock = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)))
    /// Just beneath the Dock: a stack's window reaches over the bar with nothing but its shadow,
    /// which must fall behind the glass and never take a click meant for an icon.
    static let orbDockPopover = NSWindow.Level(rawValue: orbDock.rawValue - 1)
    /// The same two over the native Dock, and with it over Mission Control.
    static let orbDockCovering = NSWindow.Level(rawValue: orbDock.rawValue + 2)
    static let orbDockPopoverCovering = NSWindow.Level(rawValue: orbDock.rawValue + 1)
}

/// The window class of everything OrbDock floats over the screen: the Dock, its stacks.
final class DockPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// A clear sheet that floats over every Space and keeps out of window management.
    convenience init(frame: NSRect, level: NSWindow.Level) {
        self.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        self.level = level
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        hidesOnDeactivate = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    }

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

/// Where a dragged tile would go: a section of the Dock, and a position in it.
struct DockPlace: Equatable {
    let section: DockSection
    let index: Int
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
    /// Nil while the tile is on its way out.
    var place: DockPlace?
    /// Since when the tile has been well clear of the bar.
    var outSince: TimeInterval?

    /// Whether letting go would take the tile off the Dock.
    var isRemoving: Bool { outSince != nil && !staysWhileRunning }

    /// An app that is only here because it is running: carried out, it has nowhere to go but home.
    private var staysWhileRunning: Bool {
        if case .dockItem(_, wasPinned: false) = source { return true }
        return false
    }

    /// The Dock's own tile being dragged, which is in the hand rather than in its place.
    var draggedKind: DockSlotKind? {
        switch source {
        case .dockItem(let id, _): return .app(id)
        case .dockFolder(let path): return .folder(path)
        case .externalApplication, .externalFolder: return nil
        }
    }

    /// Long enough to read "移除". A tile flicked out and let go sooner comes back: nothing leaves
    /// the Dock without having said so.
    static let removalNotice: TimeInterval = 0.15

    /// Tracks how far beyond the bar the tile is. Coming back takes a little more than leaving did,
    /// so a hand resting on the line doesn't flicker between the two.
    mutating func setInteriorDistance(_ distance: CGFloat, at now: TimeInterval) {
        let limit = DockPanelMetrics.removeDistance - (outSince != nil ? DockLayoutMetrics.dragMargin * 2 : 0)
        outSince = distance > limit ? outSince ?? now : nil
    }

    func removesTile(at now: TimeInterval) -> Bool {
        guard isRemoving, let outSince else { return false }
        return now - outSince >= Self.removalNotice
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
    /// How much closer to the screen edge OrbDock stands over the native Dock, which comes up a
    /// point nearer to it.
    static let coverEdgeShift: CGFloat = 2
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
    let systemDockWatcher: SystemDockWatcher
    let held = HeldTile()
    var onOpenPreferences: ((PreferencesTab?) -> Void)?
    var onClosePreferences: (() -> Void)?

    private var panel: DockPanel!
    private var hostingView: FirstMouseHostingView<DockRootView>!
    private let tracker = PointerTracker()
    private let popover = DockPopoverController()
    private lazy var heldPanel = HeldTilePanel(content: HeldTileView(
        held: held, settings: settings, appManager: appManager, badges: badges, files: files
    ))
    /// The dragged tile was let go and is on its way to its place, or out of sight. The drag ends
    /// when it gets there.
    private var dragEnding: DispatchWorkItem?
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
    /// The tile the mouse went down on, which stays the one being pressed wherever the pointer goes.
    private var pressTarget: DockSlotKind?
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
    /// Set while OrbDock stands over the native Dock in Mission Control or App Exposé.
    private var cover: SystemDockCover?
    private let log = Logger(subsystem: "com.orbdock.app", category: "dock")

    private struct SystemDockCover {
        /// OrbDock was tucked away before, and goes back there afterwards.
        let wasHidden: Bool
        /// The user turned to OrbDock last, rather than to a window in Mission Control: an app that
        /// comes to the front now was opened from here.
        var isInUse = false
        var isLeaving = false
    }

    private enum HoldReason: Hashable {
        case pressed
        case contextMenu
        case popover
        case drag
        case externalDrop
        case keyboard
        case coveringSystemDock
    }

    init(
        settings: OrbDockSettings = .shared,
        appManager: AppManager = .shared,
        files: FileStackManager = .shared,
        accessibility: AccessibilityService = .shared,
        systemDock: SystemDockManager = .shared,
        previews: WindowPreviewService = .shared,
        badges: DockBadgeService = .shared,
        attention: DockAttentionService = .shared,
        systemDockWatcher: SystemDockWatcher = .shared
    ) {
        self.settings = settings
        self.appManager = appManager
        self.files = files
        self.accessibility = accessibility
        self.systemDock = systemDock
        self.previews = previews
        self.badges = badges
        self.attention = attention
        self.systemDockWatcher = systemDockWatcher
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
        watchSystemDock()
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
        panel = DockPanel(frame: NSRect(x: 0, y: 0, width: 200, height: 100), level: .orbDock)
        panel.ignoresMouseEvents = true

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
        let frame = restingPanelFrame(on: screen)
        guard cover != nil else { return frame }
        switch settings.dockEdge {
        case .bottom: return frame.offsetBy(dx: 0, dy: -DockPanelMetrics.coverEdgeShift)
        case .left: return frame.offsetBy(dx: -DockPanelMetrics.coverEdgeShift, dy: 0)
        case .right: return frame.offsetBy(dx: DockPanelMetrics.coverEdgeShift, dy: 0)
        }
    }

    private func restingPanelFrame(on screen: NSScreen) -> CGRect {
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
            case .dockItem(let id, _):
                pinned.removeAll { $0 == id }
                running.removeAll { $0 == id }
                insert(id, at: preview.place, pinned: &pinned, running: &running)
            case .externalApplication:
                insert(DockPanelMetrics.externalPlaceholderID, at: preview.place, pinned: &pinned, running: &running)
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

    private func insert(_ id: String, at place: DockPlace?, pinned: inout [String], running: inout [String]) {
        switch place?.section {
        case .pinned?:
            pinned.insert(id, at: min(max(place?.index ?? 0, 0), pinned.count))
        case .running?:
            // OrbDock's own tile, while it shows one, stays at the end.
            let end = running.count - (running.last.map(appManager.isSelf) == true ? 1 : 0)
            running.insert(id, at: min(max(place?.index ?? 0, 0), end))
        default:
            break
        }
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
            if let place = preview?.place {
                folders.insert(path, at: min(max(place.index, 0), folders.count))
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
        guard dragState == nil || dragEnding != nil, let pointer = pointerMainOffset else { return .none }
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
                guard let self else { return }
                self.closePopover()
                self.closeStrip(animated: false)
                self.pushDetector.reset()
                self.systemDock.follow(edge: self.settings.dockEdge)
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
        // A tile on its way down lands on a Dock that holds still.
        guard dragEnding == nil else { return }
        let isMouseSessionActive = pressTarget != nil || dragState != nil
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
        cover?.isInUse = false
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
                        guard let self, let view else { return }
                        self.showContextMenu(for: kind, in: view)
                    }
                }
            ))
            accessibilityTiles[kind] = element
            return element
        }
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

    // MARK: - Standing In For The Native Dock

    /// Mission Control and App Exposé bring the native Dock up however well it is hidden. OrbDock
    /// comes up over it, so it is the Dock there too.
    private func watchSystemDock() {
        systemDockWatcher.onChange = { [weak self] onScreen in self?.systemDockChanged(onScreen: onScreen) }
        systemDockWatcher.start()
    }

    private func systemDockChanged(onScreen: Bool) {
        guard onScreen else {
            uncoverSystemDock()
            return
        }
        // Not while the Dock is being hidden or brought back, which also shows it for a moment.
        guard systemDock.isSystemDockHidden, !systemDock.isBusy else { return }
        coverSystemDock()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, self.systemDockWatcher.isDockOnScreen else { return }
            self.systemDock.reassertHidden()
        }
    }

    private func coverSystemDock() {
        guard cover == nil else { return }
        cover = SystemDockCover(wasHidden: !isShown)
        panel.level = .orbDockCovering
        popover.level = .orbDockPopoverCovering
        if !isShown, let screen = systemDockScreen { currentScreenID = screen.displayID }
        applyGeometry()
        apply(engine.reveal(at: Self.now, summoned: true))
        hold(.coveringSystemDock)
        updateBackdropMonitoring()
    }

    /// The display the native Dock is on. It is on OrbDock's edge, so a step in from its frame is
    /// well inside that display.
    private var systemDockScreen: NSScreen? {
        guard let dock = systemDock.frameOnScreen, let primary = NSScreen.screens.first else { return nil }
        var point = CGPoint(x: dock.midX, y: primary.frame.maxY - dock.midY)
        switch settings.dockEdge {
        case .bottom: point.y += 4
        case .left: point.x += 4
        case .right: point.x -= 4
        }
        return NSScreen.screens.first { $0.frame.contains(point) }
    }

    private func uncoverSystemDock() {
        guard let ended = cover else { return }
        cover = nil
        panel.level = .orbDock
        popover.level = .orbDockPopover
        release(.coveringSystemDock)
        if ended.wasHidden, keepZoneDistance(NSEvent.mouseLocation) > 0 { apply(engine.forceHide()) }
        // Steps back from the edge once it is out of sight, if that is where it is going.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self, self.cover == nil else { return }
            self.applyGeometry()
        }
    }

    /// Whatever is opened from the Dock is there to be seen, so Mission Control makes way for it.
    /// The native Dock does the same.
    private func leaveMissionControl() {
        guard cover?.isLeaving == false else { return }
        cover?.isLeaving = true
        systemDock.leaveMissionControl()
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
        // Reduce Transparency asks for the same calm ground wherever the Dock is, and what is left
        // of the native Dock must not show through either.
        let over = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
            || cover != nil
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
                guard let self else { return }
                self.checkForFullScreenApp()
                if name == NSWorkspace.didActivateApplicationNotification, self.cover?.isInUse == true {
                    self.leaveMissionControl()
                }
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
        cover?.isInUse = true
        endDrag()
        endKeyboard()
        let slot = slot(atScreenPoint: NSEvent.mouseLocation)
        if event.modifierFlags.contains(.control) {
            showContextMenu(for: slot?.kind, in: view)
            return
        }
        if popover.isShown && slot?.kind != openStack {
            closePopover()
        }
        closeStrip(animated: true)
        pressOrigin = NSEvent.mouseLocation
        pressTarget = slot?.kind
        if let slot, dragSource(for: slot.kind) != nil {
            heldPanel.prepare(over: currentScreen, level: panel.level)
        }
        hold(.pressed)
        withAnimation(.easeOut(duration: 0.08)) {
            pressedSlot = slot?.kind
        }
    }

    func mouseDragged(event: NSEvent) {
        guard let pressed = pressTarget, let origin = pressOrigin else { return }
        let point = NSEvent.mouseLocation
        if dragState == nil {
            let travel = hypot(point.x - origin.x, point.y - origin.y)
            guard let source = dragSource(for: pressed) else {
                // A tile that can't be picked up lets go as the pointer leaves it, like a button.
                let shown = isOn(pressed, at: point) ? pressed : nil
                if pressedSlot != shown {
                    withAnimation(.easeOut(duration: 0.12)) { pressedSlot = shown }
                }
                return
            }
            guard travel > DockPanelMetrics.dragStartDistance, let slot = layout.slot(for: pressed) else { return }
            hold(.drag)
            closePopover()
            closeStrip(animated: false)
            // Held by the spot under the pointer as the drag began, however far this first event went.
            let start = DockPanelMetrics.dragStartDistance / travel
            pickUp(slot, as: source, at: CGPoint(
                x: origin.x + (point.x - origin.x) * start,
                y: origin.y + (point.y - origin.y) * start
            ))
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
            pressTarget = nil
            withAnimation(.easeOut(duration: 0.12)) { pressedSlot = nil }
            release(.pressed)
        }
        if dragState != nil {
            finishItemDrag()
            return
        }
        heldPanel.putAway()
        guard let pressed = pressTarget, isOn(pressed, at: NSEvent.mouseLocation) else { return }
        performClick(on: pressed, modifiers: event.modifierFlags)
    }

    private func isOn(_ kind: DockSlotKind, at point: CGPoint) -> Bool {
        interactiveRect.contains(point) && slot(atScreenPoint: point)?.kind == kind
    }

    func rightMouseDown(event: NSEvent, in view: NSView) {
        // Not in the middle of a press or a drag with the other button.
        guard pressTarget == nil else { return }
        cover?.isInUse = true
        showContextMenu(for: slot(atScreenPoint: NSEvent.mouseLocation)?.kind, in: view)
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
            // ⌥ only hides the app: there is nothing to go and see.
            if !modifiers.contains(.option) { leaveMissionControl() }
        case .trayStack, .folder:
            toggleStack(kind)
        case .trash:
            HapticsManager.shared.confirm()
            files.openTrash()
            leaveMissionControl()
        }
    }

    // MARK: - Drag Reordering

    /// Moves a tile from the Dock into the hand, looking exactly as it did.
    private func pickUp(_ slot: DockSlot, as source: DockDragState.Source, at point: CGPoint) {
        let scale = magnifier.scale(at: slot.mainCenter(vertical: layout.isVertical))
        let pointer = heldPanel.local(point)
        let grip = TileGrip(pointer: pointer, center: heldCenter(of: slot), scale: scale, foot: foot(of: slot))
        held.pickUp(CarriedTile(
            kind: slot.kind,
            size: slot.iconSize,
            edge: layout.edge,
            band: layout.outerBand(of: slot),
            grip: grip,
            scale: scale,
            center: grip.center(under: pointer)
        ))
        setHover(nil, mainOffset: nil)
        dragState = DockDragState(source: source, place: home(of: source))
    }

    /// The place a tile was picked up from.
    private func home(of source: DockDragState.Source) -> DockPlace? {
        switch source {
        case .dockItem(let id, wasPinned: true):
            return appManager.pinnedItems.firstIndex { $0.id == id }.map { DockPlace(section: .pinned, index: $0) }
        case .dockItem(let id, wasPinned: false):
            return appManager.runningOnlyItems.firstIndex { $0.id == id }.map { DockPlace(section: .running, index: $0) }
        case .dockFolder(let path):
            return visibleFolders.firstIndex(of: path).map { DockPlace(section: .files, index: $0) }
        case .externalApplication:
            return DockPlace(section: .pinned, index: appManager.pinnedItems.count)
        case .externalFolder:
            return nil // Always joins the stacks at their end.
        }
    }

    /// Where a slot's tile rests, as drawn, in the held panel.
    private func heldCenter(of slot: DockSlot) -> CGPoint {
        let center = displayedCenter(of: slot)
        let screen = CGPoint(
            x: panel.frame.minX + barFrame.minX + center.x,
            y: panel.frame.maxY - barFrame.minY - center.y
        )
        return heldPanel.local(screen)
    }

    /// The point a tile grows from, measured from its centre.
    private func foot(of slot: DockSlot) -> CGPoint {
        let anchor = layout.edge.anchor
        return CGPoint(x: (anchor.x - 0.5) * slot.iconSize, y: (anchor.y - 0.5) * slot.iconSize)
    }

    private func updateItemDrag(to point: CGPoint) {
        guard var state = dragState, dragEnding == nil else { return }
        held.move(to: heldPanel.local(point), at: Self.now)
        guard let tile = held.tile else { return }
        // The Dock answers to where the tile is seen, not to where on it the pointer happens to be.
        let center = heldPanel.screenPoint(tile.drawnCenter)
        let base = baseLayout
        state.setInteriorDistance(base.interiorDistance(of: barLocal(center, in: base)), at: Self.now)
        if state.isRemoving {
            state.place = nil
        } else if state.outSince != nil {
            state.place = home(of: state.source)
        } else {
            state.place = nearestPlace(for: state, at: center)
        }
        guard state != dragState else { return }

        if dragState?.place != state.place { HapticsManager.shared.snap() }
        held.setRemoving(state.isRemoving)
        withAnimation(DockMotion.settle) {
            dragState = state
            recomputeLayout()
        }
    }

    /// The place closest to a screen point in the Dock as it would be with the dragged tile in it.
    ///
    /// Apps go to whichever side of the divider the point is on: kept in the Dock, or there for as
    /// long as they run. The divider moves over as a tile crosses it, so it takes a deliberate
    /// step back to change sides again.
    private func nearestPlace(for state: DockDragState, at point: CGPoint) -> DockPlace? {
        guard let start = state.place ?? home(of: state.source) else { return nil }
        func arranged(at place: DockPlace) -> (layout: DockLayout, offset: CGFloat) {
            var placed = state
            placed.place = place
            let layout = DockLayout.make(layoutInput(preview: placed))
            return (layout, layout.mainOffset(of: barLocal(point, in: layout)))
        }

        var (layout, offset) = arranged(at: start)
        var section = start.section
        if case .dockItem(let id, _) = state.source {
            section = canStayWhileRunning(id) && offset > layout.pinnedDivider ? .running : .pinned
        }
        if section != start.section {
            (layout, offset) = arranged(at: DockPlace(section: section, index: 0))
        }
        let current = section == state.place?.section ? state.place?.index : nil
        return DockPlace(section: section, index: layout.nearestPlace(to: offset, in: section, keeping: current))
    }

    /// Whether an app would still be on the Dock without being pinned.
    private func canStayWhileRunning(_ id: String) -> Bool {
        guard settings.showRunningApps, let item = appManager.item(withID: id) else { return false }
        return item.isRunning && !item.isBackgroundOnly
    }

    /// The hand has let go. The drag itself goes on until the tile is in its place, so the Dock
    /// keeps its shape, and stays on screen, for the tile to land on.
    private func finishItemDrag() {
        guard var state = dragState else { return }
        if state.removesTile(at: Self.now) {
            HapticsManager.shared.snap()
            held.leave()
            endDrag(after: 0.2)
            return
        }
        if state.isRemoving {
            state.outSince = nil
            state.place = home(of: state.source)
            withAnimation(DockMotion.settle) {
                dragState = state
                recomputeLayout()
            }
        }
        land()
    }

    private func land() {
        guard let slot = dragState?.draggedKind.flatMap(layout.slot(for:)), !DockEmergeMotion.reduceMotion else {
            endDrag()
            return
        }
        // The Dock magnifies under the pointer while the tile comes down, so the tile lands at the
        // size it will have there instead of shrinking first and growing again.
        let work = DispatchWorkItem { [weak self] in self?.endDrag() }
        dragEnding = work
        let point = NSEvent.mouseLocation
        pointerMainOffset = interactiveRect.contains(point) ? layout.mainOffset(of: barLocal(point)) : nil
        let touchdown = held.land(
            at: heldCenter(of: slot),
            scale: magnifier.scale(at: slot.mainCenter(vertical: layout.isVertical)),
            foot: foot(of: slot),
            now: Self.now
        )
        DispatchQueue.main.asyncAfter(deadline: .now() + touchdown, execute: work)
    }

    private func endDrag(after delay: TimeInterval) {
        let work = DispatchWorkItem { [weak self] in self?.endDrag() }
        dragEnding = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// The tile has touched down, or is gone: only now does anything change for good. Called early,
    /// it cuts the landing short (a new press can't wait for it).
    private func endDrag() {
        guard let state = dragState, state.draggedKind != nil else { return }
        dragEnding?.cancel()
        dragEnding = nil
        // Felt first: saving the new order takes a frame or two.
        if !state.isRemoving { HapticsManager.shared.confirm() }

        switch state.source {
        case .dockItem(let id, _):
            guard let item = appManager.item(withID: id) else { break }
            guard let place = state.place else {
                if state.isRemoving { appManager.unpin(item) }
                break
            }
            guard place != home(of: state.source) else { break }
            switch (place.section, item.isPinned) {
            case (.running, _): appManager.moveToRunning(item, at: place.index)
            case (_, true): appManager.movePinned(item, toVisibleIndex: place.index)
            case (_, false): appManager.pin(item, at: place.index)
            }
        case .dockFolder(let path):
            if state.isRemoving {
                settings.removeFolderStack(path)
            } else if let place = state.place {
                settings.moveFolderStack(path, toVisibleIndex: place.index, among: visibleFolders)
            }
        case .externalApplication, .externalFolder:
            break
        }

        withAnimation(DockMotion.settle) {
            dragState = nil
            recomputeLayout()
        }
        held.putDown()
        heldPanel.putAway()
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
            // The system draws what is dragged in; the Dock only makes room for it.
            var state = DockDragState(source: .externalApplication(app))
            if state.source == dragState?.source { state.place = dragState?.place }
            state.place = nearestPlace(for: state, at: screenPoint)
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
            let state = DockDragState(source: .externalFolder(folder))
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
            appManager.pinApplication(at: url, index: state.place?.index)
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
        let isRefresh = windowStrip?.appID == id && windowStrip?.phase == .open
        previews.loadWindows(pid: pid, appName: item.name, isRefresh: isRefresh) { [weak self] snapshot in
            guard let self, token == self.stripToken, self.isShown else { return }
            self.presentStrip(appID: id, appName: item.name, pid: pid, snapshot: snapshot)
        }
    }

    private func presentStrip(appID: String, appName: String, pid: pid_t, snapshot: WindowPreviewService.Snapshot) {
        guard !snapshot.cards.isEmpty, let slot = layout.slot(for: .app(appID)) else {
            // Also when the strip still shows the app the pointer came from.
            closeStrip(animated: true)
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
                self?.refreshStrip(strip) { $0.contains { $0.isSame(as: window) && $0.isMinimized != minimized } }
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
        leaveMissionControl()
    }

    private func closeWindow(_ card: WindowCardModel, of strip: WindowStripState) {
        guard let window = stripWindow(for: card) else { return }
        accessibility.close(window)
        HapticsManager.shared.snap()
        refreshStrip(strip) { !$0.contains { $0.isSame(as: window) } }
    }

    /// Brings the strip up to date once the app has done what it was asked to, which some are slow
    /// at, or when it evidently won't (it may be asking whether to save first).
    private func refreshStrip(
        _ strip: WindowStripState, checks: Int = 20, once isDone: @escaping ([AppWindowInfo]) -> Bool
    ) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            guard let self, self.windowStrip?.appID == strip.appID else { return }
            if checks > 1, !isDone(self.accessibility.windows(of: strip.pid)) {
                self.refreshStrip(strip, checks: checks - 1, once: isDone)
            } else {
                self.openStrip(forAppID: strip.appID)
            }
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

    private func showContextMenu(for kind: DockSlotKind?, in view: NSView) {
        endDrag()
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
        // Off to the side, the menu no longer covers its tile: the tile shows whose menu it is.
        withAnimation(.easeOut(duration: 0.08)) { pressedSlot = kind }
        popUp(menu, beside: kind.flatMap(layout.slot(for:)), in: view)
        withAnimation(.easeOut(duration: 0.12)) { pressedSlot = nil }
        release(.contextMenu)
    }

    /// Opens a menu where a stack's panel would open: beside the Dock, centred on its tile. At the
    /// pointer it would lie over the icons, with its last rows against the edge of the screen.
    private func popUp(_ menu: NSMenu, beside slot: DockSlot?, in view: NSView) {
        guard let window = view.window else { return }
        let glass = glassRectOnScreen()
        let pointer = NSEvent.mouseLocation
        let anchor = slot.map(screenRect(of:)) ?? (layout.isVertical
            ? CGRect(x: glass.minX, y: pointer.y, width: glass.width, height: 0)
            : CGRect(x: pointer.x, y: glass.minY, width: 0, height: glass.height))
        let frame = DockPopoverPlacement.windowFrame(
            size: DockMenus.shownSize(of: menu), anchor: anchor, edge: layout.edge, visible: currentScreen.visibleFrame, margin: 0
        )
        let topLeft = window.convertPoint(fromScreen: CGPoint(x: frame.minX, y: frame.maxY))
        menu.popUp(positioning: nil, at: view.convert(topLeft, from: nil), in: view)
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
