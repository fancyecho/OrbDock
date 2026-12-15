import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Popover Panel

final class PopoverPresentation: ObservableObject {
    @Published var isPresented = false
}

/// A glass panel that grows out of a Dock tile (Downloads stack and future stacks).
final class DockPopoverController {
    static let shadowMargin: CGFloat = 26
    private static let gap: CGFloat = 12

    var onClose: (() -> Void)?

    private var panel: DockPanel?
    private let presentation = PopoverPresentation()
    private var closeWorkItem: DispatchWorkItem?

    var isShown: Bool { panel != nil && presentation.isPresented }

    func contains(_ screenPoint: CGPoint) -> Bool {
        guard let panel, isShown else { return false }
        return panel.frame.insetBy(dx: Self.shadowMargin - 4, dy: Self.shadowMargin - 4).contains(screenPoint)
    }

    func show<Content: View>(content: Content, size: CGSize, anchor: CGRect, edge: DockEdge, screen: NSScreen) {
        closeWorkItem?.cancel()
        closeWorkItem = nil
        panel?.orderOut(nil)

        let margin = Self.shadowMargin
        let total = CGSize(width: size.width + margin * 2, height: size.height + margin * 2)
        let visible = screen.visibleFrame
        var origin: CGPoint
        let growAnchor: UnitPoint
        switch edge {
        case .bottom:
            origin = CGPoint(x: anchor.midX - total.width / 2, y: anchor.maxY + Self.gap - margin)
            growAnchor = .bottom
        case .left:
            origin = CGPoint(x: anchor.maxX + Self.gap - margin, y: anchor.midY - total.height / 2)
            growAnchor = .leading
        case .right:
            origin = CGPoint(x: anchor.minX - Self.gap - size.width - margin, y: anchor.midY - total.height / 2)
            growAnchor = .trailing
        }
        let inset: CGFloat = 8
        origin.x = min(max(origin.x, visible.minX - margin + inset), visible.maxX - total.width + margin - inset)
        origin.y = min(max(origin.y, visible.minY - margin + inset), visible.maxY - total.height + margin - inset)

        let panel = DockPanel(
            contentRect: CGRect(origin: origin, size: total),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .orbDockPopover
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]

        presentation.isPresented = false
        let root = PopoverContainer(presentation: presentation, anchor: growAnchor) {
            content
        }
        .padding(margin)
        .frame(width: total.width, height: total.height)

        let hosting = FirstMouseHostingView(rootView: root)
        hosting.sizingOptions = []
        panel.contentView = hosting
        panel.setFrame(CGRect(origin: origin, size: total), display: true)
        panel.orderFrontRegardless()
        self.panel = panel

        DispatchQueue.main.async { [presentation] in
            withAnimation(.spring(response: 0.32, dampingFraction: 0.84)) {
                presentation.isPresented = true
            }
        }
    }

    func close() {
        guard let panel, presentation.isPresented else { return }
        withAnimation(.easeIn(duration: 0.14)) {
            presentation.isPresented = false
        }
        let work = DispatchWorkItem { [weak self] in
            panel.orderOut(nil)
            if self?.panel === panel {
                self?.panel = nil
            }
        }
        closeWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16, execute: work)
        onClose?()
    }
}

private struct PopoverContainer<Content: View>: View {
    @ObservedObject var presentation: PopoverPresentation
    let anchor: UnitPoint
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .scaleEffect(presentation.isPresented ? 1 : 0.9, anchor: anchor)
            .opacity(presentation.isPresented ? 1 : 0)
            .blur(radius: presentation.isPresented ? 0 : 6)
    }
}

// MARK: - Downloads Stack

struct DownloadsStackView: View {
    @ObservedObject var files: FileStackManager
    let theme: AppearanceTheme
    let onOpen: (FileEntry) -> Void
    let onReveal: (FileEntry) -> Void
    let onTrash: (FileEntry) -> Void
    let onOpenFolder: () -> Void

    static let columns = 4
    static let cellSize = CGSize(width: 94, height: 100)
    private static let headerHeight: CGFloat = 46
    private static let gridPadding: CGFloat = 12

