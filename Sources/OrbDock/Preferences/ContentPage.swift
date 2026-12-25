import AppKit
import SwiftUI

/// What is on the Dock.
struct ContentPage: View {
    @ObservedObject private var settings = OrbDockSettings.shared
    @ObservedObject private var appManager = AppManager.shared
    @ObservedObject private var accessibility = AccessibilityService.shared
    @ObservedObject private var previews = WindowPreviewService.shared

    @State private var isConfirmingImport = false

    var body: some View {
        PreferencesForm {
            shown
            liveInformation
            pinnedApps
            folders
            if !settings.hiddenTrayIDs.isEmpty { hiddenFromTray }
        }
        .confirmationDialog("用原生 Dock 的应用替换现有的？", isPresented: $isConfirmingImport) {
            Button("替换", role: .destructive, action: appManager.importFromSystemDock)
            Button("取消", role: .cancel) {}
        } message: {
            Text("OrbDock 上固定的应用和它们的顺序，会换成原生 Dock 上的那些。")
        }
    }

    // MARK: Switches

    private var shown: some View {
        Section("在 Dock 上显示") {
            FeatureToggle(
                title: "运行中的应用", detail: "没有固定、但正在运行的应用也会出现",
                symbol: "app.badge.checkmark", isOn: $settings.showRunningApps
            )
            FeatureToggle(
                title: "菜单栏应用", detail: "收进一个托盘，点开就能弹出它们的菜单，被刘海挡住也不怕",
                symbol: "tray.full", isOn: $settings.showTray
            )
            FeatureToggle(
                title: "废纸篓", detail: "把文件拖上去删除，右键清倒",
                symbol: "trash", isOn: $settings.showTrash
            )
        }
    }

    private var liveInformation: some View {
        Section("窗口与通知") {
            FeatureToggle(
                title: "窗口预览", detail: "鼠标停在运行中的应用上，它的窗口会从图标里长出来",
                symbol: "macwindow.on.rectangle", isOn: $settings.showWindowPreviews
            )
            if settings.showWindowPreviews, !previews.isCaptureAuthorized {
                RowNotice(text: "没有屏幕录制权限，预览里只有窗口标题。", actionTitle: "授权…", action: previews.requestCaptureAccess)
            }
            FeatureToggle(
                title: "未读角标", detail: "邮件、聊天等应用的未读数",
                symbol: "app.badge", isOn: $settings.showBadges
            )
            if settings.showBadges, !accessibility.isTrusted {
                RowNotice(text: "需要辅助功能权限才能读到角标。", actionTitle: "授权…", action: accessibility.requestTrust)
            }
            FeatureToggle(
                title: "弹跳提醒", detail: "有应用等你处理时图标会弹跳，Dock 藏着也会探出来",
                symbol: "bell", isOn: $settings.showAttention
            )
        }
    }

    // MARK: Apps

    private var pinnedApps: some View {
        Section {
            ForEach(appManager.pinnedItems) { item in
                PinnedAppRow(item: item) { appManager.unpin(item) }
            }
            .onMove { appManager.movePinned(fromOffsets: $0, toOffset: $1) }

            HStack {
                Button("添加应用…", action: appManager.promptAndPinApp)
                Spacer()
                Button("从原生 Dock 导入…") { isConfirmingImport = true }
                    .buttonStyle(.link)
            }
            .controlSize(.regular)
        } header: {
            CountedHeader(title: "固定的应用", count: appManager.pinnedItems.count)
        } footer: {
            Footnote("拖动调整顺序。也可以直接在 Dock 上拖动图标，拖出 Dock 就是移除。")
        }
    }

    // MARK: Folders

