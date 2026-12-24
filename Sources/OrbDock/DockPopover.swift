import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Popover Panel

final class PopoverPresentation: ObservableObject {
    @Published var isPresented = false
    @Published var contentSize: CGSize

    init(contentSize: CGSize) {
        self.contentSize = contentSize
    }
}

/// Where a stack's panel sits: a fixed gap from the Dock, centred on its tile, kept on screen.
enum DockPopoverPlacement {
    static let gap: CGFloat = 12
    /// How close the glass may come to the edges of the usable screen area.
    static let screenInset: CGFloat = 8

    /// The panel window's frame, which is `margin` larger than the glass on every side.
    static func windowFrame(size: CGSize, anchor: CGRect, edge: DockEdge, visible: CGRect, margin: CGFloat) -> CGRect {
        let total = CGSize(width: size.width + margin * 2, height: size.height + margin * 2)
        var origin: CGPoint
        switch edge {
        case .bottom:
            origin = CGPoint(x: anchor.midX - total.width / 2, y: anchor.maxY + gap - margin)
        case .left:
            origin = CGPoint(x: anchor.maxX + gap - margin, y: anchor.midY - total.height / 2)
        case .right:
            origin = CGPoint(x: anchor.minX - gap - size.width - margin, y: anchor.midY - total.height / 2)
        }
        origin.x = min(max(origin.x, visible.minX - margin + screenInset), visible.maxX - total.width + margin - screenInset)
        origin.y = min(max(origin.y, visible.minY - margin + screenInset), visible.maxY - total.height + margin - screenInset)
        return CGRect(origin: origin, size: total)
    }

    /// The side of the panel that faces the Dock.
    static func dockSide(_ edge: DockEdge) -> Alignment {
        switch edge {
        case .bottom: return .bottom
        case .left: return .leading
        case .right: return .trailing
        }
    }
}

/// A panel window's content view: holds the panel at a size larger than it will ever need, against
/// the Dock's side. The window is then only a frame around part of it: resizing the window moves
/// nothing on screen, and the panel is free to animate.
final class DockPopoverSheet: NSView {
    private let content: NSView
    private let edge: DockEdge

    init(content: NSView, contentSize: CGSize, edge: DockEdge) {
        self.content = content
        self.edge = edge
        super.init(frame: .zero)
        content.setFrameSize(contentSize)
        addSubview(content)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        let room = CGSize(width: newSize.width - content.frame.width, height: newSize.height - content.frame.height)
        switch edge {
        case .bottom: content.setFrameOrigin(CGPoint(x: room.width / 2, y: 0))
        case .left: content.setFrameOrigin(CGPoint(x: 0, y: room.height / 2))
        case .right: content.setFrameOrigin(CGPoint(x: room.width, y: room.height / 2))
        }
    }

    // Placed by hand above: AppKit's own resizing can't handle content larger than its window.
    override func resizeSubviews(withOldSize oldSize: NSSize) {}
}

/// A glass panel that grows out of a Dock tile (Downloads stack and future stacks).
final class DockPopoverController {
    /// Clear space around the glass for its shadow, which the system deepens over text; any less
    /// and the shadow ends in a straight line.
    static let shadowMargin: CGFloat = 56

    var onClose: (() -> Void)?
    var level: NSWindow.Level = .orbDockPopover {
        didSet { open?.panel.level = level }
    }

    /// The panel that is up. One being closed is no longer it: it fades out on its own, even while
    /// the next one is already growing.
    private struct Open {
        let panel: DockPanel
        let presentation: PopoverPresentation
        /// Where the panel hangs, so it can be placed again when its content changes size.
        let anchor: CGRect
        let edge: DockEdge
        let visible: CGRect
    }

    private var open: Open?
    private var closeInWork: DispatchWorkItem?

    var isShown: Bool { open != nil }

    func contains(_ screenPoint: CGPoint) -> Bool {
        guard let panel = open?.panel else { return false }
        return panel.frame.insetBy(dx: Self.shadowMargin - 4, dy: Self.shadowMargin - 4).contains(screenPoint)
    }

