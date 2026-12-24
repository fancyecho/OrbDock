import AppKit
import SwiftUI

// MARK: - Geometry

/// How a tile hangs from the pointer: by the very spot that was taken hold of, whatever its size.
///
/// Points on the tile are measured from its centre, y downward. Its `foot` is the point it grows
/// from on the Dock (see `DockEdge.anchor`).
struct TileGrip: Equatable {
    let point: CGPoint

    /// Takes hold of a tile exactly as it is drawn: resting at `center`, grown to `scale` from its foot.
    init(pointer: CGPoint, center: CGPoint, scale: CGFloat, foot: CGPoint) {
        point = CGPoint(
            x: foot.x + (pointer.x - center.x - foot.x) / scale,
            y: foot.y + (pointer.y - center.y - foot.y) / scale
        )
    }

    /// Where the tile's centre goes to keep the grip under the pointer.
    func center(under pointer: CGPoint) -> CGPoint {
        CGPoint(x: pointer.x - point.x, y: pointer.y - point.y)
    }

    /// Where the tile's centre goes for it to look just like one resting on the Dock at `center`,
    /// grown to `scale` from its foot rather than around the grip.
    func center(restingAt center: CGPoint, scale: CGFloat, foot: CGPoint) -> CGPoint {
        CGPoint(
            x: center.x + (1 - scale) * (foot.x - point.x),
            y: center.y + (1 - scale) * (foot.y - point.y)
        )
    }

    /// From the tile's centre to the middle of what is seen of it, once grown around the grip.
    func drawnOffset(scale: CGFloat) -> CGPoint {
        CGPoint(x: (1 - scale) * point.x, y: (1 - scale) * point.y)
    }

    func anchor(tileSize: CGFloat) -> UnitPoint {
        UnitPoint(x: 0.5 + point.x / tileSize, y: 0.5 + point.y / tileSize)
    }
}

/// The last stretch of the pointer's path, for the speed a tile is let go at.
struct PointerTrail {
    private static let window: TimeInterval = 0.08
    private var samples: [(time: TimeInterval, point: CGPoint)] = []

    mutating func add(_ point: CGPoint, at time: TimeInterval) {
        samples.append((time, point))
        samples.removeAll { time - $0.time > Self.window }
    }

    /// Points per second. A hand that stopped before letting go throws nothing.
    func velocity(at time: TimeInterval) -> CGVector {
        let recent = samples.filter { time - $0.time <= Self.window }
        guard let first = recent.first, let last = recent.last, last.time > first.time else { return .zero }
        let elapsed = time - first.time
        return CGVector(dx: (last.point.x - first.point.x) / elapsed, dy: (last.point.y - first.point.y) / elapsed)
    }
}

/// A tile's way from the hand into its place: it leaves at the speed it was moving and settles
/// like everything else on the Dock.
struct TileFlight: Equatable {
    let from: CGPoint
    let to: CGPoint
    let velocity: CGVector
    let start: Date

    private static let spring = DockMotion.settleSpring

    func position(at time: TimeInterval) -> CGPoint {
        let time = max(0, time)
        return CGPoint(
            x: from.x + Self.spring.value(target: to.x - from.x, initialVelocity: velocity.dx, time: time),
            y: from.y + Self.spring.value(target: to.y - from.y, initialVelocity: velocity.dy, time: time)
        )
    }

    /// When the tile touches its place: within a point of it, and back to its resting size, which
    /// takes a moment even from right above.
    var touchdown: TimeInterval {
        let frame = 1.0 / 120
        return stride(from: 0, through: 0.8, by: frame).first { time in
            let point = position(at: time)
            return hypot(point.x - to.x, point.y - to.y) < 1 && Self.spring.value(target: 1.0, time: time) > 0.98
        } ?? 0.8
    }
}

// MARK: - Model

/// The tile in the hand, from the moment it is picked up until it touches down.
struct CarriedTile: Equatable {
    enum Phase {
        /// Taken hold of, and still drawn exactly as it was on the Dock.
        case gripped
        case lifted
        case landing
        /// Let go outside the Dock: it fades away where it is.
        case leaving
    }

