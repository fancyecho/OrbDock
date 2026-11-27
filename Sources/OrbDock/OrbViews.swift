import AppKit
import SwiftUI

// MARK: - Native macOS 26/27 Liquid Glass Helpers (with macOS 14–15 Fallback)

struct FallbackVisualEffect: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .hudWindow
    var cornerRadius: CGFloat = 0

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = .behindWindow
        view.state = .active
        view.wantsLayer = true
        view.layer?.cornerRadius = cornerRadius
        view.layer?.masksToBounds = true
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.state = .active
        nsView.layer?.cornerRadius = cornerRadius
    }
}

struct OrbGlassModifier<S: InsettableShape>: ViewModifier {
    let theme: AppearanceTheme
    let shape: S
    let interactive: Bool
    let fallbackCornerRadius: CGFloat

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content
                .glassEffect(resolvedGlass, in: shape)
        } else {
            content
                .background(
                    ZStack {
                        FallbackVisualEffect(
                            material: theme == .darkGlass ? .hudWindow : .popover,
                            cornerRadius: fallbackCornerRadius
                        )
                        shape
                            .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.75)
                    }
                )
        }
    }

    @available(macOS 26.0, *)
    private var resolvedGlass: Glass {
        let base: Glass
        switch theme {
        case .systemGlass:
            base = .regular
        case .clearGlass:
            base = .clear
        case .darkGlass:
            base = .regular.tint(Color.black.opacity(0.36))
        }
        return interactive ? base.interactive() : base
    }
}

extension View {
    func orbGlass<S: InsettableShape>(
        theme: AppearanceTheme,
        in shape: S,
        interactive: Bool = false,
        fallbackCornerRadius: CGFloat = 24
    ) -> some View {
        modifier(OrbGlassModifier(
            theme: theme,
            shape: shape,
            interactive: interactive,
            fallbackCornerRadius: fallbackCornerRadius
        ))
    }

    @ViewBuilder
    func applyOrbColorScheme(_ theme: AppearanceTheme) -> some View {
        if theme == .darkGlass {
            self.environment(\.colorScheme, .dark)
        } else {
            self
        }
    }
}

/// Uses `spacing: 0` on `GlassEffectContainer` for GPU-batched native Liquid Glass
/// WITHOUT sticky/blobby merging between adjacent pods or floating labels.
struct OrbGlassGroup<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: 0) {
                content()
            }
        } else {
            content()
        }
    }
}

// MARK: - Precision Arc Shape for Radial Compass Indicator

struct RadialArcSegment: Shape {
    var centerAngle: Double
    var halfSpan: Double

    var animatableData: Double {
        get { centerAngle }
        set { centerAngle = newValue }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let radius = min(rect.width, rect.height) / 2
        path.addArc(
            center: center,
            radius: radius,
            startAngle: .radians(centerAngle - halfSpan),
            endAngle: .radians(centerAngle + halfSpan),
            clockwise: false
        )
        return path
    }
}

// MARK: - Calm Breathing Emerald Pulse for Live Background Apps

struct LivingEmeraldDot: View {
    var size: CGFloat = 5
    @State private var pulse = false

    var body: some View {
        ZStack {
            Circle()
                .fill(OrbAccents.liveEmerald.opacity(pulse ? 0.14 : 0.40))
                .frame(width: size + (pulse ? 4.5 : 1.5), height: size + (pulse ? 4.5 : 1.5))

            Circle()
                .fill(OrbAccents.liveEmerald)
                .frame(width: size, height: size)
        }
        .onAppear {
            withAnimation(.easeInOut(duration: 1.9).repeatForever(autoreverses: true)) {
                pulse = true
            }
        }
    }
}

// MARK: - Reliable AppKit Overlays (Active inside Non-Activating Panel)

struct CollapsedInteractionOverlay: NSViewRepresentable {
    let onHoverChanged: (Bool) -> Void
    let onDragBegin: () -> Void
    let onDragMoved: () -> Void
    let onDragEnd: () -> Void
    let onRightClick: (NSEvent, NSView) -> Void

    func makeNSView(context: Context) -> CollapsedInteractionNSView {
        let view = CollapsedInteractionNSView()
        updateCallbacks(view)
        return view
    }

    func updateNSView(_ nsView: CollapsedInteractionNSView, context: Context) {
        updateCallbacks(nsView)
    }

    private func updateCallbacks(_ view: CollapsedInteractionNSView) {
        view.onHoverChanged = onHoverChanged
        view.onDragBegin = onDragBegin
        view.onDragMoved = onDragMoved
        view.onDragEnd = onDragEnd
        view.onRightClick = onRightClick
    }
}

final class CollapsedInteractionNSView: NSView {
    var onHoverChanged: ((Bool) -> Void)?
    var onDragBegin: (() -> Void)?
    var onDragMoved: (() -> Void)?
    var onDragEnd: (() -> Void)?
    var onRightClick: ((NSEvent, NSView) -> Void)?

    private var trackingAreaRef: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with event: NSEvent) { onHoverChanged?(true) }
    override func mouseExited(with event: NSEvent) { onHoverChanged?(false) }
    override func mouseDown(with event: NSEvent) { onDragBegin?() }
    override func mouseDragged(with event: NSEvent) { onDragMoved?() }
    override func mouseUp(with event: NSEvent) { onDragEnd?() }
    override func rightMouseDown(with event: NSEvent) { onRightClick?(event, self) }
}

struct DragHandleOverlay: NSViewRepresentable {
    let onHoverChanged: (Bool) -> Void
    let onStartDragSession: () -> Void

