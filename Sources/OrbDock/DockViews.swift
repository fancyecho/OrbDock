import AppKit
import SwiftUI

// MARK: - Root

struct DockRootView: View {
    @ObservedObject var controller: DockController
    @ObservedObject var settings: OrbDockSettings
    @ObservedObject var appManager: AppManager
    @ObservedObject var files: FileStackManager
    @ObservedObject var badges: DockBadgeService
    @ObservedObject var attention: DockAttentionService
    @Namespace private var glassNamespace

    init(controller: DockController) {
        self.controller = controller
        self.settings = controller.settings
        self.appManager = controller.appManager
        self.files = controller.files
        self.badges = controller.badges
        self.attention = controller.attention
    }

    var body: some View {
        let panel = controller.panelSize
        let bar = controller.barFrame
        let layout = controller.layout

        ZStack(alignment: .topLeading) {
            Color.clear

            // The strip hands over to the bar's glass drop as the Dock reveals, and takes back
            // over once the glass has drawn itself back in.
            EdgeHintView(edge: layout.edge, theme: settings.appearanceTheme)
                .position(EdgeHintGeometry.center(bar: bar, panel: panel, edge: layout.edge))
                .opacity(showsEdgeHint ? 1 : 0)
                .animation(showsEdgeHint ? .easeOut(duration: 0.16).delay(0.14) : .easeOut(duration: 0.08), value: showsEdgeHint)
                .allowsHitTesting(false)

            // While hidden, an app asking for attention hops out of the screen edge where its
            // tile would be — the native Dock's peek. At rest it sits just past the edge.
            let peeks = attentionPeeks(layout: layout, bar: bar, panel: panel)
            ZStack(alignment: .topLeading) {
                ForEach(peeks) { peek in
                    IconImage(image: peek.icon, size: layout.iconSize)
                        .iconMotion(.attention, isActive: true, size: layout.iconSize * 2, edge: layout.edge)
                        .position(peek.center)
                        .transition(.opacity)
                }
            }
            .frame(width: panel.width, height: panel.height, alignment: .topLeading)
            .animation(.easeOut(duration: 0.25), value: peeks.map(\.id))
            .allowsHitTesting(false)

            ZStack(alignment: .topLeading) {
                // The bar keeps its glass in a container of its own (see DockBarView): transient
                // glass (labels, window strips) must never merge with it, or the bar's whole shape
                // re-renders and flashes. It animates its own reveal (DockEmerge), so it is never
                // moved or faded here.
                DockBarView(controller: controller, settings: settings, appManager: appManager, files: files,
                            badges: badges, attention: attention)
                    .frame(width: bar.width, height: bar.height)
                    .position(x: bar.midX, y: bar.midY)
                    .frame(width: panel.width, height: panel.height, alignment: .topLeading)

                // One transient glass shape that morphs between label, droplet and window strip.
                OrbGlassGroup {
                    transientGlass
                        .frame(width: panel.width, height: panel.height, alignment: .topLeading)
                }
                .opacity(controller.isShown ? 1 : 0)
            }
            .allowsHitTesting(controller.isShown)

            if let drag = controller.dragState {
                FloatingDragIcon(
                    image: dragImage(for: drag),
                    size: layout.iconSize * 1.06,
                    isRemoving: drag.isRemoving,
                    theme: settings.appearanceTheme
                )
                .position(drag.panelPoint)
                .allowsHitTesting(false)
            }
        }
        .frame(width: panel.width, height: panel.height, alignment: .topLeading)
        .animation(.spring(response: 0.3, dampingFraction: 0.86), value: layout)
        .applyOrbColorScheme(settings.appearanceTheme)
    }

    // MARK: Transient Glass (label ↔ window strip)

    private static let transientGlassID = "transientGlass"

    /// At most one of these exists at a time and they share a glass ID, so hovering a running app
    /// grows its name label straight into the window strip, and closing shrinks it back.
    @ViewBuilder
    private var transientGlass: some View {
        let theme = settings.appearanceTheme
        if let strip = controller.windowStrip, strip.phase == .open {
            WindowStripView(
                state: strip,
                appIcon: appManager.item(withID: strip.appID)?.icon ?? NSImage(),
                previews: controller.previews
            )
            .frame(width: strip.frame.width, height: strip.frame.height)
            .orbGlass(theme: theme, in: RoundedRectangle(cornerRadius: 22, style: .continuous), fallbackCornerRadius: 22,
                      morphID: Self.transientGlassID, in: glassNamespace)
            .overlay(WindowStripInteractionOverlay(controller: controller))
            .position(x: strip.frame.midX, y: strip.frame.midY)
            .transition(transientTransition(anchor: edgeGrowAnchor))
        } else if let label = tooltip {
            DockTooltip(text: label.text, theme: theme, morphID: Self.transientGlassID, namespace: glassNamespace)
                .frame(width: label.frameSize.width, height: label.frameSize.height, alignment: label.alignment)
                .position(label.center)
                .transition(transientTransition(anchor: label.growAnchor))
        } else if let strip = controller.windowStrip {
            // A droplet just beyond the icon, used when no label is showing (e.g. while closing).
            Capsule(style: .continuous)
                .fill(Color.primary.opacity(0.001))
                .frame(width: strip.budFrame.width, height: strip.budFrame.height)
                .orbGlass(theme: theme, in: Capsule(style: .continuous), fallbackCornerRadius: 6,
                          morphID: Self.transientGlassID, in: glassNamespace)
                .position(x: strip.budFrame.midX, y: strip.budFrame.midY)
                .transition(.opacity)
        }
    }