    static func preferredSize(entryCount: Int) -> CGSize {
        let width = CGFloat(columns) * cellSize.width + gridPadding * 2
        let rows = CGFloat(max(1, Int(ceil(Double(max(entryCount, 1)) / Double(columns)))))
        // Past three rows, show a peek of the fourth so it reads as scrollable.
        let visibleRows = min(rows, 3.45)
        return CGSize(width: width, height: headerHeight + visibleRows * cellSize.height + gridPadding)
    }

    var body: some View {
        let size = Self.preferredSize(entryCount: files.downloads.count)
        VStack(spacing: 0) {
            header
            if files.downloads.isEmpty {
                Text("“下载”文件夹是空的")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.primary.opacity(0.7))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVGrid(
                        columns: Array(repeating: GridItem(.fixed(Self.cellSize.width), spacing: 0), count: Self.columns),
                        spacing: 0
                    ) {
                        ForEach(files.downloads) { entry in
                            DownloadCell(
                                entry: entry,
                                files: files,
                                onOpen: onOpen,
                                onReveal: onReveal,
                                onTrash: onTrash
                            )
                        }
                    }
                    .padding(.horizontal, Self.gridPadding)
                    .padding(.bottom, Self.gridPadding)
                }
            }
        }
        .frame(width: size.width, height: size.height)
        .orbGlass(theme: theme, in: RoundedRectangle(cornerRadius: 24, style: .continuous), fallbackCornerRadius: 24)
        .applyOrbColorScheme(theme)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.down.circle.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.primary)
            Text("下载")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.primary)
            Spacer()
            HoverButton(title: "在访达中打开", systemImage: "arrow.up.forward.app", action: onOpenFolder)
        }
        .padding(.horizontal, 18)
        .frame(height: Self.headerHeight)
    }
}

private struct DownloadCell: View {
    let entry: FileEntry
    @ObservedObject var files: FileStackManager
    let onOpen: (FileEntry) -> Void
    let onReveal: (FileEntry) -> Void
    let onTrash: (FileEntry) -> Void

    @State private var isHovered = false

    var body: some View {
        VStack(spacing: 6) {
            Image(nsImage: files.preview(for: entry, pointSize: 56))
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: 56, height: 56)
                .shadow(color: .black.opacity(0.12), radius: 3, y: 1.5)
                .scaleEffect(isHovered ? 1.06 : 1)

            Text(entry.name)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .truncationMode(.middle)
                .frame(width: DownloadsStackView.cellSize.width - 12, height: 28, alignment: .top)
        }
        .frame(width: DownloadsStackView.cellSize.width - 4, height: DownloadsStackView.cellSize.height - 4)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.primary.opacity(isHovered ? 0.08 : 0))
        )
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) { isHovered = hovering }
        }
        .onTapGesture { onOpen(entry) }
        .onDrag {
            NSItemProvider(contentsOf: entry.url) ?? NSItemProvider()
        }
        .contextMenu {
            Button("打开") { onOpen(entry) }
            Button("在访达中显示") { onReveal(entry) }
            Divider()
            Button("移到废纸篓") { onTrash(entry) }
        }
        .help(entry.name)
    }
}

private struct HoverButton: View {
    let title: String
    let systemImage: String
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 4) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
            Image(systemName: systemImage)
                .font(.system(size: 10.5, weight: .semibold))
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Capsule().fill(Color.primary.opacity(isHovered ? 0.1 : 0.05)))
        .contentShape(Capsule())
        .onHover { hovering in isHovered = hovering }
        .onTapGesture(perform: action)
    }
}

// MARK: - Tray Panel

/// Every running menu-bar / background app, with its full name. Clicking one opens its
/// menu-bar menu; frequently used ones can be pinned to the Dock for one-click access.
struct TrayStackView: View {
    @ObservedObject var appManager: AppManager
    let theme: AppearanceTheme
    let onOpenMenu: (DockItem) -> Void
    let onShowApp: (DockItem) -> Void
    let onPin: (DockItem) -> Void
    let onHide: (DockItem) -> Void
    let onQuit: (DockItem) -> Void
    let onManage: () -> Void