    func makeNSView(context: Context) -> DragHandleNSView {
        let view = DragHandleNSView()
        view.onHoverChanged = onHoverChanged
        view.onStartDragSession = onStartDragSession
        return view
    }

    func updateNSView(_ nsView: DragHandleNSView, context: Context) {
        nsView.onHoverChanged = onHoverChanged
        nsView.onStartDragSession = onStartDragSession
    }
}

final class DragHandleNSView: NSView {
    var onHoverChanged: ((Bool) -> Void)?
    var onStartDragSession: (() -> Void)?
    private var trackingAreaRef: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .openHand)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with event: NSEvent) {
        onHoverChanged?(true)
    }
    override func mouseExited(with event: NSEvent) {
        onHoverChanged?(false)
    }
    override func mouseDown(with event: NSEvent) {
        NSCursor.closedHand.push()
        defer { NSCursor.pop() }
        onStartDragSession?()
    }
}

struct ItemInteractionOverlay: NSViewRepresentable {
    let onHoverChanged: (Bool) -> Void
    let onLeftClick: (NSEvent, NSView) -> Void
    let onRightClick: (NSEvent, NSView) -> Void

    func makeNSView(context: Context) -> ItemInteractionNSView {
        let view = ItemInteractionNSView()
        view.onHoverChanged = onHoverChanged
        view.onLeftClick = onLeftClick
        view.onRightClick = onRightClick
        return view
    }

    func updateNSView(_ nsView: ItemInteractionNSView, context: Context) {
        nsView.onHoverChanged = onHoverChanged
        nsView.onLeftClick = onLeftClick
        nsView.onRightClick = onRightClick
    }
}

final class ItemInteractionNSView: NSView {
    var onHoverChanged: ((Bool) -> Void)?
    var onLeftClick: ((NSEvent, NSView) -> Void)?
    var onRightClick: ((NSEvent, NSView) -> Void)?

    private var trackingAreaRef: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with event: NSEvent) { onHoverChanged?(true) }
    override func mouseExited(with event: NSEvent) { onHoverChanged?(false) }
    override func mouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        if bounds.contains(local) {
            onLeftClick?(event, self)
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        onRightClick?(event, self)
    }
}

// MARK: - Semantic Accent Palette

enum OrbAccents {
    static let activeCyan = Color(red: 0.08, green: 0.56, blue: 1.0)
    static let liveEmerald = Color(red: 0.16, green: 0.78, blue: 0.44)
    static let transientAmber = Color(red: 0.94, green: 0.62, blue: 0.14)
}

// MARK: - Root Switcher

struct OrbRootView: View {
    @ObservedObject var controller: OrbPanelController
    @ObservedObject var settings: OrbDockSettings
    @ObservedObject var appManager: AppManager

    var body: some View {
        ZStack {
            if controller.isExpanded {
                Group {
                    switch controller.resolvedLayout {
                    case .radial:
                        RadialLauncherView(
                            controller: controller,
                            settings: settings,
                            appManager: appManager
                        )
                    case .compactPill:
                        CompactPillLauncherView(
                            controller: controller,
                            settings: settings,
                            appManager: appManager
                        )
                    }
                }
                .transition(
                    .scale(scale: 0.88, anchor: controller.expansionAnchor)
                        .combined(with: .opacity)
                )
            }

            if !controller.isPanelInExpandedBounds && settings.restingMode != .hotkeyOnly {
                CollapsedOrbView(
                    controller: controller,
                    settings: settings
                )
                .transition(.asymmetric(insertion: .opacity, removal: .identity))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .applyOrbColorScheme(settings.appearanceTheme)
    }
}

// MARK: - Collapsed State (Hardware-Grade Liquid Glass Edge Capsule & Floating Orb)

struct CollapsedOrbView: View {
    @ObservedObject var controller: OrbPanelController
    @ObservedObject var settings: OrbDockSettings

    var body: some View {
        let edge = controller.effectiveSnapEdge
        let hovered = controller.isHoveredCollapsed || controller.isDragging
        let opacity = hovered ? 1.0 : settings.idleOpacity

        ZStack {
            switch edge {
            case .left:
                HStack(spacing: 0) {
                    magneticPillBody(isVertical: true, hovered: hovered)
                        .offset(x: hovered ? 2.5 : 0)
                    Spacer(minLength: 0)
                }
                .padding(.leading, 5)

            case .right:
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    magneticPillBody(isVertical: true, hovered: hovered)
                        .offset(x: hovered ? -2.5 : 0)
                }
                .padding(.trailing, 5)

            case .bottom:
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    magneticPillBody(isVertical: false, hovered: hovered)
                        .offset(y: hovered ? -2.5 : 0)
                }
                .padding(.bottom, 5)

            case .none:
                floatingOrbBody(hovered: hovered)
            }
        }
        .opacity(opacity)
        .overlay(
            CollapsedInteractionOverlay(
                onHoverChanged: { inside in
                    if inside {
                        controller.handleCollapsedMouseEntered()
                    } else {
                        controller.handleCollapsedMouseExited()
                    }
                },
                onDragBegin: { controller.beginDrag() },
                onDragMoved: { controller.continueDrag() },
                onDragEnd: { controller.endDrag() },
                onRightClick: { event, view in
                    controller.showCollapsedContextMenu(event: event, in: view)
                }
            )
        )
    }