    private var edgeGrowAnchor: UnitPoint {
        switch settings.dockEdge {
        case .bottom: return .bottom
        case .left: return .leading
        case .right: return .trailing
        }
    }

    /// With Liquid Glass the shape itself morphs, so content only cross-fades; before macOS 26
    /// the views scale out of the Dock instead.
    private func transientTransition(anchor: UnitPoint) -> AnyTransition {
        if #available(macOS 26.0, *) {
            return .opacity
        }
        return .scale(scale: 0.8, anchor: anchor).combined(with: .opacity)
    }

    // MARK: Attention Peek

    private struct AttentionPeek: Identifiable {
        let id: String
        let icon: NSImage
        let center: CGPoint
    }

    private func attentionPeeks(layout: DockLayout, bar: CGRect, panel: CGSize) -> [AttentionPeek] {
        guard !controller.isShown, settings.showAttention else { return [] }
        let hidden = layout.iconSize / 2 + 2
        return layout.slots.compactMap { slot in
            guard let id = slot.kind.appID,
                  let item = appManager.item(withID: id),
                  attention.isRequesting(item) else { return nil }
            let center: CGPoint
            switch layout.edge {
            case .bottom: center = CGPoint(x: bar.minX + slot.iconCenter.x, y: panel.height + hidden)
            case .left: center = CGPoint(x: -hidden, y: bar.minY + slot.iconCenter.y)
            case .right: center = CGPoint(x: panel.width + hidden, y: bar.minY + slot.iconCenter.y)
            }
            return AttentionPeek(id: id, icon: item.icon, center: center)
        }
    }

    // MARK: Edge Hint

    private var showsEdgeHint: Bool {
        settings.showEdgeHint && !controller.isShown && !controller.isUnderFullScreenApp
            && settings.visibilityPolicy != .alwaysShow
    }

    // MARK: Tooltip

    private struct TooltipPlacement {
        let text: String
        let center: CGPoint
        let frameSize: CGSize
        let alignment: Alignment
        let growAnchor: UnitPoint
    }

    private var tooltip: TooltipPlacement? {
        guard controller.dragState == nil,
              controller.windowStrip?.phase != .open,
              let kind = controller.hoveredSlot,
              controller.openStack != kind,
              let slot = controller.layout.slot(for: kind),
              let text = title(for: kind) else { return nil }

        let bar = controller.barFrame
        let layout = controller.layout
        let gap: CGFloat = 10 + controller.interiorLift
        let center = controller.displayedCenter(of: slot)
        let height: CGFloat = 28
        let sideWidth: CGFloat = 220

        switch layout.edge {
        case .bottom:
            let x = bar.minX + center.x
            let clampedX = min(max(x, 90), controller.panelSize.width - 90)
            return TooltipPlacement(
                text: text,
                center: CGPoint(x: clampedX, y: bar.minY - gap - height / 2),
                frameSize: CGSize(width: 180, height: height),
                alignment: .center,
                growAnchor: .bottom
            )
        case .left:
            return TooltipPlacement(
                text: text,
                center: CGPoint(x: bar.maxX + gap + sideWidth / 2, y: bar.minY + center.y),
                frameSize: CGSize(width: sideWidth, height: height),
                alignment: .leading,
                growAnchor: .leading
            )
        case .right:
            return TooltipPlacement(
                text: text,
                center: CGPoint(x: bar.minX - gap - sideWidth / 2, y: bar.minY + center.y),
                frameSize: CGSize(width: sideWidth, height: height),
                alignment: .trailing,
                growAnchor: .trailing
            )
        }
    }

    private func title(for kind: DockSlotKind) -> String? {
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

    private func dragImage(for drag: DockDragState) -> NSImage {
        switch drag.source {
        case .dockItem(let id, _):
            return appManager.item(withID: id)?.icon ?? NSImage()
        case .externalApplication(let url), .externalFolder(let url):
            return NSWorkspace.shared.icon(forFile: url.path)
        case .dockFolder(let path):
            return files.folderIcon(for: path)
        }
    }
}

// MARK: - Bar

struct DockBarView: View {
    @ObservedObject var controller: DockController
    @ObservedObject var settings: OrbDockSettings
    @ObservedObject var appManager: AppManager
    @ObservedObject var files: FileStackManager
    @ObservedObject var badges: DockBadgeService
    @ObservedObject var attention: DockAttentionService