    func show<Content: View>(content: Content, size: CGSize, anchor: CGRect, edge: DockEdge, screen: NSScreen) {
        fadeOut()

        let frame = windowFrame(for: size, anchor: anchor, edge: edge, visible: screen.visibleFrame)
        let panel = DockPanel(frame: frame, level: level)
        let presentation = PopoverPresentation(contentSize: size)
        let root = PopoverContainer(presentation: presentation, edge: edge) { content }

        let hosting = FirstMouseHostingView(rootView: root)
        hosting.sizingOptions = []
        hosting.safeAreaRegions = []
        panel.contentView = DockPopoverSheet(content: hosting, contentSize: screen.frame.size, edge: edge)
        panel.setFrame(frame, display: true)
        panel.orderFrontRegardless()
        open = Open(panel: panel, presentation: presentation, anchor: anchor, edge: edge, visible: screen.visibleFrame)

        DispatchQueue.main.async { [weak self] in
            guard self?.open?.panel === panel else { return }
            withAnimation(DockMotion.settle) {
                presentation.isPresented = true
            }
        }
    }

    /// Refits the open panel to its content (a file was deleted, an app quit).
    ///
    /// The glass grows and shrinks inside the window (see `DockPopoverSheet`). So the window
    /// makes room ahead of the glass, and only closes in once the glass is done shrinking.
    func resize(to size: CGSize) {
        guard let open else { return }
        let frame = windowFrame(for: size, anchor: open.anchor, edge: open.edge, visible: open.visible)
        closeInWork?.cancel()
        guard size != open.presentation.contentSize else { return }
        open.panel.setFrame(frame.union(open.panel.frame), display: true)
        open.presentation.contentSize = size
        let work = DispatchWorkItem { open.panel.setFrame(frame, display: true) }
        closeInWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    private func windowFrame(for size: CGSize, anchor: CGRect, edge: DockEdge, visible: CGRect) -> CGRect {
        DockPopoverPlacement.windowFrame(size: size, anchor: anchor, edge: edge, visible: visible, margin: Self.shadowMargin)
    }

    func close() {
        guard isShown else { return }
        fadeOut()
        onClose?()
    }

    private func fadeOut() {
        guard let closing = open else { return }
        open = nil
        withAnimation(.easeIn(duration: 0.14)) {
            closing.presentation.isPresented = false
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) {
            closing.panel.orderOut(nil)
        }
    }
}

private struct PopoverContainer<Content: View>: View {
    @ObservedObject var presentation: PopoverPresentation
    let edge: DockEdge
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .scaleEffect(presentation.isPresented ? 1 : 0.9, anchor: edge.anchor)
            .opacity(presentation.isPresented ? 1 : 0)
            .blur(radius: presentation.isPresented ? 0 : 6)
            .padding(DockPopoverController.shadowMargin)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: DockPopoverPlacement.dockSide(edge))
            .animation(DockMotion.settle, value: presentation.contentSize)
    }
}

// MARK: - Shared Grid

/// A grid of stack items with one highlight that glides to the hovered cell.
///
/// Hover is tracked once for the whole grid (not per cell), so moving across items only moves a
/// single shape — no per-cell state, no re-rendering every icon — which keeps it locked to the
/// pointer even on top of Liquid Glass.
struct StackGrid<Item: Identifiable, Cell: View, Menu: View>: View {
    let items: [Item]
    let columns: Int
    let cellSize: CGSize
    let onActivate: (Item) -> Void
    let label: (Item) -> String
    @ViewBuilder let cell: (Item, Bool) -> Cell
    @ViewBuilder let menu: (Item) -> Menu

    @State private var hoveredID: Item.ID?

    static func contentSize(itemCount: Int, columns: Int, cellSize: CGSize) -> CGSize {
        let rows = max(1, Int(ceil(Double(max(itemCount, 1)) / Double(max(columns, 1)))))
        return CGSize(width: CGFloat(columns) * cellSize.width, height: CGFloat(rows) * cellSize.height)
    }