    private func magneticPillBody(isVertical: Bool, hovered: Bool) -> some View {
        let thickness: CGFloat = hovered ? 8 : 5
        let length: CGFloat = hovered ? 64 : 46

        return ZStack {
            Capsule(style: .continuous)
                .fill(Color.clear)
                .frame(
                    width: isVertical ? thickness : length,
                    height: isVertical ? length : thickness
                )
                .orbGlass(theme: settings.appearanceTheme, in: Capsule(style: .continuous), interactive: false, fallbackCornerRadius: 5)

            // Single serene hardware-style hairline sheen inside the glass sliver (zero cluttered dots!)
            Capsule(style: .continuous)
                .fill(Color.primary.opacity(hovered ? 0.34 : 0.18))
                .frame(
                    width: isVertical ? 1.8 : (hovered ? 24 : 16),
                    height: isVertical ? (hovered ? 24 : 16) : 1.8
                )
        }
        .animation(.spring(response: 0.24, dampingFraction: 0.78), value: hovered)
    }

    private func floatingOrbBody(hovered: Bool) -> some View {
        let size: CGFloat = hovered ? 40 : 32

        return ZStack {
            Circle()
                .fill(Color.clear)
                .frame(width: size, height: size)
                .orbGlass(theme: settings.appearanceTheme, in: Circle(), interactive: false, fallbackCornerRadius: size / 2)

            Circle()
                .strokeBorder(Color.primary.opacity(hovered ? 0.24 : 0.12), lineWidth: 0.85)
                .frame(width: size * 0.54, height: size * 0.54)

            Circle()
                .fill(Color.primary.opacity(hovered ? 0.65 : 0.42))
                .frame(width: hovered ? 8 : 6, height: hovered ? 8 : 6)
        }
        .animation(.spring(response: 0.24, dampingFraction: 0.78), value: hovered)
    }
}

// MARK: - Compact Pill Launcher View (Zero Skew, Drag Grip Inside Expanded State, Crisp Liquid Glass)

private struct PillScrollOffsetKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

struct CompactPillLauncherView: View {
    @ObservedObject var controller: OrbPanelController
    @ObservedObject var settings: OrbDockSettings
    @ObservedObject var appManager: AppManager

    @State private var pillScrollOffset: CGFloat = 0

    var body: some View {
        let vertical = controller.isVerticalPill
        let shadow = PillMetrics.shadowInset

        OrbGlassGroup {
            if vertical {
                verticalLayout
            } else {
                horizontalLayout
            }
        }
        .padding(shadow)
    }

    private var verticalLayout: some View {
        let pillHeight = controller.currentPillMainLength
        let isRightEdge = (controller.effectiveSnapEdge != .left)

        return HStack(alignment: .center, spacing: 12) {
            if isRightEdge {
                glidingVerticalTooltip(pillHeight: pillHeight, alignTrailing: true)
                glassCapsuleBody(vertical: true, mainLength: pillHeight)
            } else {
                glassCapsuleBody(vertical: true, mainLength: pillHeight)
                glidingVerticalTooltip(pillHeight: pillHeight, alignTrailing: false)
            }
        }
        .frame(height: pillHeight)
    }

    private func glidingVerticalTooltip(pillHeight: CGFloat, alignTrailing: Bool) -> some View {
        let pinnedCount = appManager.pinnedItems.count
        let transientCount = appManager.visibleRunningOnlyItems.count
        let tooltipHeight: CGFloat = 32

        return ZStack(alignment: alignTrailing ? .topTrailing : .topLeading) {
            Color.clear
                .frame(width: PillMetrics.tooltipCrossAllowance, height: pillHeight)

            if let target = controller.hoverTarget {
                let rawCenterY = PillMetrics.targetOffsetFromStart(
                    target: target,
                    pinnedCount: pinnedCount,
                    transientCount: transientCount,
                    showDragHandle: controller.showPillDragHandle
                ) - (controller.pillNeedsScroll ? pillScrollOffset : 0)
                let clampedTopY = min(max(rawCenterY - tooltipHeight / 2, 4), max(4, pillHeight - tooltipHeight - 4))

                floatingTooltipPill(for: target)
                    .offset(y: clampedTopY)
                    .transition(.opacity.combined(with: .scale(scale: 0.94, anchor: alignTrailing ? .trailing : .leading)))
                    .animation(.spring(response: 0.22, dampingFraction: 0.84), value: clampedTopY)
            }
        }
        .frame(width: PillMetrics.tooltipCrossAllowance, height: pillHeight)
    }

    private var horizontalLayout: some View {
        let pillWidth = controller.currentPillMainLength
        let pinnedCount = appManager.pinnedItems.count
        let transientCount = appManager.visibleRunningOnlyItems.count

        return VStack(alignment: .center, spacing: 10) {
            ZStack(alignment: .bottomLeading) {
                Color.clear
                    .frame(width: pillWidth, height: 36)

                if let target = controller.hoverTarget {
                    let centerX = PillMetrics.targetOffsetFromStart(
                        target: target,
                        pinnedCount: pinnedCount,
                        transientCount: transientCount,
                        showDragHandle: controller.showPillDragHandle
                    ) - (controller.pillNeedsScroll ? pillScrollOffset : 0)
                    floatingTooltipPill(for: target)
                        .fixedSize()
                        .position(x: min(max(centerX, 82), max(82, pillWidth - 82)), y: 18)
                        .transition(.opacity.combined(with: .scale(scale: 0.94, anchor: .bottom)))
                        .animation(.spring(response: 0.22, dampingFraction: 0.84), value: centerX)
                }
            }
            .frame(width: pillWidth, height: 36)

            glassCapsuleBody(vertical: false, mainLength: pillWidth)
        }
    }