    let kind: DockSlotKind
    let size: CGFloat
    let edge: DockEdge
    /// See `DockReflectionConfig.band`.
    let band: CGFloat
    let grip: TileGrip
    var phase = Phase.gripped
    var scale: CGFloat
    /// The tile's centre in the held panel, y downward. In flight, see `center(at:)`.
    var center: CGPoint
    var isRemoving = false
    var flight: TileFlight?

    /// Picking something up brings it closer, so it never shrinks — unless the Dock's
    /// magnification had it so large that it would hide the gap it is aimed at.
    static func liftedScale(from scale: CGFloat) -> CGFloat {
        min(max(scale, 1.08), 1.25)
    }

    func center(at date: Date) -> CGPoint {
        flight.map { $0.position(at: date.timeIntervalSince($0.start)) } ?? center
    }

    /// The middle of the tile as seen.
    var drawnCenter: CGPoint {
        let offset = grip.drawnOffset(scale: scale)
        return CGPoint(x: center.x + offset.x, y: center.y + offset.y)
    }
}

/// Carries a tile under the pointer. Kept apart from `DockController`, so that moving it redraws
/// this one tile and never the Dock.
final class HeldTile: ObservableObject {
    @Published private(set) var tile: CarriedTile?
    private var trail = PointerTrail()

    func pickUp(_ tile: CarriedTile) {
        trail = PointerTrail()
        self.tile = tile
    }

    /// Called once the tile has been drawn in the hand, so that it rises from where it was.
    func lift() {
        guard var tile, tile.phase == .gripped else { return }
        tile.phase = .lifted
        tile.scale = CarriedTile.liftedScale(from: tile.scale)
        self.tile = tile
    }

    /// Keeps the tile right under the pointer. Nothing here is animated: a tile that trails the
    /// hand feels tied to it with a rubber band.
    func move(to pointer: CGPoint, at time: TimeInterval) {
        guard let tile else { return }
        trail.add(pointer, at: time)
        self.tile?.center = tile.grip.center(under: pointer)
    }

    func setRemoving(_ isRemoving: Bool) {
        if tile?.isRemoving != isRemoving { tile?.isRemoving = isRemoving }
    }

    /// Lets the tile fly to where it rests at `center`, grown to `scale` from its `foot`.
    /// Returns how long until it touches down.
    func land(at center: CGPoint, scale: CGFloat, foot: CGPoint, now: TimeInterval) -> TimeInterval {
        guard var tile else { return 0 }
        let flight = TileFlight(
            from: tile.center,
            to: tile.grip.center(restingAt: center, scale: scale, foot: foot),
            velocity: trail.velocity(at: now),
            start: Date()
        )
        tile.phase = .landing
        tile.scale = scale
        tile.isRemoving = false
        tile.flight = flight
        self.tile = tile
        return flight.touchdown
    }

    func leave() {
        tile?.phase = .leaving
    }

    func putDown() {
        tile = nil
    }
}

// MARK: - View

/// The very tile that was picked up, drawn by the same views as on the Dock. What changes with its
/// height is one set of things: it grows a little, casts a shadow and loses its reflection.
struct HeldTileView: View {
    @ObservedObject var held: HeldTile
    @ObservedObject var settings: OrbDockSettings
    @ObservedObject var appManager: AppManager
    @ObservedObject var badges: DockBadgeService
    let files: FileStackManager

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
            if let tile = held.tile {
                TimelineView(.animation(paused: tile.flight == nil)) { context in
                    carried(tile)
                        .position(tile.center(at: context.date))
                        // The pointer or the flight says where the tile is, frame by frame.
                        .transaction { $0.animation = nil }
                }
                .onAppear(perform: held.lift)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .applyOrbColorScheme(settings.appearanceTheme)
    }