    var body: some View {
        let size = Self.contentSize(itemCount: items.count, columns: columns, cellSize: cellSize)
        ZStack(alignment: .topLeading) {
            if let hoveredID, let index = items.firstIndex(where: { $0.id == hoveredID }) {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.primary.opacity(0.09))
                    .frame(width: cellSize.width - 6, height: cellSize.height - 6)
                    .position(center(of: index))
                    .transition(.opacity)
            }
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                cell(item, item.id == hoveredID)
                    .frame(width: cellSize.width, height: cellSize.height)
                    .contentShape(Rectangle())
                    .onTapGesture { onActivate(item) }
                    .contextMenu { menu(item) }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(label(item))
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { onActivate(item) }
                    .position(center(of: index))
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        // When one goes, the others close the gap instead of turning up in new places.
        .animation(DockMotion.settle, value: items.map(\.id))
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            let newID: Item.ID?
            switch phase {
            case .active(let location):
                newID = index(at: location).map { items[$0].id }
            case .ended:
                newID = nil
            }
            guard newID != hoveredID else { return }
            let gliding = newID != nil && hoveredID != nil
            withAnimation(gliding ? DockMotion.track : .easeOut(duration: 0.12)) {
                hoveredID = newID
            }
        }
    }

    private func center(of index: Int) -> CGPoint {
        CGPoint(
            x: (CGFloat(index % columns) + 0.5) * cellSize.width,
            y: (CGFloat(index / columns) + 0.5) * cellSize.height
        )
    }

    private func index(at point: CGPoint) -> Int? {
        guard point.x >= 0, point.y >= 0 else { return nil }
        let column = Int(point.x / cellSize.width)
        let row = Int(point.y / cellSize.height)
        guard column < columns else { return nil }
        let index = row * columns + column
        return items.indices.contains(index) ? index : nil
    }
}

/// How many rows a stack panel shows before it scrolls. The fraction leaves a peek of the next
/// row so the panel reads as scrollable.
enum StackPanelRows {
    static let visible: CGFloat = 3.45

    static func count(items: Int, columns: Int) -> Int {
        max(1, Int(ceil(Double(max(items, 1)) / Double(max(columns, 1)))))
    }

    static func overflows(items: Int, columns: Int) -> Bool {
        CGFloat(count(items: items, columns: columns)) > visible
    }
}

/// Fades the bottom of a scrolling stack grid into the glass instead of cutting the peeking row
/// off with a hard edge. Scroll content needs `height` of bottom padding so its last row can
/// scroll clear of the fade.
private struct OverflowFade: ViewModifier {
    static let height: CGFloat = 24
    let isActive: Bool

    func body(content: Content) -> some View {
        if isActive {
            content.mask {
                VStack(spacing: 0) {
                    Rectangle()
                    LinearGradient(colors: [.black, .black.opacity(0)], startPoint: .top, endPoint: .bottom)
                        .frame(height: Self.height)
                }
            }
        } else {
            content
        }
    }
}

/// File names rarely contain spaces ("IMG_20231015_123456.JPG"), so a label that needs a second
/// line would break wherever the width runs out ("IMG_2865.PN" / "G"). A zero-width space after
/// each separator gives the line breaker a sensible place to break instead.
enum FileLabel {
    static func wrappable(_ name: String) -> String {
        let scalars = Array(name.unicodeScalars)
        // The extension stays attached to the name: "大题十八" / "年.md", never "年." / "md".
        let extensionDot = scalars.lastIndex(of: ".")
        var result = String.UnicodeScalarView()
        for (index, scalar) in scalars.enumerated() {
            result.append(scalar)
            let isSeparator = scalar == "_" || scalar == "-" || (scalar == "." && index != extensionDot)
            // Never break off a leading dot (".gitignore") or after the last character.
            if isSeparator, index > 0, index < scalars.count - 1 {
                result.append("\u{200B}")
            }
        }
        return String(result)
    }
}

/// Compact header action for the stack panels.
private struct PanelHeaderButton: View {
    let title: String?
    let systemImage: String
    let help: String
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 4) {
            if let title {
                Text(title)
                    .font(.dock(.body, .medium))
            }
            Image(systemName: systemImage)
                .font(.dock(.caption, .semibold))
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, title == nil ? 7 : 10)
        .frame(minWidth: 26, minHeight: 26)
        .background(Capsule().fill(Color.primary.opacity(isHovered ? 0.12 : 0.06)))
        .contentShape(Capsule())
        .onHover { isHovered = $0 }
        .onTapGesture(perform: action)
        .help(help)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(help)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { action() }
    }
}