    var body: some View {
        let layout = controller.layout
        let isShown = controller.isShown
        let barLength = layout.isVertical ? layout.size.height : layout.size.width
        let magnifier = controller.magnifier

        ZStack(alignment: .topLeading) {
            // Only the glass goes in the container. Anything else inside a GlassEffectContainer
            // is composited beneath the glass and comes out blurred, so the tiles sit above it.
            OrbGlassGroup {
                glass(layout: layout, isShown: isShown, magnifier: magnifier)
            }
            .frame(width: layout.size.width, height: layout.size.height, alignment: .topLeading)

            ForEach(Array(layout.dividerOffsets.enumerated()), id: \.offset) { _, offset in
                DockDivider(vertical: layout.isVertical, length: layout.iconSize * 0.62)
                    .dockEmerge(
                        isShown: isShown,
                        order: DockEmergeGeometry.spreadOrder(mainCenter: offset, barLength: barLength),
                        edge: layout.edge
                    )
                    .position(dividerCenter(offset: offset + magnifier.displacement(at: offset), layout: layout))
                    .animation(Self.magnifySpring, value: magnifier.displacement(at: offset))
            }

            ForEach(layout.slots, id: \.kind) { slot in
                tile(for: slot, layout: layout)
                    .frame(width: slot.iconSize, height: slot.iconSize)
                    .dockEmerge(
                        isShown: isShown,
                        order: DockEmergeGeometry.spreadOrder(
                            mainCenter: slot.mainCenter(vertical: layout.isVertical),
                            barLength: barLength
                        ),
                        edge: layout.edge
                    )
                    .position(controller.displayedCenter(of: slot))
                    .animation(Self.magnifySpring, value: magnifier.displacement(at: slot.mainCenter(vertical: layout.isVertical)))
            }
        }
        .frame(width: layout.size.width, height: layout.size.height, alignment: .topLeading)
        .overlay(DockInteractionOverlay(controller: controller).padding(liftInsets(for: layout)))
    }

    /// The bar's glass. Hidden, it is a drop at the edge strip; revealing swells it into the bar
    /// (overshooting a little, like liquid), and hiding draws it back into the strip.
    /// How tiles follow the pointer: quick enough to track it, soft enough not to jitter.
    static let magnifySpring = Animation.spring(response: 0.2, dampingFraction: 0.82)

    private func glass(layout: DockLayout, isShown: Bool, magnifier: DockMagnifier) -> some View {
        // Magnified icons push the bar's ends outward; the glass stretches with them.
        let reach = magnifier.endExtension(length: layout.isVertical ? layout.size.height : layout.size.width)
        let open = layout.isVertical
            ? CGRect(x: 0, y: reach.start, width: layout.size.width, height: layout.size.height - reach.start + reach.end)
            : CGRect(x: reach.start, y: 0, width: layout.size.width - reach.start + reach.end, height: layout.size.height)
        let still = DockEmergeMotion.reduceMotion
        let rect = isShown || still
            ? open
            : DockEmergeGeometry.collapsedRect(bar: controller.barFrame, panel: controller.panelSize, edge: layout.edge)
        return Color.clear
            .frame(width: rect.width, height: rect.height)
            .orbGlass(theme: settings.appearanceTheme, in: DockBarShape(), fallbackCornerRadius: cornerRadius(for: layout),
                      crystalWhenClear: true, isOverWindow: controller.isOverWindow)
            .position(x: rect.midX, y: rect.midY)
            .animation(Self.magnifySpring, value: CGSize(width: reach.start, height: reach.end))
            .animation(isShown ? DockEmergeMotion.grow : DockEmergeMotion.shrink, value: isShown)
            // Visible at once when revealing; on hiding it fades only once it is nearly back
            // in the strip, where the edge hint takes over.
            .animation(isShown ? .easeOut(duration: 0.08) : .easeIn(duration: 0.08).delay(still ? 0 : 0.13)) {
                $0.opacity(isShown ? 1 : 0)
            }
            .allowsHitTesting(false)
    }