    private func carried(_ tile: CarriedTile) -> some View {
        let isUp = tile.phase == .lifted
        return artwork(tile)
            .frame(width: tile.size, height: tile.size)
            .scaleEffect(tile.scale, anchor: tile.grip.anchor(tileSize: tile.size))
            .shadow(color: .black.opacity(isUp ? 0.28 : 0), radius: isUp ? 10 : 2, y: isUp ? 6 : 0)
            .opacity(tile.isRemoving ? 0.6 : 1)
            // Beside the tile, never part of its layout: the label must not push it off the pointer.
            .overlay {
                if tile.isRemoving {
                    DockTooltip(text: "移除", theme: settings.appearanceTheme)
                        .offset(labelOffset(for: tile))
                        .transition(.opacity)
                }
            }
            .opacity(tile.phase == .leaving ? 0 : 1)
            .animation(isUp ? DockMotion.track : DockMotion.settle, value: tile.phase)
            .animation(DockMotion.track, value: tile.isRemoving)
    }

    @ViewBuilder
    private func artwork(_ tile: CarriedTile) -> some View {
        let isOnGlass = tile.phase == .gripped || tile.phase == .landing
        let reflection = DockReflectionConfig(
            style: settings.reflectionStyle,
            edge: tile.edge,
            band: tile.band,
            scale: tile.scale,
            strength: isOnGlass ? 1 : 0
        )
        switch tile.kind {
        case .app(let id):
            if let item = appManager.item(withID: id) {
                AppTileView(
                    item: item,
                    iconSize: tile.size,
                    edge: tile.edge,
                    scale: 1,
                    anchor: tile.edge.anchor,
                    isPressed: tile.phase == .gripped,
                    isDropTarget: false,
                    isLaunching: false,
                    isRequestingAttention: false,
                    badge: settings.showBadges ? badges.badge(for: item) : nil,
                    reflection: reflection,
                    presence: .inHand
                )
            }
        case .folder(let path):
            FolderStackTileView(
                path: path,
                files: files,
                iconSize: tile.size,
                isOpen: false,
                isPressed: tile.phase == .gripped,
                isDropTarget: false,
                displayMode: settings.displayMode(forFolder: path),
                reflection: reflection
            )
        case .trayStack, .trash:
            EmptyView()
        }
    }

    /// Just above the artwork as drawn, where the hand doesn't cover it.
    private func labelOffset(for tile: CarriedTile) -> CGSize {
        let drawn = tile.grip.drawnOffset(scale: tile.scale)
        let artwork = tile.size * (0.5 - ReflectionGeometry.iconInset) * tile.scale
        return CGSize(width: drawn.x, height: drawn.y - artwork - 8 - DockTooltip.height / 2)
    }
}

// MARK: - Panel

/// A clear sheet over the whole screen for the tile in the hand. The Dock's own panel ends a little
/// way in from the edge, and would cut off a tile carried further. It is only there while a tile
/// may be picked up, and never takes a click.
final class HeldTilePanel {
    private let panel = DockPanel(frame: .zero, level: .orbDock)
    private var putAwayWork: DispatchWorkItem?

    init(content: HeldTileView) {
        let hosting = NSHostingView(rootView: content)
        hosting.sizingOptions = []
        // The sheet lies under the menu bar and the camera housing too; its origin is the screen's.
        hosting.safeAreaRegions = []
        panel.contentView = hosting
        panel.ignoresMouseEvents = true
    }

    /// Screen points in the sheet's own coordinates, y downward.
    func local(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x - panel.frame.minX, y: panel.frame.maxY - point.y)
    }

    func screenPoint(_ local: CGPoint) -> CGPoint {
        CGPoint(x: panel.frame.minX + local.x, y: panel.frame.maxY - local.y)
    }

    /// Brought in on the press, ahead of any drag, so the tile never waits for its sheet.
    func prepare(over screen: NSScreen, level: NSWindow.Level) {
        putAwayWork?.cancel()
        panel.level = level
        if panel.frame != screen.frame {
            panel.setFrame(screen.frame, display: true)
        }
        panel.orderFrontRegardless()
    }

    /// Leaves a moment later, once the Dock has drawn the tile that was put down.
    func putAway() {
        putAwayWork?.cancel()
        let work = DispatchWorkItem { [panel] in panel.orderOut(nil) }
        putAwayWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: work)
    }
}