// MARK: - Folder Stack

struct FolderStackView: View {
    let folder: FolderStack
    @ObservedObject var files: FileStackManager
    let theme: AppearanceTheme
    let onOpen: (FileEntry) -> Void
    let onReveal: (FileEntry) -> Void
    let onTrash: (FileEntry) -> Void
    let onOpenFolder: () -> Void

    static let columns = 4
    static let cellSize = CGSize(width: 96, height: 100)
    /// Wide enough for a camera file name ("IMG_2877.HEIC") on one line.
    static let labelWidth: CGFloat = 88
    private static let headerHeight: CGFloat = 46
    private static let padding: CGFloat = 12

    static func preferredSize(entryCount: Int) -> CGSize {
        let width = CGFloat(columns) * cellSize.width + padding * 2
        let rows = CGFloat(StackPanelRows.count(items: entryCount, columns: columns))
        let visibleRows = min(rows, StackPanelRows.visible)
        return CGSize(width: width, height: headerHeight + visibleRows * cellSize.height + padding)
    }

    var body: some View {
        let entries = files.entries(for: folder.path)
        let size = Self.preferredSize(entryCount: entries.count)
        let overflows = StackPanelRows.overflows(items: entries.count, columns: Self.columns)
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                IconImage(image: files.folderIcon(for: folder.path), size: 18)
                Text(folder.displayName)
                    .font(.dock(.body, .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                PanelHeaderButton(title: "在访达中打开", systemImage: "arrow.up.forward", help: "在访达中打开“\(folder.displayName)”", action: onOpenFolder)
            }
            .padding(.horizontal, 16)
            .frame(height: Self.headerHeight)

            if entries.isEmpty {
                Text("“\(folder.displayName)”是空的")
                    .font(.dock(.body, .medium))
                    .foregroundStyle(.primary.opacity(0.7))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    StackGrid(
                        items: entries,
                        columns: Self.columns,
                        cellSize: Self.cellSize,
                        onActivate: onOpen,
                        label: \.name,
                        cell: { entry, isHovered in
                            FileCell(entry: entry, files: files, isHovered: isHovered)
                        },
                        menu: { entry in
                            Button("打开") { onOpen(entry) }
                            Button("在访达中显示") { onReveal(entry) }
                            Divider()
                            Button("移到废纸篓") { onTrash(entry) }
                        }
                    )
                    .padding(.horizontal, Self.padding)
                    .padding(.bottom, overflows ? OverflowFade.height : Self.padding)
                }
                .modifier(OverflowFade(isActive: overflows))
            }
        }
        .frame(width: size.width, height: size.height)
        .orbGlass(theme: theme, in: RoundedRectangle(cornerRadius: 24, style: .continuous), fallbackCornerRadius: 24)
        .applyOrbColorScheme(theme)
    }
}

private struct FileCell: View {
    let entry: FileEntry
    @ObservedObject var files: FileStackManager
    let isHovered: Bool

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                // Keyed on whether the Quick Look thumbnail has arrived, so it fades in over the
                // generic icon instead of popping.
                FilePreviewImage(
                    image: files.preview(for: entry, pointSize: 56),
                    size: 56,
                    isThumbnail: files.hasThumbnail(for: entry)
                )
                .shadow(color: .black.opacity(0.12), radius: 3, y: 1.5)
                    .id(files.hasThumbnail(for: entry))
                    .transition(.opacity.animation(.easeOut(duration: 0.2)))
            }
            .frame(width: 56, height: 56)
            // A constant weight: bolding on hover re-wraps two-line names under the pointer.
            Text(FileLabel.wrappable(entry.name))
                .font(.dock(.caption, .medium))
                .foregroundStyle(.primary.opacity(isHovered ? 1 : 0.88))
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .truncationMode(.middle)
                .frame(width: FolderStackView.labelWidth, height: 28, alignment: .top)
        }
        .onDrag {
            NSItemProvider(contentsOf: entry.url) ?? NSItemProvider()
        }
        .help(entry.name)
    }
}

// MARK: - Tray Panel