    /// The interaction layer reaches over the space magnified icons grow into.
    private func liftInsets(for layout: DockLayout) -> EdgeInsets {
        let lift = -controller.interiorLift
        switch layout.edge {
        case .bottom: return EdgeInsets(top: lift, leading: 0, bottom: 0, trailing: 0)
        case .left: return EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: lift)
        case .right: return EdgeInsets(top: 0, leading: lift, bottom: 0, trailing: 0)
        }
    }

    private func cornerRadius(for layout: DockLayout) -> CGFloat {
        (layout.thickness * 0.42).rounded()
    }

    private func dividerCenter(offset: CGFloat, layout: DockLayout) -> CGPoint {
        let interiorCenter = DockLayoutMetrics.crossPadding + layout.iconSize / 2
        let cross: CGFloat = layout.edge == .left ? layout.thickness - interiorCenter : interiorCenter
        return layout.isVertical ? CGPoint(x: cross, y: offset) : CGPoint(x: offset, y: cross)
    }

    @ViewBuilder
    private func tile(for slot: DockSlot, layout: DockLayout) -> some View {
        let scale = magnification(for: slot, layout: layout)
        let isPressed = controller.pressedSlot == slot.kind
        let isDropTarget = controller.dropTarget == slot.kind
        let anchor = edgeAnchor(layout.edge)
        let reflection = DockReflectionConfig(
            style: settings.reflectionStyle,
            edge: layout.edge,
            band: reflectionBand(for: slot, layout: layout),
            scale: scale
        )

        switch slot.kind {
        case .app(let id):
            if id == DockPanelMetrics.externalPlaceholderID || id == controller.dragState?.draggedItemID {
                Color.clear
            } else if let item = appManager.item(withID: id) {
                AppTileView(
                    item: item,
                    iconSize: slot.iconSize,
                    edge: layout.edge,
                    scale: scale,
                    anchor: anchor,
                    isPressed: isPressed,
                    isDropTarget: isDropTarget,
                    isLaunching: appManager.launchingIDs.contains(id),
                    isRequestingAttention: settings.showAttention && attention.isRequesting(item),
                    badge: settings.showBadges ? badges.badge(for: item) : nil,
                    reflection: reflection
                )
            }
        case .trayStack:
            TrayStackTileView(
                items: appManager.trayItems,
                iconSize: slot.iconSize,
                isOpen: controller.openStack == .trayStack,
                isPressed: isPressed,
                reflection: reflection
            )
            .scaleEffect(scale, anchor: anchor)
            .animation(.spring(response: 0.2, dampingFraction: 0.82), value: scale)
        case .folder(let path):
            if path == DockPanelMetrics.externalFolderPlaceholderID || path == controller.dragState?.draggedFolderPath {
                Color.clear
            } else {
                FolderStackTileView(
                    path: path,
                    files: files,
                    iconSize: slot.iconSize,
                    isOpen: controller.openStack == slot.kind,
                    isPressed: isPressed,
                    isDropTarget: isDropTarget,
                    displayMode: settings.displayMode(forFolder: path),
                    reflection: reflection
                )
                .scaleEffect(scale, anchor: anchor)
                .animation(.spring(response: 0.2, dampingFraction: 0.82), value: scale)
            }
        case .trash:
            TrashTileView(
                isFull: files.isTrashFull,
                iconSize: slot.iconSize,
                isPressed: isPressed,
                isDropTarget: isDropTarget,
                reflection: reflection
            )
            .scaleEffect(scale, anchor: anchor)
            .animation(.spring(response: 0.2, dampingFraction: 0.82), value: scale)
        }
    }

    /// The strip of glass between a tile and the bar's outer edge, which its reflection fills.
    private func reflectionBand(for slot: DockSlot, layout: DockLayout) -> CGFloat {
        let half = slot.iconSize / 2
        switch layout.edge {
        case .bottom: return layout.size.height - (slot.iconCenter.y + half)
        case .left: return slot.iconCenter.x - half
        case .right: return layout.size.width - (slot.iconCenter.x + half)
        }
    }

    /// Scale of a tile under the hover magnification (see DockMagnifier).
    private func magnification(for slot: DockSlot, layout: DockLayout) -> CGFloat {
        controller.magnifier.scale(at: slot.mainCenter(vertical: layout.isVertical))
    }

    private func edgeAnchor(_ edge: DockEdge) -> UnitPoint {
        switch edge {
        case .bottom: return .bottom
        case .left: return .leading
        case .right: return .trailing
        }
    }
}

private struct DockDivider: View {
    let vertical: Bool
    let length: CGFloat

    var body: some View {
        Capsule()
            .fill(Color.primary.opacity(0.18))
            .frame(width: vertical ? length : 1, height: vertical ? 1 : length)
    }
}

// MARK: - Tiles

struct IconImage: View {
    let image: NSImage
    let size: CGFloat

    var body: some View {
        Image(nsImage: image)
            .resizable()
            .interpolation(.high)
            .aspectRatio(contentMode: .fit)
            .frame(width: size, height: size)
    }
}

struct AppTileView: View {
    let item: DockItem
    let iconSize: CGFloat
    let edge: DockEdge
    let scale: CGFloat
    let anchor: UnitPoint
    let isPressed: Bool
    let isDropTarget: Bool
    let isLaunching: Bool
    let isRequestingAttention: Bool
    let badge: String?
    let reflection: DockReflectionConfig

    /// Ripples sent across the lake: one when a launch finishes, one on every attention hop.
    @State private var ripples = 0

