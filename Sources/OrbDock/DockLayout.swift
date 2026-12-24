import CoreGraphics

/// The four content zones of the Dock, in the order they appear along the bar.
enum DockSection: Int, CaseIterable {
    case pinned
    case running
    case tray
    case files
}

enum DockSlotKind: Hashable {
    case app(String)
    /// All menu-bar / background apps, gathered into one tile that opens a panel.
    case trayStack
    /// A folder stack, identified by its path (Downloads by default).
    case folder(String)
    case trash

    var appID: String? {
        if case .app(let id) = self { return id }
        return nil
    }

    var folderPath: String? {
        if case .folder(let path) = self { return path }
        return nil
    }

    /// Tiles that open a panel when clicked.
    var isStack: Bool {
        self == .trayStack || folderPath != nil
    }
}

struct DockSlot: Equatable {
    let kind: DockSlotKind
    let section: DockSection
    /// Hit-test frame in bar-local coordinates (origin top-left, y grows downward).
    let frame: CGRect
    let iconCenter: CGPoint
    let iconSize: CGFloat

    /// Position of the slot along the bar's main axis.
    func mainCenter(vertical: Bool) -> CGFloat {
        vertical ? iconCenter.y : iconCenter.x
    }
}

enum DockLayoutMetrics {
    /// Visual gap between the screen edge and the glass bar.
    static let edgeGap: CGFloat = 6
    static let endPadding: CGFloat = 8
    /// Spacing that belongs to every app tile along the main axis.
    static let tileGap: CGFloat = 8
    static let crossPadding: CGFloat = 6
    /// Band between the icons and the screen edge that holds the running-state light.
    static let indicatorBand: CGFloat = 6
    /// The running light's centre, measured out from the icon's frame: midway between the artwork
    /// (which ends a little inside its frame) and the edge of the glass.
    static let lightDistance: CGFloat = (crossPadding + indicatorBand) / 2 - 1.5
    static let dividerExtent: CGFloat = 15
    static let minimumIconSize: CGFloat = 16
    static let minimumLength: CGFloat = 72
    /// How far past a line a dragged tile must go before the Dock changes its mind.
    static let dragMargin: CGFloat = 5

    static func thickness(forIconSize iconSize: CGFloat) -> CGFloat {
        iconSize + crossPadding * 2 + indicatorBand
    }
}

struct DockLayoutInput: Equatable {
    var edge: DockEdge
    var iconSize: CGFloat
    var pinnedIDs: [String]
    var runningIDs: [String]
    /// Only presence matters: any tray apps collapse into a single tray tile.
    var trayIDs: [String]
    /// Folder stacks (paths), shown before the Trash.
    var folderIDs: [String]
    var showTrash: Bool
    /// Longest bar the screen can hold; icons shrink to fit beyond it (like the native Dock).
    var maxLength: CGFloat
}

/// Pure, deterministic geometry for the Dock bar. Rendering, hit testing, tooltips and
/// drag-reordering all read from the same layout so visuals and interaction never drift apart.
struct DockLayout: Equatable {
    let edge: DockEdge
    let iconSize: CGFloat
    let length: CGFloat
    let thickness: CGFloat
    let slots: [DockSlot]
    /// Main-axis centers of the hairline dividers between non-empty sections.
    let dividerOffsets: [CGFloat]
    /// Main-axis offset where the pinned section ends (including its trailing divider gap).
    let pinnedSectionEnd: CGFloat

    var isVertical: Bool { edge.isVertical }

    var size: CGSize {
        isVertical
            ? CGSize(width: thickness, height: length)
            : CGSize(width: length, height: thickness)
    }

    /// The line between pinned apps and running ones: the divider, or where it would be.
    var pinnedDivider: CGFloat { pinnedSectionEnd + DockLayoutMetrics.dividerExtent / 2 }

    /// Extent of one app tile along the main axis.
    var tileExtent: CGFloat { iconSize + DockLayoutMetrics.tileGap }