    @ViewBuilder
    private func floatingTooltipPill(for target: HoverTarget) -> some View {
        HStack(spacing: 6) {
            switch target {
            case .dragHandle:
                Image(systemName: "hand.draw")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundColor(.secondary)

                Text("按住拖动调整位置")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.primary)
                    .lineLimit(1)

            case .app(let item, _):
                Circle()
                    .fill(statusDotColor(for: item))
                    .frame(width: 6, height: 6)

                Text(item.name)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(.primary)
                    .lineLimit(1)

                Text(statusBadgeText(for: item))
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(statusBadgeColor(for: item))

            case .backgroundMonitor:
                let bgTotal = appManager.totalRunningBackgroundCount
                let overflowTotal = appManager.overflowRunningOnlyItems.count
                Circle()
                    .fill(bgTotal > 0 ? OrbAccents.liveEmerald : Color.secondary)
                    .frame(width: 6, height: 6)

                Text(overflowTotal > 0 ? "更多运行与后台" : "后台进程监控")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(.primary)
                    .lineLimit(1)

                Text("\(bgTotal + overflowTotal) 个活跃")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(.secondary)

            case .preferences:
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundColor(.secondary)

                Text("OrbDock 偏好设置")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(.primary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 32)
        .orbGlass(theme: settings.appearanceTheme, in: Capsule(style: .continuous), fallbackCornerRadius: 16)
    }

    private func glassCapsuleBody(vertical: Bool, mainLength: CGFloat) -> some View {
        let pinned = appManager.pinnedItems
        let visibleTransient = appManager.visibleRunningOnlyItems
        let hasSplit = !pinned.isEmpty && !visibleTransient.isEmpty

        let contentStack = Group {
            if vertical {
                VStack(spacing: 0) {
                    if controller.showPillDragHandle {
                        pillDragHandle(vertical: true)
                    }
                    appItemsStack(pinned: pinned, transient: visibleTransient, hasSplit: hasSplit, vertical: true)
                    capsuleDivider(vertical: true)
                    utilityControlsStack(vertical: true)
                }
                .padding(.vertical, PillMetrics.capsulePadding)
            } else {
                HStack(spacing: 0) {
                    if controller.showPillDragHandle {
                        pillDragHandle(vertical: false)
                    }
                    appItemsStack(pinned: pinned, transient: visibleTransient, hasSplit: hasSplit, vertical: false)
                    capsuleDivider(vertical: false)
                    utilityControlsStack(vertical: false)
                }
                .padding(.horizontal, PillMetrics.capsulePadding)
            }
        }

        return Group {
            if controller.pillNeedsScroll {
                ScrollView(vertical ? .vertical : .horizontal, showsIndicators: false) {
                    contentStack
                        .background(
                            GeometryReader { proxy in
                                let origin = proxy.frame(in: .named("orbPillScroll"))
                                Color.clear.preference(
                                    key: PillScrollOffsetKey.self,
                                    value: vertical ? -origin.minY : -origin.minX
                                )
                            }
                        )
                }
                .coordinateSpace(name: "orbPillScroll")
                .onPreferenceChange(PillScrollOffsetKey.self) { offset in
                    pillScrollOffset = max(0, offset)
                }
            } else {
                contentStack
                    .onAppear { pillScrollOffset = 0 }
            }
        }
        .frame(
            width: vertical ? PillMetrics.capsuleBreadth : mainLength,
            height: vertical ? mainLength : PillMetrics.capsuleBreadth
        )
        .orbGlass(
            theme: settings.appearanceTheme,
            in: Capsule(style: .continuous),
            fallbackCornerRadius: PillMetrics.capsuleBreadth / 2
        )
    }

    private func pillDragHandle(vertical: Bool) -> some View {
        let hovered = controller.hoverTarget == .dragHandle

        return ZStack {
            Capsule(style: .continuous)
                .fill(Color.primary.opacity(hovered ? 0.42 : 0.18))
                .frame(
                    width: vertical ? (hovered ? 22 : 16) : 3.5,
                    height: vertical ? 3.5 : (hovered ? 22 : 16)
                )
        }
        .frame(
            width: vertical ? PillMetrics.capsuleBreadth : PillMetrics.dragHandleSlot,
            height: vertical ? PillMetrics.dragHandleSlot : PillMetrics.capsuleBreadth
        )
        .contentShape(Rectangle())
        .overlay(
            DragHandleOverlay(
                onHoverChanged: { inside in
                    if inside {
                        controller.setHoverTarget(.dragHandle)
                    } else if controller.hoverTarget == .dragHandle {
                        controller.setHoverTarget(nil)
                    }
                },
                onStartDragSession: {
                    controller.runExpandedDragSession()
                }
            )
        )
        .animation(.spring(response: 0.18, dampingFraction: 0.80), value: hovered)
    }

    @ViewBuilder
    private func appItemsStack(
        pinned: [DockItem],
        transient: [DockItem],
        hasSplit: Bool,
        vertical: Bool
    ) -> some View {
        if vertical {
            VStack(spacing: PillMetrics.itemSpacing) {
                ForEach(Array(pinned.enumerated()), id: \.element.id) { idx, item in
                    pillAppTile(item: item, flatIndex: idx, vertical: true)
                }
            }

            if hasSplit {
                capsuleDivider(vertical: true)
            }

            if !transient.isEmpty {
                VStack(spacing: PillMetrics.itemSpacing) {
                    ForEach(Array(transient.enumerated()), id: \.element.id) { idx, item in
                        pillAppTile(item: item, flatIndex: pinned.count + idx, vertical: true)
                    }
                }
            }
        } else {
            HStack(spacing: PillMetrics.itemSpacing) {
                ForEach(Array(pinned.enumerated()), id: \.element.id) { idx, item in
                    pillAppTile(item: item, flatIndex: idx, vertical: false)
                }
            }

            if hasSplit {
                capsuleDivider(vertical: false)
            }

            if !transient.isEmpty {
                HStack(spacing: PillMetrics.itemSpacing) {
                    ForEach(Array(transient.enumerated()), id: \.element.id) { idx, item in
                        pillAppTile(item: item, flatIndex: pinned.count + idx, vertical: false)
                    }
                }
            }
        }
    }

    private func capsuleDivider(vertical: Bool) -> some View {
        Capsule()
            .fill(Color.primary.opacity(0.12))
            .frame(width: vertical ? 22 : 1, height: vertical ? 1 : 22)
            .frame(
                width: vertical ? PillMetrics.capsuleBreadth : PillMetrics.dividerSlot,
                height: vertical ? PillMetrics.dividerSlot : PillMetrics.capsuleBreadth
            )
    }

    private func waveScale(for flatIndex: Int) -> CGFloat {
        guard let hoveredIdx = controller.hoveredItemIndex else { return 1.0 }
        let dist = abs(flatIndex - hoveredIdx)
        if dist == 0 { return 1.13 }
        if dist == 1 { return 1.04 }
        return 1.0
    }

    /// 100% Centered Icon Scaling (ZERO asymmetric skew/offset!)
    private func pillAppTile(item: DockItem, flatIndex: Int, vertical: Bool) -> some View {
        let isHovered = controller.hoveredItem?.id == item.id
        let scale = waveScale(for: flatIndex)
        let shouldDim = settings.dimUnlaunchedApps && !item.isRunning && !isHovered
        let iconSize: CGFloat = 40
        let indicatorAlignment: Alignment = vertical
            ? (controller.effectiveSnapEdge == .left ? .leading : .trailing)
            : .bottom

        return ZStack {
            if isHovered || item.isActive {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(isHovered ? Color.primary.opacity(0.08) : OrbAccents.activeCyan.opacity(0.12))
                    .frame(width: iconSize + 6, height: iconSize + 6)
            }

            Image(nsImage: item.icon)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: iconSize, height: iconSize)
                .saturation(shouldDim ? 0.18 : 1.0)
                .opacity(isHovered ? 1.0 : (shouldDim ? 0.50 : (item.isHidden ? 0.68 : 1.0)))
                .scaleEffect(scale, anchor: .center)

            RunningIndicatorDot(item: item, isVerticalEdge: vertical)
                .padding(vertical ? (controller.effectiveSnapEdge == .left ? .leading : .trailing) : .bottom, 4.5)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: indicatorAlignment)
        }
        .frame(
            width: vertical ? PillMetrics.capsuleBreadth : PillMetrics.itemMainExtent,
            height: vertical ? PillMetrics.itemMainExtent : PillMetrics.capsuleBreadth
        )
        .contentShape(Rectangle())
        .overlay(
            ItemInteractionOverlay(
                onHoverChanged: { inside in
                    if inside {
                        controller.setHoverTarget(.app(item, index: flatIndex))
                    } else if controller.hoveredItem?.id == item.id {
                        controller.setHoverTarget(nil)
                    }
                },
                onLeftClick: { event, _ in controller.handleAppLeftClick(item, event: event) },
                onRightClick: { event, view in
                    controller.showAppContextMenu(for: item, event: event, in: view)
                }
            )
        )
        .animation(.spring(response: 0.18, dampingFraction: 0.80), value: scale)
    }

    @ViewBuilder
    private func utilityControlsStack(vertical: Bool) -> some View {
        let bgCount = appManager.totalRunningBackgroundCount
        let overflowCount = appManager.overflowRunningOnlyItems.count
        let badgeCount = bgCount + overflowCount
        let isBgHovered = controller.hoverTarget == .backgroundMonitor
        let isPrefsHovered = controller.hoverTarget == .preferences

        let bgButton = ZStack {
            if isBgHovered {
                Circle()
                    .fill(Color.primary.opacity(0.09))
                    .frame(width: 36, height: 36)
            }

            Image(systemName: "square.stack.3d.up.fill")
                .font(.system(size: 15, weight: .medium))
                .foregroundColor(isBgHovered ? .primary : Color.primary.opacity(0.62))
                .scaleEffect(isBgHovered ? 1.07 : 1.0, anchor: .center)

            if badgeCount > 0 {
                Text("\(badgeCount)")
                    .font(.system(size: 8.5, weight: .bold, design: .rounded))
                    .foregroundColor(.white)
                    .padding(.horizontal, 4)
                    .frame(minWidth: 14, minHeight: 14)
                    .background(Capsule().fill(OrbAccents.liveEmerald))
                    .offset(x: 11, y: -9)
            }
        }
        .frame(
            width: vertical ? PillMetrics.capsuleBreadth : PillMetrics.bgButtonExtent,
            height: vertical ? PillMetrics.bgButtonExtent : PillMetrics.capsuleBreadth
        )
        .contentShape(Rectangle())
        .overlay(
            ItemInteractionOverlay(
                onHoverChanged: { inside in
                    if inside {
                        controller.setHoverTarget(.backgroundMonitor)
                    } else if controller.hoverTarget == .backgroundMonitor {
                        controller.setHoverTarget(nil)
                    }
                },
                onLeftClick: { event, view in
                    controller.showOverflowAndBackgroundMenu(event: event, in: view)
                },
                onRightClick: { event, view in
                    controller.showOverflowAndBackgroundMenu(event: event, in: view)
                }
            )
        )
        .animation(.spring(response: 0.18, dampingFraction: 0.80), value: isBgHovered)

        let prefsButton = ZStack {
            if isPrefsHovered {
                Circle()
                    .fill(Color.primary.opacity(0.09))
                    .frame(width: 32, height: 32)
            }

            Image(systemName: "slider.horizontal.3")
                .font(.system(size: 13.5, weight: .medium))
                .foregroundColor(isPrefsHovered ? .primary : Color.primary.opacity(0.54))
                .scaleEffect(isPrefsHovered ? 1.07 : 1.0, anchor: .center)
        }
        .frame(
            width: vertical ? PillMetrics.capsuleBreadth : PillMetrics.prefsButtonExtent,
            height: vertical ? PillMetrics.prefsButtonExtent : PillMetrics.capsuleBreadth
        )
        .contentShape(Rectangle())
        .overlay(
            ItemInteractionOverlay(
                onHoverChanged: { inside in
                    if inside {
                        controller.setHoverTarget(.preferences)
                    } else if controller.hoverTarget == .preferences {
                        controller.setHoverTarget(nil)
                    }
                },
                onLeftClick: { _, _ in controller.openPreferences() },
                onRightClick: { _, _ in controller.openPreferences() }
            )
        )
        .animation(.spring(response: 0.18, dampingFraction: 0.80), value: isPrefsHovered)

        if vertical {
            VStack(spacing: PillMetrics.controlsSpacing) {
                bgButton
                prefsButton
            }
        } else {
            HStack(spacing: PillMetrics.controlsSpacing) {
                bgButton
                prefsButton
            }
        }
    }

    private func statusDotColor(for item: DockItem) -> Color {
        if item.isActive { return OrbAccents.activeCyan }
        if item.isBackgroundOnly { return OrbAccents.liveEmerald }
        if item.isRunning { return item.isPinned ? Color.primary.opacity(0.75) : OrbAccents.transientAmber }
        return Color.secondary.opacity(0.45)
    }

    private func statusBadgeText(for item: DockItem) -> String {
        if item.isActive { return "当前使用" }
        if item.isRunning {
            if item.isBackgroundOnly { return "后台运行中" }
            return item.isPinned ? "运行中" : "临时运行"
        }
        return "未启动"
    }

    private func statusBadgeColor(for item: DockItem) -> Color {
        if item.isActive { return OrbAccents.activeCyan }
        if item.isRunning {
            if item.isBackgroundOnly { return OrbAccents.liveEmerald }
            return item.isPinned ? .secondary : OrbAccents.transientAmber
        }
        return .secondary.opacity(0.7)
    }
}