    var body: some View {
        let isLake = reflection.resolvedStyle(rippleAvailable: DockShaders.library != nil) == .lake
        ZStack {
            IconImage(image: item.icon, size: iconSize)
                .opacity(item.isHidden ? 0.5 : 1)
                .brightness(isPressed ? -0.22 : 0)
                // Before the reflection, so the reflection moves with the icon (mirrored).
                .iconMotion(.attention, isActive: isRequestingAttention, size: iconSize, edge: edge)
                .iconMotion(.float, isActive: isLaunching && isLake, size: iconSize, edge: edge)
                .dockReflection(reflection, tileSize: iconSize, pulse: isPressed, wave: ripples)
                .overlay {
                    if isDropTarget {
                        RoundedRectangle(cornerRadius: iconSize * 0.26, style: .continuous)
                            .strokeBorder(Color.accentColor.opacity(0.9), lineWidth: 2)
                            .padding(-3)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if let badge {
                        BadgeView(text: badge, iconSize: iconSize)
                            .offset(x: iconSize * 0.12, y: -iconSize * 0.08)
                            .transition(.scale(scale: 0.4).combined(with: .opacity))
                    }
                }
                .animation(.spring(response: 0.3, dampingFraction: 0.6), value: badge)
                .scaleEffect(scale * (isDropTarget ? 1.12 : 1), anchor: anchor)
                .animation(.spring(response: 0.2, dampingFraction: 0.82), value: scale)
                .animation(.spring(response: 0.22, dampingFraction: 0.7), value: isDropTarget)

            // Above the icon so the light sits on the reflection, like light on water.
            RunningLight(state: lightState, edge: edge, iconSize: iconSize)
                .offset(lightOffset)
        }
        .frame(width: iconSize, height: iconSize)
        .onChange(of: isLaunching) { wasLaunching, launching in
            // The app is up: it settles onto the water with a ripple.
            if wasLaunching, !launching, item.isRunning { ripples += 1 }
        }
        .task(id: isRequestingAttention) {
            guard isRequestingAttention else { return }
            // A ripple as each big hop lands (see IconMotion.attention).
            try? await Task.sleep(nanoseconds: 550_000_000)
            while !Task.isCancelled {
                ripples += 1
                try? await Task.sleep(nanoseconds: UInt64(IconMotion.attention.period * 1_000_000_000))
            }
        }
    }

    private var lightState: RunningLight.State {
        if isLaunching { return .launching }
        guard item.isRunning else { return .off }
        if isRequestingAttention { return .attention }
        if item.isActive { return .active }
        if item.isHidden { return .hidden }
        return .running
    }

    /// The light sits in the band between the icon and the screen edge.
    private var lightOffset: CGSize {
        let distance = iconSize / 2 + DockLayoutMetrics.lightDistance
        switch edge {
        case .bottom: return CGSize(width: 0, height: distance)
        case .left: return CGSize(width: -distance, height: 0)
        case .right: return CGSize(width: distance, height: 0)
        }
    }
}

/// Running state expressed as light on the glass rather than coloured dots:
/// a soft pool with a crisp core; the frontmost app glows brightest, a launching app breathes.
struct RunningLight: View {
    enum State: Equatable {
        case off
        case running
        case active
        case hidden
        case launching
        /// Asking for attention: a warm amber, distinct from the blue of the frontmost app.
        case attention
    }

    let state: State
    let edge: DockEdge
    let iconSize: CGFloat

    @SwiftUI.State private var breathe = false
    @Environment(\.colorScheme) private var colorScheme

    private var isDark: Bool { colorScheme == .dark }

    var body: some View {
        let vertical = edge.isVertical
        let isStrong = state == .active || state == .attention
        let coreLength: CGFloat = isStrong ? 12 : 4
        let poolLength = iconSize * (isStrong ? 0.8 : 0.55)

        ZStack {
            Ellipse()
                .fill(
                    RadialGradient(
                        colors: [glowColor.opacity(poolOpacity), glowColor.opacity(0)],
                        center: .center,
                        startRadius: 0,
                        endRadius: poolLength / 2
                    )
                )
                .frame(width: vertical ? 12 : poolLength, height: vertical ? poolLength : 12)

            Capsule()
                .fill(coreColor)
                .frame(width: vertical ? 4 : coreLength, height: vertical ? coreLength : 4)
                .overlay {
                    if state == .hidden {
                        Capsule().strokeBorder(neutral.opacity(isDark ? 0.7 : 0.5), lineWidth: 1)
                    }
                }
                .background {
                    // A breath of the opposite tone, unseen until the glass takes on the dot's own:
                    // a dark dot over a dark window, a white one over a page. Soft, because an
                    // outline would read as the hollow ring of a hidden app.
                    if state == .running {
                        Capsule()
                            .fill(isDark ? Color.black.opacity(0.3) : Color.white.opacity(0.6))
                            .padding(-2)
                            .blur(radius: 1.5)
                    }
                }
                .shadow(color: glowColor.opacity(haloOpacity), radius: isStrong ? 4 : 2)
        }
        .opacity(state == .off ? 0 : (breathe ? 0.45 : 1))
        .scaleEffect(breathe ? 1.25 : 1)
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: state)
        .onAppear { updateBreathing() }
        .onChange(of: state) { _, _ in updateBreathing() }
    }

    /// Light on a dark Dock, a soft graphite on a light one — pure black read as harsh.
    private var neutral: Color {
        isDark ? .white : .black
    }

    private var glowColor: Color {
        switch state {
        case .active, .launching: return .accentColor
        case .attention: return OrbAccents.transientAmber
        case .off, .running, .hidden: return neutral
        }
    }

