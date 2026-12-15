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
    case tray(String)
    case downloads
    case trash

    var appID: String? {
        if case .app(let id) = self { return id }
        return nil
    }

    var trayID: String? {
        if case .tray(let id) = self { return id }
        return nil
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
    static let endPadding: CGFloat = 10
    /// Spacing that belongs to every app tile along the main axis.
    static let tileGap: CGFloat = 8
    static let crossPadding: CGFloat = 9
    /// Band between the icons and the screen edge that holds the running-state light.
    static let indicatorBand: CGFloat = 6
    static let dividerExtent: CGFloat = 15
    static let trayIconRatio: CGFloat = 0.42
    static let trayCellGap: CGFloat = 6
    static let trayLaneGap: CGFloat = 4
    static let minimumIconSize: CGFloat = 16
    static let minimumLength: CGFloat = 72

    static func thickness(forIconSize iconSize: CGFloat) -> CGFloat {
        iconSize + crossPadding * 2 + indicatorBand
    }
}

struct DockLayoutInput: Equatable {
    var edge: DockEdge
    var iconSize: CGFloat
    var pinnedIDs: [String]
    var runningIDs: [String]
    var trayIDs: [String]
    var showDownloads: Bool
    var showTrash: Bool
    /// Longest bar the screen can hold; icons shrink to fit beyond it (like the native Dock).
    var maxLength: CGFloat
}

/// Pure, deterministic geometry for the Dock bar. Rendering, hit testing, tooltips and
/// drag-reordering all read from the same layout so visuals and interaction never drift apart.
struct DockLayout: Equatable {
    let edge: DockEdge
    let iconSize: CGFloat
    let trayIconSize: CGFloat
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

    /// Extent of one app tile along the main axis.
    var tileExtent: CGFloat { iconSize + DockLayoutMetrics.tileGap }

