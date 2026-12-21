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
            let layout = previewLayout(width: geometry.size.width)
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
                case .active(let location) where bar.insetBy(dx: 0, dy: -interiorLift(layout)).contains(location):
                    pointer = location.x - bar.minX
                default:
                    pointer = nil
                }
            }
            .onTapGesture { location in
                press(at: location, layout: layout, bar: bar)
            }
        }
        .frame(height: Self.height(iconSize: settings.iconSize, magnification: settings.effectiveMagnification))
        .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5)
        )
        .task { wallpaper = await DesktopPicture.load(maxPixel: 1400) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Dock 外观预览")
    }

    /// Tall enough for the bar, its magnified icons and a little sky.
    static func height(iconSize: Double, magnification: CGFloat) -> CGFloat {
        let thickness = DockLayoutMetrics.thickness(forIconSize: CGFloat(iconSize))
        let lift = CGFloat(iconSize) * (magnification + 0.02)
        return max(140, thickness + DockLayoutMetrics.edgeGap + lift + 28)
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
        let magnifier = DockMagnifier(
            amount: settings.effectiveMagnification,
            reach: layout.tileExtent * DockMagnifier.reachInTiles,
            pointer: pointer
        )
        let reach = magnifier.endExtension(length: layout.size.width)
        let glass = CGRect(x: reach.start, y: 0, width: layout.size.width - reach.start + reach.end, height: layout.size.height)
        let items = Dictionary(sampleItems.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        return ZStack(alignment: .topLeading) {
            // Only the glass in the container: anything else in it renders blurred beneath it.
            OrbGlassGroup {
                Color.clear
                    .frame(width: glass.width, height: glass.height)
                    .orbGlass(theme: settings.appearanceTheme, in: DockBarShape(), fallbackCornerRadius: layout.thickness * 0.42,
                              crystalWhenClear: true)
                    .position(x: glass.midX, y: glass.midY)
                    .animation(DockBarView.magnifySpring, value: CGSize(width: reach.start, height: reach.end))
            }
            .frame(width: layout.size.width, height: layout.size.height, alignment: .topLeading)

            ForEach(Array(layout.dividerOffsets.enumerated()), id: \.offset) { _, offset in
                Capsule()
                    .fill(Color.primary.opacity(0.18))
                    .frame(width: 1, height: layout.iconSize * 0.62)
                    .position(x: offset + magnifier.displacement(at: offset), y: DockLayoutMetrics.crossPadding + layout.iconSize / 2)
                    .animation(DockBarView.magnifySpring, value: magnifier.displacement(at: offset))
            }

            ForEach(layout.slots, id: \.kind) { slot in
                if let id = slot.kind.appID, let item = items[id] {
                    let scale = magnifier.scale(at: slot.iconCenter.x)
                    let shift = magnifier.displacement(at: slot.iconCenter.x)
                    AppTileView(
                        item: item,
                        iconSize: slot.iconSize,
                        edge: .bottom,
                        scale: scale,
                        anchor: .bottom,
                        isPressed: pressedID == id,
                        isDropTarget: false,
                        isLaunching: false,
                        isRequestingAttention: false,
                        badge: nil,
                        reflection: DockReflectionConfig(
                            style: settings.reflectionStyle,
                            edge: .bottom,
                            band: layout.size.height - (slot.iconCenter.y + slot.iconSize / 2),
                            scale: scale
                        )
                    )
                    .frame(width: slot.iconSize, height: slot.iconSize)
                    .position(x: slot.iconCenter.x + shift, y: slot.iconCenter.y)
                    .animation(DockBarView.magnifySpring, value: shift)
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

    private func previewLayout(width: CGFloat) -> DockLayout {
        let items = sampleItems
        let iconSize = CGFloat(settings.iconSize)
        let extent = iconSize + DockLayoutMetrics.tileGap
        // Leave room for the bar to stretch when hovered (each end moves out by up to
        // amount × reach / 2, see DockMagnifier).
        let stretch = settings.effectiveMagnification * extent * DockMagnifier.reachInTiles
        let room = width - 32 - stretch - DockLayoutMetrics.endPadding * 2 - DockLayoutMetrics.dividerExtent
        let fitting = Int(room / extent)
        let shown = Array(items.prefix(max(3, fitting)))
        let pinned = shown.filter(\.isPinned).map(\.id)
        let running = shown.filter { !$0.isPinned }.map(\.id)
        return DockLayout.make(DockLayoutInput(
            edge: .bottom,
            iconSize: iconSize,
            pinnedIDs: pinned,
            runningIDs: running,
            trayIDs: [],
            folderIDs: [],
            showTrash: false,
            maxLength: width - 32 - stretch
        ))
    }

    private func barFrame(layout: DockLayout, in size: CGSize) -> CGRect {
        CGRect(
            x: (size.width - layout.size.width) / 2,
            y: size.height - DockLayoutMetrics.edgeGap - layout.size.height,
            width: layout.size.width,
            height: layout.size.height
        )
    }

    private func interiorLift(_ layout: DockLayout) -> CGFloat {
        layout.iconSize * (settings.effectiveMagnification + 0.02)
    }

    private func press(at location: CGPoint, layout: DockLayout, bar: CGRect) {
        let local = CGPoint(x: location.x - bar.minX, y: min(max(location.y - bar.minY, 1), layout.thickness - 1))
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