    private var coreColor: Color {
        switch state {
        case .off, .hidden: return .clear
        case .active, .launching: return .accentColor
        case .attention: return OrbAccents.transientAmber
        case .running: return neutral.opacity(isDark ? 0.85 : 0.58)
        }
    }

    private var poolOpacity: Double {
        switch state {
        case .off: return 0
        case .active, .attention: return isDark ? 0.42 : 0.30
        case .launching: return isDark ? 0.36 : 0.26
        case .running: return isDark ? 0.16 : 0.05
        case .hidden: return isDark ? 0.08 : 0.03
        }
    }

    /// A glow reads as light in the dark; in the light it reads as a smudge, so only colour glows.
    private var haloOpacity: Double {
        switch state {
        case .active, .attention: return 0.7
        case .launching: return 0.45
        case .running, .hidden: return isDark ? 0.35 : 0
        case .off: return 0
        }
    }

    /// Breathes only while launching (bounded by the launch timeout), never while idle.
    private func updateBreathing() {
        if state == .launching {
            withAnimation(.easeInOut(duration: 0.55).repeatForever(autoreverses: true)) {
                breathe = true
            }
        } else if breathe {
            withAnimation(.easeOut(duration: 0.2)) {
                breathe = false
            }
        }
    }
}

/// Notification badge in the system Dock's visual language, scaled to the icon.
private struct BadgeView: View {
    let text: String
    let iconSize: CGFloat

    var body: some View {
        let height = max(14, iconSize * 0.36)
        Text(text)
            .font(.system(size: height * 0.62, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(.white)
            .lineLimit(1)
            .padding(.horizontal, text.count > 1 ? height * 0.3 : 0)
            .frame(minWidth: height, minHeight: height)
            .background(
                Capsule(style: .continuous)
                    .fill(Color(red: 1.0, green: 0.23, blue: 0.19))
                    .shadow(color: .black.opacity(0.25), radius: 1.5, y: 0.5)
            )
            .fixedSize()
    }
}

/// The tray as one calm tile: a translucent well holding up to four app icons, like a folder.
/// It keeps the Dock's rhythm of equal tiles instead of a cluster of tiny icons.
private struct TrayStackTileView: View {
    let items: [DockItem]
    let iconSize: CGFloat
    let isOpen: Bool
    let isPressed: Bool
    let reflection: DockReflectionConfig

    private enum Cell: Identifiable {
        case icon(DockItem)
        case overflow(Int)

        var id: String {
            switch self {
            case .icon(let item): return item.id
            case .overflow(let count): return "overflow-\(count)"
            }
        }
    }

    var body: some View {
        let wellSize = iconSize * 0.9
        let corner = wellSize * 0.27
        ZStack {
            RoundedRectangle(cornerRadius: corner, style: .continuous)
                .fill(Color.primary.opacity(isOpen ? 0.16 : 0.085))
            RoundedRectangle(cornerRadius: corner, style: .continuous)
                .strokeBorder(Color.primary.opacity(isOpen ? 0.22 : 0.13), lineWidth: 0.6)
            mosaic(wellSize: wellSize)
        }
        .frame(width: wellSize, height: wellSize)
        .frame(width: iconSize, height: iconSize)
        .brightness(isPressed ? -0.15 : 0)
        .animation(.easeOut(duration: 0.18), value: isOpen)
        .dockReflection(reflection, tileSize: iconSize, contentInset: (1 - 0.9) / 2, pulse: isPressed)
    }

    @ViewBuilder
    private func mosaic(wellSize: CGFloat) -> some View {
        if items.count == 1, let only = items.first {
            IconImage(image: only.icon, size: wellSize * 0.66)
        } else {
            let cellSize = wellSize * 0.36
            let gap = wellSize * 0.08
            let rows = cells.chunked(into: 2)
            VStack(spacing: gap) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    HStack(spacing: gap) {
                        ForEach(row) { cell in
                            cellView(cell, size: cellSize)
                        }
                    }
                }
            }
        }
    }

    /// Up to four icons; with more apps the last cell becomes a "+N" count.
    private var cells: [Cell] {
        if items.count <= 4 {
            return items.map { .icon($0) }
        }
        return items.prefix(3).map { .icon($0) } + [.overflow(items.count - 3)]
    }

    @ViewBuilder
    private func cellView(_ cell: Cell, size: CGFloat) -> some View {
        switch cell {
        case .icon(let item):
            IconImage(image: item.icon, size: size)
        case .overflow(let count):
            Text("+\(count)")
                .font(.system(size: size * 0.42, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.primary.opacity(0.78))
                .frame(width: size, height: size)
                .background(
                    RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                        .fill(Color.primary.opacity(0.1))
                )
        }
    }
}

private extension Array {
    func chunked(into size: Int) -> [[Element]] {
        stride(from: 0, to: count, by: size).map { Array(self[$0..<Swift.min($0 + size, count)]) }
    }
}

/// A folder stack: its newest items fanned like the native Dock's stacks (with the folder's own
/// icon as a corner badge, so Downloads and Documents stay tellable apart), or just the folder
/// icon. A file landing in the folder drops onto the tile, which bounces and ripples the lake.
private struct FolderStackTileView: View {
    let path: String
    @ObservedObject var files: FileStackManager
    let iconSize: CGFloat
    let isOpen: Bool
    let isPressed: Bool
    let isDropTarget: Bool
    let displayMode: FolderDisplayMode
    let reflection: DockReflectionConfig

