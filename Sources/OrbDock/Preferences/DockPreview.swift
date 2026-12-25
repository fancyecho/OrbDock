import AppKit
import SwiftUI

/// A live Dock on your own desktop picture, across the top of the Appearance page.
///
/// It is drawn with the real tiles, glass and reflection, so every appearance setting shows
/// here the moment it changes — and it responds like the Dock: hover to magnify, click an icon
/// to send a ripple across the lake.
struct DockPreview: View {
    @ObservedObject var settings: OrbDockSettings
    @ObservedObject var appManager: AppManager

    /// Space at the top that the window's toolbar covers.
    let topInset: CGFloat

    @State private var pointer: CGFloat?
    @State private var pressedID: String?

    private static let maxTiles = 9

    var body: some View {
        GeometryReader { geometry in
            let layout = previewLayout(in: geometry.size)
            let bar = barFrame(layout: layout, in: geometry.size)
            ZStack(alignment: .topLeading) {
                DesktopBackdrop()
                previewBar(layout: layout)
                    .frame(width: layout.size.width, height: layout.size.height)
                    .position(x: bar.midX, y: bar.midY)
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let location) where hoverArea(bar, layout).contains(location):
                    pointer = layout.isVertical ? location.y - bar.minY : location.x - bar.minX
                default:
                    pointer = nil
                }
            }
            .onTapGesture { location in
                press(at: location, layout: layout, bar: bar)
            }
        }
        .animation(DockMotion.settle, value: settings.dockEdge)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Dock 外观预览")
    }

    /// The height below the toolbar. It stays put while sliders move, so nothing under it jumps;
    /// only a Dock standing on its end needs more.
    static func height(edge: DockEdge) -> CGFloat { edge == .bottom ? 186 : 262 }

    /// Clear space kept beyond each end of the bar.
    private static let margin: CGFloat = 16

    /// Room for the bar to stretch when hovered: each end moves out by up to amount × reach / 2
    /// (see DockMagnifier).
    private static func stretch(extent: CGFloat, magnification: CGFloat) -> CGFloat {
        magnification * extent * DockMagnifier.reachInTiles
    }

    /// Beside the screen there isn't the length for a strongly magnified bar to stretch into.
    private var magnification: CGFloat {
        settings.dockEdge.isVertical ? min(settings.effectiveMagnification, 0.4) : settings.effectiveMagnification
    }

    // MARK: Bar

    private func previewBar(layout: DockLayout) -> some View {
        let vertical = layout.isVertical
        let magnifier = DockMagnifier(
            amount: magnification,
            reach: layout.tileExtent * DockMagnifier.reachInTiles,
            pointer: pointer
        )
        let reach = magnifier.endExtension(length: layout.length)
        let glass = vertical
            ? CGRect(x: 0, y: reach.start, width: layout.thickness, height: layout.length - reach.start + reach.end)
            : CGRect(x: reach.start, y: 0, width: layout.length - reach.start + reach.end, height: layout.thickness)
        let items = Dictionary(sampleItems.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        /// Puts a point at rest where the magnification pushes it.
        func moved(_ point: CGPoint, by shift: CGFloat) -> CGPoint {
            vertical ? CGPoint(x: point.x, y: point.y + shift) : CGPoint(x: point.x + shift, y: point.y)
        }

        return ZStack(alignment: .topLeading) {
            // Only the glass in the container: anything else in it renders blurred beneath it.
            OrbGlassGroup {
                Color.clear
                    .frame(width: glass.width, height: glass.height)
                    .orbGlass(theme: settings.appearanceTheme, in: DockBarShape(), fallbackCornerRadius: layout.thickness * 0.42,
                              crystalWhenClear: true)
                    .position(x: glass.midX, y: glass.midY)
                    .animation(DockMotion.track, value: CGSize(width: reach.start, height: reach.end))
            }
            .frame(width: layout.size.width, height: layout.size.height, alignment: .topLeading)

            ForEach(Array(layout.dividerOffsets.enumerated()), id: \.offset) { _, offset in
                let shift = magnifier.displacement(at: offset)
                DockDivider(vertical: vertical, length: layout.iconSize * 0.62)
                    .position(moved(layout.dividerCenter(at: offset), by: shift))
                    .animation(DockMotion.track, value: shift)
            }

            ForEach(layout.slots, id: \.kind) { slot in
                if let id = slot.kind.appID, let item = items[id] {
                    let main = slot.mainCenter(vertical: vertical)
                    let scale = magnifier.scale(at: main)
                    let shift = magnifier.displacement(at: main)
                    AppTileView(
                        item: item,
                        iconSize: slot.iconSize,
                        edge: layout.edge,
                        scale: scale,
                        anchor: layout.edge.anchor,
                        isPressed: pressedID == id,
                        isDropTarget: false,
                        isLaunching: false,
                        isRequestingAttention: false,
                        badge: nil,
                        reflection: DockReflectionConfig(
                            style: settings.reflectionStyle,
                            edge: layout.edge,
                            band: layout.outerBand(of: slot),
                            scale: scale
                        )
                    )
                    .frame(width: slot.iconSize, height: slot.iconSize)
                    .position(moved(slot.iconCenter, by: shift))
                    .animation(DockMotion.track, value: shift)
                }
            }
        }
        .applyOrbColorScheme(settings.appearanceTheme)
    }

    // MARK: Layout

    /// The apps in your Dock (pinned first, then running ones), or a few system apps on a
    /// fresh install, so the preview looks like your Dock rather than a mock-up.
    private var sampleItems: [DockItem] {
        let own = (appManager.pinnedItems + appManager.runningOnlyItems).filter { !$0.isBackgroundOnly }
        return Array(own.prefix(Self.maxTiles))
    }

    private func previewLayout(in size: CGSize) -> DockLayout {
        let edge = settings.dockEdge
        let iconSize = CGFloat(settings.iconSize)
        let extent = iconSize + DockLayoutMetrics.tileGap
        let length = (edge.isVertical ? size.height - topInset : size.width) - Self.margin * 2
            - Self.stretch(extent: extent, magnification: magnification)
        let room = length - DockLayoutMetrics.endPadding * 2 - DockLayoutMetrics.dividerExtent
        let shown = Array(sampleItems.prefix(max(3, Int((room / extent).rounded(.toNearestOrAwayFromZero)))))
        return DockLayout.make(DockLayoutInput(
            edge: edge,
            iconSize: iconSize,
            pinnedIDs: shown.filter(\.isPinned).map(\.id),
            runningIDs: shown.filter { !$0.isPinned }.map(\.id),
            trayIDs: [],
            folderIDs: [],
            showTrash: false,
            maxLength: length
        ))
    }

    private func barFrame(layout: DockLayout, in size: CGSize) -> CGRect {
        let gap = DockLayoutMetrics.edgeGap
        let origin: CGPoint
        switch layout.edge {
        case .bottom: origin = CGPoint(x: (size.width - layout.size.width) / 2, y: size.height - gap - layout.size.height)
        case .left: origin = CGPoint(x: gap, y: topInset + (size.height - topInset - layout.size.height) / 2)
        case .right: origin = CGPoint(x: size.width - gap - layout.size.width, y: topInset + (size.height - topInset - layout.size.height) / 2)
        }
        return CGRect(origin: origin, size: layout.size)
    }

    /// The bar and the space its magnified icons grow into.
    private func hoverArea(_ bar: CGRect, _ layout: DockLayout) -> CGRect {
        let lift = layout.iconSize * (magnification + 0.02)
        return layout.isVertical ? bar.insetBy(dx: -lift, dy: 0) : bar.insetBy(dx: 0, dy: -lift)
    }

    private func press(at location: CGPoint, layout: DockLayout, bar: CGRect) {
        guard hoverArea(bar, layout).contains(location) else { return }
        func clamped(_ value: CGFloat) -> CGFloat { min(max(value, 1), layout.thickness - 1) }
        let local = layout.isVertical
            ? CGPoint(x: clamped(location.x - bar.minX), y: location.y - bar.minY)
            : CGPoint(x: location.x - bar.minX, y: clamped(location.y - bar.minY))
        guard let id = layout.slot(at: local)?.kind.appID else { return }
        pressedID = id
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) {
            if pressedID == id { pressedID = nil }
        }
    }
}