// MARK: - Hollow Radial Orbital Ring Metrics

struct RadialLayoutMetrics {
    let iconSize: CGFloat
    let podSize: CGFloat
    let ringRadius: CGFloat
    let innerHollowRadius: CGFloat
    let outerRadius: CGFloat
    let totalDiameter: CGFloat
    let angles: [Double]
    let dividerAngle: Double?

    static func compute(pinnedCount: Int, runningOnlyCount: Int) -> RadialLayoutMetrics {
        let total = max(pinnedCount + runningOnlyCount, 1)
        let hasSplit = pinnedCount > 0 && runningOnlyCount > 0

        let iconSize: CGFloat
        let podSize: CGFloat
        if total <= 8 {
            iconSize = 36
            podSize = 58
        } else if total <= 12 {
            iconSize = 34
            podSize = 54
        } else {
            iconSize = 30
            podSize = 48
        }

        let extraSlots: Double = hasSplit ? 0.55 : 0.0
        let effectiveSlots = Double(total) + extraSlots
        // Generous spacing so every pod is crisp and independent with an airy open hollow core
        let minCircumference = CGFloat(effectiveSlots) * (podSize + 14)
        let computedRadius = minCircumference / (2 * .pi)
        let ringRadius = min(max(computedRadius, 98), 150)

        let innerHollowRadius: CGFloat = max(48, ringRadius - podSize / 2 - 9)
        let outerRadius: CGFloat = ringRadius + podSize / 2 + 12
        let totalDiameter = outerRadius * 2

        let step = (2 * Double.pi) / effectiveSlots
        var angles: [Double] = []
        var dividerAngle: Double? = nil

        for i in 0..<total {
            if hasSplit && i >= pinnedCount {
                let shiftedIndex = Double(i) + extraSlots
                angles.append(-Double.pi / 2 + shiftedIndex * step)
            } else {
                angles.append(-Double.pi / 2 + Double(i) * step)
            }
        }

        if hasSplit {
            let lastPinnedAngle = -Double.pi / 2 + Double(pinnedCount - 1) * step
            let firstRunningAngle = -Double.pi / 2 + (Double(pinnedCount) + extraSlots) * step
            dividerAngle = (lastPinnedAngle + firstRunningAngle) / 2.0
        }

        return RadialLayoutMetrics(
            iconSize: iconSize,
            podSize: podSize,
            ringRadius: ringRadius,
            innerHollowRadius: innerHollowRadius,
            outerRadius: outerRadius,
            totalDiameter: totalDiameter,
            angles: angles,
            dividerAngle: dividerAngle
        )
    }
}