    /// The arrival whose drop has started. While a newer one is pending, the newest file is
    /// held above the stack, so it never flashes in place before falling.
    @State private var droppedSerial = 0
    /// 0 while the newest file hangs above the stack, 1 once it has landed.
    @State private var dropProgress: CGFloat = 1

    var body: some View {
        let recent = Array(files.entries(for: path).prefix(3))
        let arrival = files.arrival(for: path)
        let arrivalSerial = arrival?.serial ?? 0
        let progress = arrivalSerial != droppedSerial ? 0 : dropProgress
        let anchor = edgeAnchor
        ZStack {
            if displayMode == .folder || recent.isEmpty {
                IconImage(image: files.folderIcon(for: path), size: iconSize)
            } else {
                // Older files fanned behind the newest one.
                ForEach(Array(recent.enumerated().dropFirst().reversed()), id: \.element.id) { index, entry in
                    preview(of: entry)
                        .rotationEffect(.degrees(isOpen ? 0 : fanAngle(index)))
                        .offset(x: isOpen ? 0 : CGFloat(index) * 2.5, y: CGFloat(index) * -2)
                }
                // The newest file is its own layer rather than part of the ForEach: animations
                // driven from here don't reach views inside it, and this one has to fall.
                if let newest = recent.first {
                    let isLanding = arrival?.isLanding(newest.url) == true
                    let remaining = isLanding ? 1 - progress : 0
                    preview(of: newest)
                        .offset(x: dropDistance.width * remaining, y: dropDistance.height * remaining)
                        .opacity(isLanding ? Double(min(1, max(0, progress * 2.5))) : 1)
                }
                IconImage(image: files.folderIcon(for: path), size: iconSize * 0.4)
                    .shadow(color: .black.opacity(0.22), radius: 1.5, y: 1)
                    .offset(x: iconSize * 0.31, y: iconSize * 0.31)
            }
        }
        .frame(width: iconSize, height: iconSize)
        .brightness(isPressed ? -0.2 : 0)
        .animation(.spring(response: 0.3, dampingFraction: 0.78), value: isOpen)
        .keyframeAnimator(initialValue: CGFloat(1), trigger: arrivalSerial) { content, scale in
            content.scaleEffect(scale, anchor: anchor)
        } keyframes: { _ in
            // Wait for the file to fall, give a little on impact, then settle.
            KeyframeTrack {
                CubicKeyframe(1, duration: 0.2)
                SpringKeyframe(1.1, duration: 0.12, spring: .snappy)
                SpringKeyframe(1, duration: 0.5, spring: .bouncy)
            }
        }
        .dockReflection(reflection, tileSize: iconSize, pulse: isPressed, wave: arrivalSerial)
        .scaleEffect(isDropTarget ? 1.12 : 1, anchor: anchor)
        .animation(.spring(response: 0.22, dampingFraction: 0.7), value: isDropTarget)
        .onChange(of: arrivalSerial) { _, serial in
            startDrop(serial)
        }
    }

    private func startDrop(_ serial: Int) {
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still) {
            droppedSerial = serial
            dropProgress = DockEmergeMotion.reduceMotion ? 1 : 0
        }
        guard !DockEmergeMotion.reduceMotion else { return }
        // Next turn of the run loop, so the raised position is drawn before the fall begins.
        DispatchQueue.main.async {
            withAnimation(.spring(response: 0.42, dampingFraction: 0.62)) {
                dropProgress = 1
            }
        }
    }

    private func preview(of entry: FileEntry) -> some View {
        FilePreviewImage(
            image: files.preview(for: entry, pointSize: iconSize),
            size: iconSize * 0.82,
            isThumbnail: files.hasThumbnail(for: entry)
        )
        .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
    }

    private func fanAngle(_ index: Int) -> Double {
        [0, -9, 8][min(index, 2)]
    }

    /// A new file falls in from the screen's interior side.
    private var dropDistance: CGSize {
        let distance = iconSize * 0.8
        switch reflection.edge {
        case .bottom: return CGSize(width: 0, height: -distance)
        case .left: return CGSize(width: distance, height: 0)
        case .right: return CGSize(width: -distance, height: 0)
        }
    }

    private var edgeAnchor: UnitPoint {
        switch reflection.edge {
        case .bottom: return .bottom
        case .left: return .leading
        case .right: return .trailing
        }
    }
}

