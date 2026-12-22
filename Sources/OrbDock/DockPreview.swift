import AppKit
import ImageIO
import SwiftUI

/// A live miniature of the Dock on your own desktop picture, at the top of the Appearance tab.
///
/// It is drawn with the real tiles, glass and reflection, so every appearance setting shows
/// here the moment it changes — and it responds like the Dock: hover to magnify, click an icon
/// to send a ripple across the lake.
struct DockPreview: View {
    @ObservedObject var settings: OrbDockSettings
    @ObservedObject var appManager: AppManager

    @State private var pointer: CGFloat?
    @State private var pressedID: String?
    @State private var wallpaper: NSImage?

    init(settings: OrbDockSettings, appManager: AppManager, pointer: CGFloat? = nil) {
        self.settings = settings
        self.appManager = appManager
        _pointer = State(initialValue: pointer)
    }

    private static let cornerRadius: CGFloat = 14
    private static let maxTiles = 7

    var body: some View {
        GeometryReader { geometry in
            let layout = previewLayout(in: geometry.size)
            let bar = barFrame(layout: layout, in: geometry.size)
            ZStack(alignment: .topLeading) {
                backdrop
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
        .frame(height: Self.height(edge: settings.dockEdge, iconSize: settings.iconSize, magnification: settings.effectiveMagnification))
        .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5)
        )
        .task { wallpaper = await DesktopPicture.load(maxPixel: 1400) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Dock 外观预览")
    }

    /// Tall enough for the bar, its magnified icons and a little sky; beside the screen, for a
    /// few icons one above the other.
    static func height(edge: DockEdge, iconSize: Double, magnification: CGFloat) -> CGFloat {
        let icon = CGFloat(iconSize)
        guard edge == .bottom else {
            let m = DockLayoutMetrics.self
            let extent = icon + m.tileGap
            return CGFloat(sideTiles) * extent + m.endPadding * 2 + m.dividerExtent
                + stretch(extent: extent, magnification: magnification) + margin * 2
        }
        let lift = icon * (magnification + 0.02)
        return max(140, DockLayoutMetrics.thickness(forIconSize: icon) + DockLayoutMetrics.edgeGap + lift + 28)
    }

    private static let sideTiles = 3
    /// Clear space kept beyond each end of the bar.
    private static let margin: CGFloat = 16

    /// Room for the bar to stretch when hovered: each end moves out by up to amount × reach / 2
    /// (see DockMagnifier).
    private static func stretch(extent: CGFloat, magnification: CGFloat) -> CGFloat {
        magnification * extent * DockMagnifier.reachInTiles
    }

    // MARK: Backdrop

    @ViewBuilder
    private var backdrop: some View {
        if let wallpaper {
            // Sized by the preview, not the picture: a filled image would otherwise grow the
            // whole preview past its frame.
            Color.clear
                .overlay(alignment: .bottom) {
                    // The bottom of the desktop, where the Dock really sits.
                    Image(nsImage: wallpaper)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                }
                .clipped()
        } else {
            LinearGradient(
                colors: [Color(red: 0.36, green: 0.52, blue: 0.86), Color(red: 0.62, green: 0.45, blue: 0.80), Color(red: 0.93, green: 0.62, blue: 0.55)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
    }

    // MARK: Bar

    private func previewBar(layout: DockLayout) -> some View {
        let vertical = layout.isVertical
        let magnifier = DockMagnifier(
            amount: settings.effectiveMagnification,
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
        let length = (edge.isVertical ? size.height : size.width) - Self.margin * 2
            - Self.stretch(extent: extent, magnification: settings.effectiveMagnification)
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
        case .left: origin = CGPoint(x: gap, y: (size.height - layout.size.height) / 2)
        case .right: origin = CGPoint(x: size.width - gap - layout.size.width, y: (size.height - layout.size.height) / 2)
        }
        return CGRect(origin: origin, size: layout.size)
    }

    /// The bar and the space its magnified icons grow into.
    private func hoverArea(_ bar: CGRect, _ layout: DockLayout) -> CGRect {
        let lift = layout.iconSize * (settings.effectiveMagnification + 0.02)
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

/// The current desktop picture, scaled down for the preview.
enum DesktopPicture {
    static func load(maxPixel: CGFloat) async -> NSImage? {
        guard let screen = NSScreen.main, let url = NSWorkspace.shared.desktopImageURL(for: screen) else { return nil }
        // A picture kept in a privacy-protected folder would raise a consent prompt just to draw
        // a preview; the gradient stands in instead.
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let protected = ["Desktop", "Documents", "Downloads", "Library/Mobile Documents"].map { home + "/" + $0 }
        guard !protected.contains(where: { url.path.hasPrefix($0) }) else { return nil }
        return await Task.detached(priority: .utility) { () -> NSImage? in
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixel,
                kCGImageSourceCreateThumbnailWithTransform: true,
            ]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
            return NSImage(cgImage: image, size: .zero)
        }.value
    }
}