// MARK: - Hollow Radial Orbital Ring View (Crisp Independent Glass Pods, Zero Skew, Zero Blobby Merging!)

struct RadialLauncherView: View {
    @ObservedObject var controller: OrbPanelController
    @ObservedObject var settings: OrbDockSettings
    @ObservedObject var appManager: AppManager

    @State private var bloomed = false

    var body: some View {
        let visibleTransient = appManager.visibleRunningOnlyItems
        let items = appManager.pinnedItems + visibleTransient
        let metrics = RadialLayoutMetrics.compute(
            pinnedCount: appManager.pinnedItems.count,
            runningOnlyCount: visibleTransient.count
        )
        let center = metrics.outerRadius

        ZStack {
            // 1) Pure Architectural Hollow Ring Tracks (100% open transparent center)
            Group {
                Circle()
                    .stroke(Color.primary.opacity(0.09), lineWidth: 1.0)
                    .frame(width: metrics.ringRadius * 2, height: metrics.ringRadius * 2)

                Circle()
                    .stroke(Color.primary.opacity(0.07), lineWidth: 0.8)
                    .frame(width: metrics.innerHollowRadius * 2, height: metrics.innerHollowRadius * 2)

                if let hoveredIdx = controller.hoveredItemIndex, hoveredIdx < metrics.angles.count {
                    let targetAngle = metrics.angles[hoveredIdx]
                    RadialArcSegment(centerAngle: targetAngle, halfSpan: 0.28)
                        .stroke(
                            OrbAccents.activeCyan.opacity(0.90),
                            style: StrokeStyle(lineWidth: 2.2, lineCap: .round)
                        )
                        .frame(width: metrics.innerHollowRadius * 2, height: metrics.innerHollowRadius * 2)
                        .animation(.spring(response: 0.22, dampingFraction: 0.82), value: hoveredIdx)
                }

                if let divAngle = metrics.dividerAngle {
                    Path { path in
                        let r1 = metrics.innerHollowRadius + 2
                        let r2 = metrics.ringRadius + metrics.podSize * 0.40
                        path.move(to: CGPoint(
                            x: center + cos(divAngle) * r1,
                            y: center + sin(divAngle) * r1
                        ))
                        path.addLine(to: CGPoint(
                            x: center + cos(divAngle) * r2,
                            y: center + sin(divAngle) * r2
                        ))
                    }
                    .stroke(
                        Color.primary.opacity(0.18),
                        style: StrokeStyle(lineWidth: 1, lineCap: .round, dash: [3, 3])
                    )
                    .frame(width: metrics.totalDiameter, height: metrics.totalDiameter)
                }
            }
            .opacity(bloomed ? 1.0 : 0.0)
            .scaleEffect(bloomed ? 1.0 : 0.80)
            .animation(.spring(response: 0.25, dampingFraction: 0.84), value: bloomed)

            // 2) Independent, Crystal-Sharp Circular Liquid Glass Satellites (`spacing: 0` = ZERO blobby merging!)
            OrbGlassGroup {
                ZStack {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        let angle = index < metrics.angles.count ? metrics.angles[index] : 0
                        let isHovered = controller.hoveredItem?.id == item.id
                        let activeRadius = bloomed ? metrics.ringRadius : (metrics.ringRadius * 0.45)
                        let posX = cos(angle) * activeRadius
                        let posY = sin(angle) * activeRadius

                        RadialGlassPod(
                            item: item,
                            iconSize: metrics.iconSize,
                            podSize: metrics.podSize,
                            isHovered: isHovered,
                            dimUnlaunched: settings.dimUnlaunchedApps,
                            theme: settings.appearanceTheme,
                            onHoverChanged: { inside in
                                if inside {
                                    controller.setHoverTarget(.app(item, index: index))
                                } else if controller.hoveredItem?.id == item.id {
                                    controller.setHoverTarget(nil)
                                }
                            },
                            onLeftClick: { event, _ in controller.handleAppLeftClick(item, event: event) },
                            onRightClick: { event, view in
                                controller.showAppContextMenu(for: item, event: event, in: view)
                            }
                        )
                        .scaleEffect(bloomed ? 1.0 : 0.65, anchor: .center)
                        .opacity(bloomed ? 1.0 : 0.0)
                        .offset(x: posX, y: posY)
                        .animation(
                            .spring(response: 0.24, dampingFraction: 0.82)
                                .delay(bloomed ? Double(index) * 0.011 : 0),
                            value: bloomed
                        )
                    }

                    // 3) Independent Compact Center Pill inside the Open Hollow Aperture
                    hollowCenterOverlay(hollowRadius: metrics.innerHollowRadius)
                }
                .frame(width: metrics.totalDiameter, height: metrics.totalDiameter)
            }
        }
        .frame(width: metrics.totalDiameter, height: metrics.totalDiameter)
        .padding(PillMetrics.shadowInset)
        .onAppear {
            bloomed = true
        }
        .onDisappear {
            bloomed = false
        }
    }

    @ViewBuilder
    private func hollowCenterOverlay(hollowRadius: CGFloat) -> some View {
        let bgTotal = appManager.totalRunningBackgroundCount
        let extraCount = appManager.overflowRunningOnlyItems.count + bgTotal
        let canDrag = !controller.isTemporarySummon && settings.restingMode != .hotkeyOnly

        if let hovered = controller.hoveredItem {
            VStack(spacing: 2.5) {
                Text(hovered.name)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(.primary)
                    .lineLimit(1)
                    .frame(maxWidth: max(76, hollowRadius * 1.45))

                HStack(spacing: 4) {
                    Circle()
                        .fill(statusDotColor(for: hovered))
                        .frame(width: 5, height: 5)

                    Text(statusLabel(for: hovered))
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundColor(.secondary)
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .orbGlass(theme: settings.appearanceTheme, in: Capsule(style: .continuous), fallbackCornerRadius: 16)
            .transition(.scale(scale: 0.90).combined(with: .opacity))
        } else {
            HStack(spacing: 5) {
                // Drag handle when floating (so you can relocate easily even while expanded!)
                if canDrag {
                    Image(systemName: "hand.draw")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(Color.primary.opacity(0.48))
                        .frame(width: 22, height: 24)
                        .contentShape(Circle())
                        .overlay(
                            DragHandleOverlay(
                                onHoverChanged: { _ in },
                                onStartDragSession: {
                                    controller.runExpandedDragSession()
                                }
                            )
                        )
                        .help("按住拖动调整停靠位置")

                    Capsule()
                        .fill(Color.primary.opacity(0.14))
                        .frame(width: 1, height: 11)
                }

                // Background stack button
                ZStack {
                    Image(systemName: "square.stack.3d.up.fill")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(Color.primary.opacity(0.66))

                    if extraCount > 0 {
                        Text("\(extraCount)")
                            .font(.system(size: 7.5, weight: .bold, design: .rounded))
                            .foregroundColor(.white)
                            .padding(.horizontal, 3)
                            .frame(minWidth: 12, minHeight: 12)
                            .background(Capsule().fill(OrbAccents.liveEmerald))
                            .offset(x: 9, y: -7)
                    }
                }
                .frame(width: 24, height: 24)
                .contentShape(Circle())
                .overlay(
                    ItemInteractionOverlay(
                        onHoverChanged: { _ in },
                        onLeftClick: { event, view in
                            controller.showOverflowAndBackgroundMenu(event: event, in: view)
                        },
                        onRightClick: { event, view in
                            controller.showOverflowAndBackgroundMenu(event: event, in: view)
                        }
                    )
                )
                .help("后台与更多运行中应用")

                Capsule()
                    .fill(Color.primary.opacity(0.14))
                    .frame(width: 1, height: 11)

                // Preferences button
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(Color.primary.opacity(0.56))
                    .frame(width: 22, height: 24)
                    .contentShape(Circle())
                    .overlay(
                        ItemInteractionOverlay(
                            onHoverChanged: { _ in },
                            onLeftClick: { _, _ in controller.openPreferences() },
                            onRightClick: { _, _ in controller.openPreferences() }
                        )
                    )
                    .help("OrbDock 偏好设置")
            }
            .padding(.horizontal, 8)
            .frame(height: 30)
            .orbGlass(theme: settings.appearanceTheme, in: Capsule(style: .continuous), fallbackCornerRadius: 15)
            .transition(.opacity)
        }
    }

    private func statusDotColor(for item: DockItem) -> Color {
        if item.isActive { return OrbAccents.activeCyan }
        if item.isBackgroundOnly { return OrbAccents.liveEmerald }
        if item.isRunning { return item.isPinned ? Color.primary.opacity(0.75) : OrbAccents.transientAmber }
        return Color.secondary.opacity(0.45)
    }

    private func statusLabel(for item: DockItem) -> String {
        if item.isActive { return "当前使用" }
        if item.isRunning {
            if item.isBackgroundOnly { return "后台运行中" }
            return item.isPinned ? "运行中" : "临时运行"
        }
        return "未启动"
    }
}

/// Geometrically true circular Liquid Glass pod:
/// - `interactive: false` prevents Apple's hover tilt/shear distortion on small circular app icons.
/// - Icon scales strictly from `.center` inside a rock-solid circular glass container — ZERO skew!
struct RadialGlassPod: View {
    let item: DockItem
    let iconSize: CGFloat
    let podSize: CGFloat
    let isHovered: Bool
    let dimUnlaunched: Bool
    let theme: AppearanceTheme
    let onHoverChanged: (Bool) -> Void
    let onLeftClick: (NSEvent, NSView) -> Void
    let onRightClick: (NSEvent, NSView) -> Void

    var body: some View {
        let shouldDim = dimUnlaunched && !item.isRunning && !isHovered

        ZStack {
            // Clean crisp focus rim on hover or active app
            if isHovered || item.isActive {
                Circle()
                    .strokeBorder(
                        isHovered ? Color.primary.opacity(0.24) : OrbAccents.activeCyan.opacity(0.55),
                        lineWidth: isHovered ? 1.2 : 1.4
                    )
                    .padding(1)
            }

            // Dead-center icon scaling symmetrically from center (ZERO skew!)
            Image(nsImage: item.icon)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: iconSize, height: iconSize)
                .saturation(shouldDim ? 0.18 : 1.0)
                .opacity(isHovered ? 1.0 : (shouldDim ? 0.50 : (item.isHidden ? 0.68 : 1.0)))
                .scaleEffect(isHovered ? 1.13 : 1.0, anchor: .center)

            // Crisp running indicator cleanly tucked at bottom rim
            RunningIndicatorDot(item: item, isVerticalEdge: false)
                .padding(.bottom, 4.5)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        }
        .frame(width: podSize, height: podSize)
        .orbGlass(theme: theme, in: Circle(), interactive: false, fallbackCornerRadius: podSize / 2)
        .contentShape(Circle())
        .overlay(
            ItemInteractionOverlay(
                onHoverChanged: onHoverChanged,
                onLeftClick: onLeftClick,
                onRightClick: onRightClick
            )
        )
        .animation(.spring(response: 0.18, dampingFraction: 0.80), value: isHovered)
    }
}

// MARK: - Minimal Precision Running Indicator

struct RunningIndicatorDot: View {
    let item: DockItem
    var isVerticalEdge: Bool = false

    var body: some View {
        Group {
            if item.isActive {
                Capsule()
                    .fill(OrbAccents.activeCyan)
                    .frame(width: isVerticalEdge ? 3.2 : 10, height: isVerticalEdge ? 10 : 3.2)
            } else if item.isRunning && item.isBackgroundOnly {
                LivingEmeraldDot(size: 4.8)
            } else if item.isRunning {
                Circle()
                    .fill(
                        item.isHidden
                            ? Color.primary.opacity(0.25)
                            : (item.isPinned ? Color.primary.opacity(0.65) : OrbAccents.transientAmber)
                    )
                    .frame(width: 4.2, height: 4.2)
            } else {
                Color.clear
                    .frame(width: 4.2, height: 4.2)
            }
        }
    }
}