/// Every running menu-bar / background app with its name. Clicking one opens its menu-bar
/// menu; frequently used ones can be pinned to the Dock for one-click access.
struct TrayStackView: View {
    @ObservedObject var appManager: AppManager
    let theme: AppearanceTheme
    /// The usage hint retires after the first few openings.
    let showsHint: Bool
    let onOpenMenu: (DockItem) -> Void
    let onShowApp: (DockItem) -> Void
    let onPin: (DockItem) -> Void
    let onHide: (DockItem) -> Void
    let onQuit: (DockItem) -> Void
    let onManage: () -> Void

    static let maxColumns = 4
    static let cellSize = CGSize(width: 84, height: 80)
    private static let headerHeight: CGFloat = 44
    private static let hintHeight: CGFloat = 28
    private static let padding: CGFloat = 12
    private static let minimumWidth: CGFloat = 240

    static func columnCount(for itemCount: Int) -> Int {
        min(max(itemCount, 1), maxColumns)
    }

    static func preferredSize(itemCount: Int, showsHint: Bool) -> CGSize {
        let columns = columnCount(for: itemCount)
        let width = max(CGFloat(columns) * cellSize.width + padding * 2, minimumWidth)
        let rows = CGFloat(StackPanelRows.count(items: itemCount, columns: maxColumns))
        let visibleRows = min(rows, StackPanelRows.visible)
        return CGSize(
            width: width,
            height: headerHeight + visibleRows * cellSize.height + padding + (showsHint ? hintHeight : 0)
        )
    }

    var body: some View {
        let items = appManager.trayItems
        let size = Self.preferredSize(itemCount: items.count, showsHint: showsHint)
        let overflows = StackPanelRows.overflows(items: items.count, columns: Self.maxColumns)

        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("菜单栏应用")
                    .font(.dock(.body, .semibold))
                Text("\(items.count)")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .padding(.horizontal, 7)
                    .frame(height: 18)
                    .background(Capsule().fill(Color.primary.opacity(0.1)))
                Spacer(minLength: 8)
                PanelHeaderButton(title: nil, systemImage: "slider.horizontal.3", help: "管理托盘中显示的应用", action: onManage)
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 16)
            .frame(height: Self.headerHeight)

            if items.isEmpty {
                Text("现在没有在后台运行的菜单栏应用")
                    .font(.dock(.body, .medium))
                    .foregroundStyle(.primary.opacity(0.7))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    StackGrid(
                        items: items,
                        columns: Self.columnCount(for: items.count),
                        cellSize: Self.cellSize,
                        onActivate: onOpenMenu,
                        label: \.name,
                        cell: { item, isHovered in
                            TrayCell(item: item, isHovered: isHovered)
                        },
                        menu: { item in
                            Button("打开菜单栏菜单") { onOpenMenu(item) }
                            Button("显示“\(item.name)”") { onShowApp(item) }
                            Divider()
                            Button("固定到 Dock") { onPin(item) }
                            Button("不在托盘中显示") { onHide(item) }
                            Divider()
                            Button("退出“\(item.name)”") { onQuit(item) }
                        }
                    )
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, Self.padding)
                    .padding(.bottom, overflows ? OverflowFade.height : 0)
                }
                .modifier(OverflowFade(isActive: overflows))
            }

            if showsHint {
                Text("点按打开菜单栏菜单 · 右键查看更多 · 常用的可以固定到 Dock")
                    .font(.dock(.caption, .medium))
                    .foregroundStyle(.primary.opacity(0.5))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .frame(height: Self.hintHeight)
                    .padding(.horizontal, 14)
            }
        }
        .padding(.bottom, Self.padding / 2)
        .frame(width: size.width, height: size.height)
        .orbGlass(theme: theme, in: RoundedRectangle(cornerRadius: 24, style: .continuous), fallbackCornerRadius: 24)
        .applyOrbColorScheme(theme)
    }
}

private struct TrayCell: View {
    let item: DockItem
    let isHovered: Bool

    var body: some View {
        VStack(spacing: 7) {
            IconImage(image: item.icon, size: 40)
                .shadow(color: .black.opacity(0.14), radius: 3, y: 1.5)
            Text(item.name)
                .font(.dock(.caption, .medium))
                .foregroundStyle(.primary.opacity(isHovered ? 1 : 0.85))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(width: TrayStackView.cellSize.width - 10)
        }
        .help(item.name)
    }
}