    static func make(_ input: DockLayoutInput) -> DockLayout {
        let m = DockLayoutMetrics.self
        let sectionTiles: [DockSection: [DockSlotKind]] = [
            .pinned: input.pinnedIDs.map { .app($0) },
            .running: input.runningIDs.map { .app($0) },
            .tray: input.trayIDs.isEmpty ? [] : [.trayStack],
            .files: input.folderIDs.map { .folder($0) } + (input.showTrash ? [.trash] : [])
        ]
        let nonEmptySections = DockSection.allCases.filter { !(sectionTiles[$0] ?? []).isEmpty }
        let tileCount = nonEmptySections.reduce(0) { $0 + (sectionTiles[$1]?.count ?? 0) }
        let dividerCount = max(nonEmptySections.count - 1, 0)

        // Every element is a full tile, so length is linear in the icon size:
        // L(s) = tiles * (s + gap) + padding + dividers.
        let constant = m.endPadding * 2 + CGFloat(tileCount) * m.tileGap + CGFloat(dividerCount) * m.dividerExtent
        var iconSize = max(input.iconSize, m.minimumIconSize)
        if tileCount > 0, iconSize * CGFloat(tileCount) + constant > input.maxLength {
            iconSize = max(m.minimumIconSize, ((input.maxLength - constant) / CGFloat(tileCount)).rounded(.down))
        }
        let thickness = m.thickness(forIconSize: iconSize)
        let interiorIconCenter = m.crossPadding + iconSize / 2
        // Distance is measured from the side of the bar facing the screen interior.
        let iconCross: CGFloat = input.edge == .left ? thickness - interiorIconCenter : interiorIconCenter
        let tileExtent = iconSize + m.tileGap

        var slots: [DockSlot] = []
        var dividers: [CGFloat] = []
        var cursor = m.endPadding
        var pinnedEnd = m.endPadding

        for (index, section) in nonEmptySections.enumerated() {
            if index > 0 {
                dividers.append(cursor + m.dividerExtent / 2)
                cursor += m.dividerExtent
            }
            for kind in sectionTiles[section] ?? [] {
                let center = input.edge.isVertical
                    ? CGPoint(x: iconCross, y: cursor + tileExtent / 2)
                    : CGPoint(x: cursor + tileExtent / 2, y: iconCross)
                let frame = input.edge.isVertical
                    ? CGRect(x: 0, y: cursor, width: thickness, height: tileExtent)
                    : CGRect(x: cursor, y: 0, width: tileExtent, height: thickness)
                slots.append(DockSlot(kind: kind, section: section, frame: frame, iconCenter: center, iconSize: iconSize))
                cursor += tileExtent
            }
            if section == .pinned {
                pinnedEnd = cursor
            }
        }

        return DockLayout(
            edge: input.edge,
            iconSize: iconSize,
            length: max(cursor + m.endPadding, m.minimumLength),
            thickness: thickness,
            slots: slots,
            dividerOffsets: dividers,
            pinnedSectionEnd: pinnedEnd
        )
    }

    // MARK: - Queries

    /// Where a divider sits, centred on the icons rather than on the bar.
    func dividerCenter(at offset: CGFloat) -> CGPoint {
        let interiorCenter = DockLayoutMetrics.crossPadding + iconSize / 2
        let cross = edge == .left ? thickness - interiorCenter : interiorCenter
        return isVertical ? CGPoint(x: cross, y: offset) : CGPoint(x: offset, y: cross)
    }

    /// The strip of glass between a tile and the bar's outer edge, which its reflection fills.
    func outerBand(of slot: DockSlot) -> CGFloat {
        let half = slot.iconSize / 2
        switch edge {
        case .bottom: return size.height - (slot.iconCenter.y + half)
        case .left: return slot.iconCenter.x - half
        case .right: return size.width - (slot.iconCenter.x + half)
        }
    }

    func slot(at point: CGPoint) -> DockSlot? {
        slots.first { $0.frame.contains(point) }
    }

    func slot(for kind: DockSlotKind) -> DockSlot? {
        slots.first { $0.kind == kind }
    }

    func mainOffset(of point: CGPoint) -> CGFloat {
        isVertical ? point.y : point.x
    }

    /// How far a bar-local point sits beyond the bar toward the screen interior (0 when on or behind the bar).
    func interiorDistance(of point: CGPoint) -> CGFloat {
        switch edge {
        case .bottom: return max(0, -point.y)
        case .left: return max(0, point.x - thickness)
        case .right: return max(0, -point.x)
        }
    }

    /// The place in a section (among the stacks, for files) closest to a main-axis offset. Ask a
    /// layout that already holds the dragged tile, wherever in the section: the places are the same.
    ///
    /// The tile stays in its `current` place until it is clearly nearer to another, so a hand
    /// resting between two of them doesn't make the neighbours jump back and forth.
    func nearestPlace(to offset: CGFloat, in section: DockSection, keeping current: Int?) -> Int {
        let places = slots
            .filter { $0.section == section && $0.kind != .trash }
            .map { abs($0.mainCenter(vertical: isVertical) - offset) }
        guard let nearest = places.indices.min(by: { places[$0] < places[$1] }) else { return 0 }
        guard let current, places.indices.contains(current) else { return nearest }
        // Past the midpoint, one distance grows as the other shrinks: hence twice the margin.
        return places[current] - places[nearest] > DockLayoutMetrics.dragMargin * 2 ? nearest : current
    }

    /// Whether a main-axis offset is over the middle of a tile rather than near its neighbours.
    func isOverMiddle(of slot: DockSlot, mainOffset: CGFloat) -> Bool {
        abs(slot.mainCenter(vertical: isVertical) - mainOffset) < slot.iconSize * 0.3
    }
}