    static func make(_ input: DockLayoutInput) -> DockLayout {
        let m = DockLayoutMetrics.self
        let filesCount = (input.showDownloads ? 1 : 0) + (input.showTrash ? 1 : 0)
        let appTileCount = input.pinnedIDs.count + input.runningIDs.count + filesCount
        let trayCount = input.trayIDs.count
        let trayLanes = trayCount > 1 ? 2 : 1
        let trayColumns = trayCount == 0 ? 0 : (trayCount + trayLanes - 1) / trayLanes

        let sectionCounts: [DockSection: Int] = [
            .pinned: input.pinnedIDs.count,
            .running: input.runningIDs.count,
            .tray: trayCount,
            .files: filesCount
        ]
        let nonEmptySections = DockSection.allCases.filter { (sectionCounts[$0] ?? 0) > 0 }
        let dividerCount = max(nonEmptySections.count - 1, 0)

        // Length is linear in the icon size: L(s) = s * coefficient + constant.
        let coefficient = CGFloat(appTileCount) + m.trayIconRatio * CGFloat(trayColumns)
        let constant = m.endPadding * 2
            + CGFloat(appTileCount) * m.tileGap
            + CGFloat(trayColumns) * m.trayCellGap
            + CGFloat(dividerCount) * m.dividerExtent

        var iconSize = max(input.iconSize, m.minimumIconSize)
        if coefficient > 0, iconSize * coefficient + constant > input.maxLength {
            iconSize = max(m.minimumIconSize, ((input.maxLength - constant) / coefficient).rounded(.down))
        }
        let trayIconSize = (iconSize * m.trayIconRatio).rounded()
        let thickness = m.thickness(forIconSize: iconSize)
        let interiorIconCenter = m.crossPadding + iconSize / 2

        func crossCoordinate(fromInterior distance: CGFloat) -> CGFloat {
            // Distance measured from the side of the bar facing the screen interior.
            switch input.edge {
            case .bottom, .right: return distance
            case .left: return thickness - distance
            }
        }

        func point(main: CGFloat, cross: CGFloat) -> CGPoint {
            input.edge.isVertical ? CGPoint(x: cross, y: main) : CGPoint(x: main, y: cross)
        }

        func rect(mainStart: CGFloat, mainLength: CGFloat, crossStart: CGFloat, crossLength: CGFloat) -> CGRect {
            input.edge.isVertical
                ? CGRect(x: crossStart, y: mainStart, width: crossLength, height: mainLength)
                : CGRect(x: mainStart, y: crossStart, width: mainLength, height: crossLength)
        }

        var slots: [DockSlot] = []
        var dividers: [CGFloat] = []
        var cursor = m.endPadding
        var placedSection = false
        var pinnedEnd = m.endPadding

        let tileExtent = iconSize + m.tileGap
        let iconCross = crossCoordinate(fromInterior: interiorIconCenter)

        func placeTiles(_ kinds: [DockSlotKind], section: DockSection) {
            for kind in kinds {
                let center = point(main: cursor + tileExtent / 2, cross: iconCross)
                let frame = rect(mainStart: cursor, mainLength: tileExtent, crossStart: 0, crossLength: thickness)
                slots.append(DockSlot(kind: kind, section: section, frame: frame, iconCenter: center, iconSize: iconSize))
                cursor += tileExtent
            }
        }

        for section in nonEmptySections {
            if placedSection {
                dividers.append(cursor + m.dividerExtent / 2)
                cursor += m.dividerExtent
            }
            switch section {
            case .pinned:
                placeTiles(input.pinnedIDs.map { .app($0) }, section: .pinned)
            case .running:
                placeTiles(input.runningIDs.map { .app($0) }, section: .running)
            case .tray:
                let cellExtent = trayIconSize + m.trayCellGap
                let laneOffset = trayLanes == 1 ? 0 : (trayIconSize + m.trayLaneGap) / 2
                for (index, id) in input.trayIDs.enumerated() {
                    let column = index / trayLanes
                    let lane = index % trayLanes
                    let laneCenter = interiorIconCenter + (lane == 0 ? -laneOffset : laneOffset)
                    let crossCenter = crossCoordinate(fromInterior: trayLanes == 1 ? interiorIconCenter : laneCenter)
                    let mainStart = cursor + CGFloat(column) * cellExtent
                    let cellCross = trayIconSize + m.trayLaneGap
                    let frame = rect(
                        mainStart: mainStart,
                        mainLength: cellExtent,
                        crossStart: crossCenter - cellCross / 2,
                        crossLength: cellCross
                    )
                    slots.append(DockSlot(
                        kind: .tray(id),
                        section: .tray,
                        frame: frame,
                        iconCenter: point(main: mainStart + cellExtent / 2, cross: crossCenter),
                        iconSize: trayIconSize
                    ))
                }
                cursor += CGFloat(trayColumns) * cellExtent
            case .files:
                var kinds: [DockSlotKind] = []
                if input.showDownloads { kinds.append(.downloads) }
                if input.showTrash { kinds.append(.trash) }
                placeTiles(kinds, section: .files)
            }
            if section == .pinned {
                pinnedEnd = cursor
            }
            placedSection = true
        }

        let length = max(cursor + m.endPadding, m.minimumLength)

        return DockLayout(
            edge: input.edge,
            iconSize: iconSize,
            trayIconSize: trayIconSize,
            length: length,
            thickness: thickness,
            slots: slots,
            dividerOffsets: dividers,
            pinnedSectionEnd: pinnedEnd
        )
    }

    // MARK: - Queries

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

    /// Index at which a dragged item would land among the pinned apps, given its main-axis offset.
    func pinnedInsertionIndex(forMainOffset offset: CGFloat, excluding excludedID: String?) -> Int {
        slots
            .filter { $0.section == .pinned && $0.kind.appID != excludedID }
            .filter { $0.mainCenter(vertical: isVertical) < offset }
            .count
    }
}