    private var folders: some View {
        Section {
            ForEach(settings.folderStacks, id: \.self) { path in
                let name = FileManager.default.displayName(atPath: path)
                HStack(spacing: 11) {
                    IconImage(image: NSWorkspace.shared.icon(forFile: path), size: 28)
                    RowLabel(title: name, detail: (path as NSString).abbreviatingWithTildeInPath)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 12)
                    folderOptions(path, name: name)
                }
            }
            .onMove { settings.folderStacks.move(fromOffsets: $0, toOffset: $1) }

            HStack {
                Button("添加文件夹…", action: chooseFolders)
                Spacer()
                if let downloads = OrbDockSettings.defaultDownloadsPath, !settings.folderStacks.contains(downloads) {
                    Button("添加“下载”") { settings.folderStacks.append(downloads) }
                        .buttonStyle(.link)
                }
            }
        } header: {
            CountedHeader(title: "文件夹堆栈", count: settings.folderStacks.count)
        } footer: {
            Footnote("也可以把文件夹从访达直接拖到 Dock 上。点开堆栈能看到最近的文件，并能把它们拖出去。")
        }
    }

    /// All there is to choose about a folder, behind one button that says how it is set.
    private func folderOptions(_ path: String, name: String) -> some View {
        let display = Binding(
            get: { settings.displayMode(forFolder: path) },
            set: { settings.folderDisplayModes[path] = $0.rawValue }
        )
        let sort = Binding(
            get: { settings.sortMode(forFolder: path) },
            set: { settings.folderSortModes[path] = $0.rawValue }
        )
        return Menu("\(display.wrappedValue.displayName) · \(sort.wrappedValue.displayName)") {
            Picker("在 Dock 上显示为", selection: display) {
                ForEach(FolderDisplayMode.allCases) { Text($0.displayName).tag($0) }
            }
            .pickerStyle(.inline)
            Picker("排序方式", selection: sort) {
                ForEach(FolderSortMode.allCases) { Text($0.displayName).tag($0) }
            }
            .pickerStyle(.inline)
            Divider()
            Button("从 Dock 上移除", role: .destructive) { settings.removeFolderStack(path) }
        }
        .menuStyle(.button)
        .fixedSize()
        .accessibilityLabel("“\(name)”的显示和排序")
    }

    private func chooseFolders() {
        NSApp.activate()
        let panel = NSOpenPanel()
        panel.title = "选择要放进 Dock 的文件夹"
        panel.prompt = "添加"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.treatsFilePackagesAsDirectories = false
        guard panel.runModal() == .OK else { return }
        for path in panel.urls.map(\.standardizedFileURL.path) where !settings.folderStacks.contains(path) {
            settings.folderStacks.append(path)
        }
    }

    // MARK: Hidden

    private var hiddenFromTray: some View {
        Section("不放进托盘的应用") {
            ForEach(settings.hiddenTrayIDs, id: \.self) { id in
                LabeledContent(Self.name(ofApp: id)) {
                    Button("放回托盘") { settings.hiddenTrayIDs.removeAll { $0 == id } }
                }
            }
        }
    }

    private static func name(ofApp id: String) -> String {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        }
        return URL(fileURLWithPath: id).deletingPathExtension().lastPathComponent
    }
}

private struct CountedHeader: View {
    let title: String
    let count: Int

    var body: some View {
        HStack(spacing: 6) {
            Text(title)
            if count > 0 {
                Text("\(count)")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .contentTransition(.numericText())
            }
        }
    }
}

/// An app that can be dragged to another place and taken away. The handles only show under the
/// pointer, so a long list stays a list of names.
private struct PinnedAppRow: View {
    let item: DockItem
    let onRemove: () -> Void

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 11) {
            IconImage(image: item.icon, size: 28)
            Text(item.name)
            if item.isRunning {
                Circle()
                    .fill(.tertiary)
                    .frame(width: 4, height: 4)
                    .help("正在运行")
                    .accessibilityLabel("正在运行")
            }
            Spacer(minLength: 12)
            HStack(spacing: 10) {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 11, weight: .medium))
                    .accessibilityHidden(true)
                Button(action: onRemove) {
                    Image(systemName: "minus.circle.fill")
                        .symbolRenderingMode(.hierarchical)
                        .font(.system(size: 15))
                }
                .buttonStyle(.plain)
                .help("从 Dock 上移除")
                .accessibilityLabel("移除“\(item.name)”")
            }
            .foregroundStyle(.secondary)
            .opacity(isHovered ? 1 : 0)
            .animation(.easeOut(duration: 0.12), value: isHovered)
        }
        .contentShape(.rect)
        .onHover { isHovered = $0 }
        .contextMenu { Button("从 Dock 上移除", action: onRemove) }
    }
}