    static let maxColumns = 4
    static let cellSize = CGSize(width: 88, height: 92)
    private static let headerHeight: CGFloat = 46
    private static let footerHeight: CGFloat = 34
    private static let gridPadding: CGFloat = 12
    private static let minimumWidth: CGFloat = 280

    static func columnCount(for itemCount: Int) -> Int {
        min(max(itemCount, 1), maxColumns)
    }

    static func preferredSize(itemCount: Int) -> CGSize {
        let columns = columnCount(for: itemCount)
        let width = max(CGFloat(columns) * cellSize.width + gridPadding * 2, minimumWidth)
        let rows = CGFloat(max(1, Int(ceil(Double(max(itemCount, 1)) / Double(maxColumns)))))
        let visibleRows = min(rows, 3.45)
        return CGSize(width: width, height: headerHeight + visibleRows * cellSize.height + footerHeight)
    }

    var body: some View {
        let items = appManager.trayItems
        let size = Self.preferredSize(itemCount: items.count)
        let columns = Self.columnCount(for: items.count)

        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "menubar.rectangle")
                    .font(.system(size: 15, weight: .semibold))
                Text("菜单栏应用")
                    .font(.system(size: 14, weight: .semibold))
                Text("\(items.count)")
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundStyle(.primary.opacity(0.5))
                Spacer()
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 18)
            .frame(height: Self.headerHeight)

            if items.isEmpty {
                Text("现在没有在后台运行的菜单栏应用")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.primary.opacity(0.7))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVGrid(
                        columns: Array(repeating: GridItem(.fixed(Self.cellSize.width), spacing: 0), count: columns),
                        spacing: 0
                    ) {
                        ForEach(items) { item in
                            TrayCell(
                                item: item,
                                onOpenMenu: onOpenMenu,
                                onShowApp: onShowApp,
                                onPin: onPin,
                                onHide: onHide,
                                onQuit: onQuit
                            )
                        }
                    }
                    .padding(.horizontal, Self.gridPadding)
                }
            }

            HStack {
                Text("点按打开它的菜单栏菜单 · 常用的可以固定到 Dock")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.primary.opacity(0.55))
                    .lineLimit(1)
                Spacer(minLength: 8)
                HoverButton(title: "管理", systemImage: "slider.horizontal.3", action: onManage)
            }
            .padding(.horizontal, 16)
            .frame(height: Self.footerHeight)
            .padding(.bottom, 4)
        }
        .frame(width: size.width, height: size.height)
        .orbGlass(theme: theme, in: RoundedRectangle(cornerRadius: 24, style: .continuous), fallbackCornerRadius: 24)
        .applyOrbColorScheme(theme)
    }
}

private struct TrayCell: View {
    let item: DockItem
    let onOpenMenu: (DockItem) -> Void
    let onShowApp: (DockItem) -> Void
    let onPin: (DockItem) -> Void
    let onHide: (DockItem) -> Void
    let onQuit: (DockItem) -> Void

    @State private var isHovered = false

    var body: some View {
        VStack(spacing: 6) {
            IconImage(image: item.icon, size: 42)
                .shadow(color: .black.opacity(0.12), radius: 3, y: 1.5)
                .scaleEffect(isHovered ? 1.08 : 1)
            Text(item.name)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .frame(width: TrayStackView.cellSize.width - 12, height: 28, alignment: .top)
        }
        .frame(width: TrayStackView.cellSize.width - 4, height: TrayStackView.cellSize.height - 4)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.primary.opacity(isHovered ? 0.08 : 0))
        )
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) { isHovered = hovering }
        }
        .onTapGesture { onOpenMenu(item) }
        .contextMenu {
            Button("打开菜单栏菜单") { onOpenMenu(item) }
            Button("显示“\(item.name)”") { onShowApp(item) }
            Divider()
            Button("固定到 Dock") { onPin(item) }
            Button("不在托盘中显示") { onHide(item) }
            Divider()
            Button("退出“\(item.name)”") { onQuit(item) }
        }
        .help(item.name)
    }
}