/// A file's preview. Quick Look thumbnails get rounded corners and a hairline so photos and white
/// documents keep an edge on glass; file icons already carry their own shape.
///
/// One view for both, with only its image and styling changing: swapping in a different view
/// when the thumbnail arrives would escape any animation in flight (a file dropping onto its
/// stack lands in place instead of falling).
struct FilePreviewImage: View {
    let image: NSImage
    let size: CGFloat
    let isThumbnail: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: isThumbnail ? max(2, size * 0.06) : 0, style: .continuous)
        Image(nsImage: image)
            .resizable()
            .interpolation(.high)
            .aspectRatio(contentMode: .fit)
            .clipShape(shape)
            .overlay(shape.strokeBorder(Color.primary.opacity(isThumbnail ? 0.16 : 0), lineWidth: 0.5))
            .frame(width: size, height: size)
    }
}

private struct TrashTileView: View {
    let isFull: Bool
    let iconSize: CGFloat
    let isPressed: Bool
    let isDropTarget: Bool
    let reflection: DockReflectionConfig

    var body: some View {
        IconImage(image: trashIcon, size: iconSize)
            .brightness(isPressed ? -0.2 : 0)
            .dockReflection(reflection, tileSize: iconSize, pulse: isPressed)
            .scaleEffect(isDropTarget ? 1.12 : 1)
            .animation(.spring(response: 0.22, dampingFraction: 0.7), value: isDropTarget)
    }

    private var trashIcon: NSImage {
        isFull ? SystemTrashIcons.full : SystemTrashIcons.empty
    }
}

/// The Trash icons Finder and the system Dock use: a white, translucent glass bin (with papers
/// when full). `NSImage.trashEmptyName` resolves to a dark variant instead, which looked black in
/// both appearances.
enum SystemTrashIcons {
    private static let resources = "/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/"

    static let empty: NSImage = NSImage(contentsOfFile: resources + "TrashIcon.icns")
        ?? NSImage(named: NSImage.trashEmptyName) ?? NSImage()
    static let full: NSImage = NSImage(contentsOfFile: resources + "FullTrashIcon.icns")
        ?? NSImage(named: NSImage.trashFullName) ?? NSImage()
}

// MARK: - Overlays

struct DockTooltip: View {
    let text: String
    let theme: AppearanceTheme
    var morphID: String? = nil
    var namespace: Namespace.ID? = nil

    var body: some View {
        Text(text)
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(.primary)
            .lineLimit(1)
            .padding(.horizontal, 12)
            .frame(height: 28)
            .orbGlass(theme: theme, in: Capsule(style: .continuous), fallbackCornerRadius: 14,
                      morphID: morphID, in: namespace)
            .fixedSize()
    }
}

private struct EdgeHintView: View {
    let edge: DockEdge
    let theme: AppearanceTheme

    var body: some View {
        Capsule(style: .continuous)
            .fill(Color.primary.opacity(0.22))
            .frame(
                width: edge.isVertical ? EdgeHintGeometry.thickness : EdgeHintGeometry.length,
                height: edge.isVertical ? EdgeHintGeometry.length : EdgeHintGeometry.thickness
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(Color.white.opacity(0.35), lineWidth: 0.5)
            )
    }
}

private struct FloatingDragIcon: View {
    let image: NSImage
    let size: CGFloat
    let isRemoving: Bool
    let theme: AppearanceTheme

    var body: some View {
        VStack(spacing: 6) {
            IconImage(image: image, size: size)
                .shadow(color: .black.opacity(0.25), radius: 8, y: 4)
                .opacity(isRemoving ? 0.55 : 0.95)
                .scaleEffect(isRemoving ? 0.86 : 1)
            if isRemoving {
                DockTooltip(text: "移除", theme: theme)
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
            }
        }
        .animation(.spring(response: 0.24, dampingFraction: 0.8), value: isRemoving)
    }
}

// MARK: - AppKit Interaction Layer

/// One AppKit view over the whole bar handles clicks, drags and file drops. Slots are resolved
/// through the shared `DockLayout`, so hit areas always match what is drawn.
struct DockInteractionOverlay: NSViewRepresentable {
    let controller: DockController

    func makeNSView(context: Context) -> DockInteractionView {
        let view = DockInteractionView()
        view.controller = controller
        return view
    }

    func updateNSView(_ nsView: DockInteractionView, context: Context) {
        nsView.controller = controller
    }
}

final class DockInteractionView: NSView {
    weak var controller: DockController?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        controller?.mouseDown(event: event, in: self)
    }

    override func mouseDragged(with event: NSEvent) {
        controller?.mouseDragged(event: event)
    }

    override func mouseUp(with event: NSEvent) {
        controller?.mouseUp(event: event)
    }

    override func rightMouseDown(with event: NSEvent) {
        controller?.rightMouseDown(event: event, in: self)
    }

    // MARK: Drag Destination

    private func fileURLs(from info: NSDraggingInfo) -> [URL] {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        return info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL] ?? []
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        draggingUpdated(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        controller?.draggingUpdated(
            urls: fileURLs(from: sender),
            windowPoint: sender.draggingLocation,
            allowedOperations: sender.draggingSourceOperationMask
        ) ?? []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        controller?.endExternalDrop()
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { true }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        controller?.performDrop(urls: fileURLs(from: sender)) ?? false
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        controller?.endExternalDrop()
    }
}
