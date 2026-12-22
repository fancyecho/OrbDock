import AppKit
import Combine
import ServiceManagement
import SwiftUI

enum PreferencesTab: String, CaseIterable, Identifiable {
    case appearance = "外观"
    case behavior = "显示与隐藏"
    case content = "Dock 内容"
    case system = "系统与权限"
    case about = "关于"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .appearance: return "sparkles"
        case .behavior: return "rectangle.bottomhalf.inset.filled"
        case .content: return "square.grid.2x2"
        case .system: return "lock.shield"
        case .about: return "info.circle"
        }
    }
}

/// Preferences window: a floating glass tab pill over native grouped forms.
struct PreferencesView: View {
    @ObservedObject var settings = OrbDockSettings.shared
    @ObservedObject var appManager = AppManager.shared
    @ObservedObject var systemDock = SystemDockManager.shared
    @ObservedObject var updater = UpdateManager.shared
    @ObservedObject var hotKeyManager = HotKeyManager.shared
    @ObservedObject var accessibility = AccessibilityService.shared
    @ObservedObject var previews = WindowPreviewService.shared
    @ObservedObject var navigation: PreferencesNavigation

    @State private var launchAtLogin: Bool = (SMAppService.mainApp.status == .enabled)
    @State private var loginRequiresApproval: Bool = (SMAppService.mainApp.status == .requiresApproval)
    @State private var loginStatusNote: String? = nil
    @State private var showResetPinsConfirmation: Bool = false
    @State private var hasRequestedCapture: Bool = false
    @Namespace private var tabNamespace
    /// Picks up permissions granted in System Settings while this window stays open.
    private let permissionPoll = Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 0) {
            topGlassTabBar
                .padding(.top, 14)
                .padding(.bottom, 10)
                .padding(.horizontal, 20)

            Group {
                switch navigation.selectedTab {
                case .appearance: appearanceForm
                case .behavior: behaviorForm
                case .content: contentForm
                case .system: systemForm
                case .about: aboutView
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 600, height: 600)
        .background(
            VisualEffectWindowBackdrop()
                .ignoresSafeArea()
        )
        .onAppear {
            appManager.refresh()
            systemDock.syncStateFromSystem()
            accessibility.refreshTrust()
            previews.refreshAuthorization()
            syncLoginItemStatus()
        }
        .onReceive(permissionPoll) { _ in
            accessibility.refreshTrust()
            previews.refreshAuthorization()
        }
        .alert("重新同步系统 Dock 应用？", isPresented: $showResetPinsConfirmation) {
            Button("重新同步", role: .destructive) {
                appManager.importFromSystemDock()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("此操作会用当前系统原生 Dock 中的固定应用覆盖你当前的 OrbDock 固定列表与排序。")
        }
    }

    // MARK: - Floating Glass Tab Pill

    private var topGlassTabBar: some View {
        HStack {
            Spacer(minLength: 62) // Room for the traffic-light buttons

            OrbGlassGroup {
                HStack(spacing: 2) {
                    ForEach(PreferencesTab.allCases) { tab in
                        let isSelected = (navigation.selectedTab == tab)
                        Button {
                            withAnimation(DockMotion.settle) {
                                navigation.selectedTab = tab
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: tab.icon)
                                    .font(.dock(.caption, .semibold))
                                Text(tab.rawValue)
                                    .font(.dock(.body, isSelected ? .semibold : .medium))
                            }
                            .foregroundColor(isSelected ? .primary : .secondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6.5)
                            .background {
                                if isSelected {
                                    Capsule(style: .continuous)
                                        .fill(Color.primary.opacity(0.09))
                                        .matchedGeometryEffect(id: "activeTabPill", in: tabNamespace)
                                }
                            }
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                }
                .padding(3.5)
                .orbGlass(theme: .systemGlass, in: Capsule(style: .continuous), interactive: false, fallbackCornerRadius: 18)
            }

            Spacer(minLength: 20)
        }
    }

    // MARK: - Appearance

    private var appearanceForm: some View {
        Form {
            Section {
                DockPreview(settings: settings, appManager: appManager)
                    .listRowInsets(EdgeInsets(top: 6, leading: 6, bottom: 6, trailing: 6))
            } footer: {
                Text(settings.reflectionStyle == .lake && settings.dockEdge == .bottom
                     ? "在预览上移动鼠标可以试放大效果，点一下图标可以看湖面涟漪。"
                     : "在预览上移动鼠标可以试放大效果。")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Section {
                Picker("位置", selection: $settings.dockEdge) {
                    ForEach(DockEdge.allCases) { edge in
                        Text(edge.displayName).tag(edge)
                    }
                }
                .pickerStyle(.segmented)

                LabeledContent("图标大小") {
                    HStack(spacing: 10) {
                        Slider(value: $settings.iconSize, in: OrbDockSettings.iconSizeRange, step: 2)
                            .frame(width: 180)
                        Text("\(Int(settings.iconSize)) pt")
                            .font(.dock(.body).monospacedDigit())
                            .foregroundColor(.secondary)
                            .frame(width: 44, alignment: .trailing)
                    }
                }

                Toggle("悬停时放大图标", isOn: $settings.magnifyOnHover)

                LabeledContent("放大程度") {
                    HStack(spacing: 10) {
                        Slider(value: $settings.magnification, in: OrbDockSettings.magnificationRange)
                            .frame(width: 180)
                        Text(String(format: "%.2f×", 1 + settings.magnification))
                            .font(.dock(.body).monospacedDigit())
                            .foregroundColor(.secondary)
                            .frame(width: 44, alignment: .trailing)
                    }
                }
                .disabled(!settings.magnifyOnHover)

                Picker("液态玻璃风格", selection: $settings.appearanceTheme) {
                    ForEach(AppearanceTheme.allCases) { theme in
                        Text(theme.displayName).tag(theme)
                    }
                }
                .pickerStyle(.segmented)

                Picker("图标倒影", selection: $settings.reflectionStyle) {
                    ForEach(ReflectionStyle.allCases) { style in
                        Text(style.displayName).tag(style)
                    }
                }
                .pickerStyle(.segmented)
            } header: {
                Text("位置与外观")
            } footer: {
                Text("应用太多放不下时，图标会像原生 Dock 一样自动缩小。湖面倒影带水波纹，点按图标时会荡开涟漪；Dock 在屏幕左右两侧时倒影以镜面显示。")
            }

            Section {
                Picker("触控板触感反馈", selection: $settings.hapticIntensity) {
                    ForEach(HapticIntensity.allCases) { level in
                        Text(level.displayName).tag(level)
                    }
                }
                .pickerStyle(.segmented)
                .onChange(of: settings.hapticIntensity) { _, newValue in
                    if newValue != .off {
                        HapticsManager.shared.confirm()
                    }
                }
            } header: {
                Text("手感")
            } footer: {
                Text(settings.hapticIntensity.descriptionText)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }

    // MARK: - Show & Hide

    private var behaviorForm: some View {
        Form {
            Section {
                Picker("显示方式", selection: $settings.visibilityPolicy) {
                    ForEach(VisibilityPolicy.allCases) { policy in
                        Text(policy.displayName).tag(policy)
                    }
                }
                .pickerStyle(.segmented)

                if settings.visibilityPolicy != .alwaysShow {
                    Picker("唤出方式", selection: $settings.revealSensitivity) {
                        ForEach(RevealSensitivity.allCases) { sensitivity in
                            Text(sensitivity.displayName).tag(sensitivity)
                        }
                    }

                    Picker("离开后保留", selection: $settings.lingerDuration) {
                        ForEach(LingerDuration.allCases) { duration in
                            Text(duration.displayName).tag(duration)
                        }
                    }

                    Toggle("隐藏时在屏幕边缘显示提示条", isOn: $settings.showEdgeHint)

                    Toggle("在其他应用中打字时立即收起", isOn: $settings.hideOnTyping)
                    if settings.hideOnTyping && !accessibility.isTrusted {
                        permissionHint("需要辅助功能权限才能感知打字。", action: accessibility.requestTrust)
                    }
                }
            } header: {
                Text("显示与隐藏")
            } footer: {
                Text(settings.visibilityPolicy.detail)
            }

            Section {
                Picker("显示 / 收起 Dock", selection: $settings.hotkeyOption) {
                    ForEach(HotkeyOption.allCases) { option in
                        Text(option.displayName).tag(option)
                    }
                }

                if let hotkeyError = hotKeyManager.registrationError {
                    Label(hotkeyError, systemImage: "exclamationmark.triangle.fill")
                        .font(.dock(.caption))
                        .foregroundColor(.orange)
                }

                Toggle("登录时自动启动 OrbDock", isOn: Binding(
                    get: { launchAtLogin },
                    set: { toggleLaunchAtLogin($0) }
                ))

                if loginRequiresApproval {
                    HStack {
                        Label("需要在系统设置「登录项」中批准 OrbDock", systemImage: "exclamationmark.circle.fill")
                            .font(.dock(.caption))
                            .foregroundColor(.orange)
                        Spacer()
                        Button("前往系统设置") {
                            SMAppService.openSystemSettingsLoginItems()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            } header: {
                Text("快捷键与启动")
            } footer: {
                if let note = loginStatusNote {
                    Text(note)
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }

    // MARK: - Dock Content

    private var contentForm: some View {
        Form {
            Section {
                Toggle("显示正在运行但未固定的应用", isOn: $settings.showRunningApps)
                Toggle("显示菜单栏与后台应用托盘", isOn: $settings.showTray)
                Toggle("显示废纸篓", isOn: $settings.showTrash)
            } header: {
                Text("Dock 中显示")
            } footer: {
                Text("托盘收纳了正在运行的菜单栏和后台应用；点开后点任意一个，就会弹出它的菜单栏菜单，即使图标被刘海挡住也能用。")
            }

            Section {
                if settings.folderStacks.isEmpty {
                    HStack {
                        Text("还没有文件夹堆栈")
                            .font(.dock(.body))
                            .foregroundColor(.secondary)
                        Spacer()
                        if let downloads = OrbDockSettings.defaultDownloadsPath {
                            Button("添加“下载”") { settings.folderStacks.append(downloads) }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                        }
                    }
                } else {
                    ForEach(settings.folderStacks, id: \.self) { path in
                        HStack(spacing: 10) {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: path))
                                .resizable()
                                .frame(width: 24, height: 24)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(FileManager.default.displayName(atPath: path))
                                    .font(.dock(.body, .medium))
                                Text((path as NSString).abbreviatingWithTildeInPath)
                                    .font(.dock(.caption))
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            Spacer()
                            Picker("显示为", selection: Binding(
                                get: { settings.displayMode(forFolder: path) },
                                set: { settings.folderDisplayModes[path] = $0.rawValue }
                            )) {
                                ForEach(FolderDisplayMode.allCases) { mode in
                                    Text(mode.displayName).tag(mode)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 78)
                            .help("Dock 中显示为最新文件的堆叠，或文件夹图标")
                            Picker("排序方式", selection: Binding(
                                get: { settings.sortMode(forFolder: path) },
                                set: { settings.folderSortModes[path] = $0.rawValue }
                            )) {
                                ForEach(FolderSortMode.allCases) { mode in
                                    Text(mode.displayName).tag(mode)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 104)
                            Button(role: .destructive) {
                                settings.removeFolderStack(path)
                            } label: {
                                Image(systemName: "minus.circle")
                            }
                            .accessibilityLabel("移除“\(FileManager.default.displayName(atPath: path))”")
                            .buttonStyle(.borderless)
                            .foregroundColor(.secondary)
                            .help("从 Dock 中移除")
                        }
                        .padding(.vertical, 1)
                    }
                    .onMove { source, destination in
                        settings.folderStacks.move(fromOffsets: source, toOffset: destination)
                    }
                }
            } header: {
                HStack {
                    Text("文件夹堆栈 · 拖动排序")
                    Spacer()
                    Button {
                        chooseFolderStacks()
                    } label: {
                        Label("添加文件夹", systemImage: "plus")
                            .font(.dock(.caption, .medium))
                    }
                    .buttonStyle(.link)
                }
            } footer: {
                Text("像原生 Dock 一样，也可以直接把文件夹从访达拖到 Dock 上。点开堆栈可以看到最近的文件，并能把文件直接拖出去。")
            }

            Section {
                Toggle("悬停在应用上时显示窗口预览", isOn: $settings.showWindowPreviews)
                if settings.showWindowPreviews && !previews.isCaptureAuthorized {
                    permissionHint("没有屏幕录制权限时只显示窗口标题。", action: previews.requestCaptureAccess)
                }
                Toggle("显示未读角标", isOn: $settings.showBadges)
                if settings.showBadges && !accessibility.isTrusted {
                    permissionHint("角标需要辅助功能权限。", action: accessibility.requestTrust)
                }
                Toggle("应用请求注意时弹跳提醒", isOn: $settings.showAttention)
                if settings.showAttention && !accessibility.isTrusted {
                    permissionHint("弹跳提醒需要辅助功能权限。", action: accessibility.requestTrust)
                }
            } header: {
                Text("窗口与通知")
            } footer: {
                Text("在运行中的应用上停留片刻，它的窗口会从图标里长出来：点缩略图切换到那个窗口，悬停时左上角的红点可以直接关闭窗口。有应用等你处理时（比如弹出对话框、来电），它的图标会弹跳并亮起琥珀色光；Dock 隐藏时图标会从屏幕边缘探出来。")
            }

            Section {
                ForEach(appManager.pinnedItems) { item in
                    HStack(spacing: 10) {
                        Image(nsImage: item.icon)
                            .resizable()
                            .frame(width: 24, height: 24)

                        VStack(alignment: .leading, spacing: 1) {
                            Text(item.name)
                                .font(.dock(.body, .medium))
                            Text(itemStatusSubtitle(item))
                                .font(.dock(.caption))
                                .foregroundColor(.secondary)
                        }

                        Spacer()

                        Button(role: .destructive) {
                            appManager.unpin(item)
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .accessibilityLabel("移除“\(item.name)”")
                        .buttonStyle(.borderless)
                        .foregroundColor(.secondary)
                        .help("从 Dock 中移除")
                    }
                    .padding(.vertical, 1)
                }
                .onMove { source, destination in
                    appManager.movePinned(fromOffsets: source, toOffset: destination)
                }
            } header: {
                HStack {
                    Text("已固定应用（\(appManager.pinnedItems.count)）· 拖动排序")
                    Spacer()
                    Button {
                        appManager.promptAndPinApp()
                    } label: {
                        Label("添加应用", systemImage: "plus")
                            .font(.dock(.caption, .medium))
                    }
                    .buttonStyle(.link)
                }
            } footer: {
                HStack {
                    Text("也可以直接在 Dock 上拖动图标排序，拖出 Dock 即可移除。")
                    Spacer()
                    Button("重新同步系统 Dock 应用") {
                        showResetPinsConfirmation = true
                    }
                    .buttonStyle(.link)
                    .font(.dock(.caption))
                }
                .padding(.top, 4)
            }

            if !settings.hiddenTrayIDs.isEmpty {
                Section {
                    ForEach(settings.hiddenTrayIDs, id: \.self) { id in
                        HStack {
                            Text(displayName(forAppID: id))
                                .font(.dock(.body))
                            Spacer()
                            Button("恢复显示") {
                                settings.hiddenTrayIDs.removeAll { $0 == id }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                } header: {
                    Text("不在托盘中显示的应用")
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }

    // MARK: - System & Permissions

    private var systemForm: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    Image(systemName: systemDock.isSystemDockHidden ? "eye.slash.circle.fill" : "dock.rectangle")
                        .font(.dock(.title))
                        .foregroundStyle(systemDock.isSystemDockHidden ? Color.accentColor : .secondary)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(systemDock.isSystemDockHidden ? "原生 macOS Dock 已隐藏" : "隐藏原生 macOS Dock")
                            .font(.dock(.body, .semibold))
                        Text("让 OrbDock 完全接替 Dock：推压屏幕边缘时不会再弹出原生 Dock，原生 Dock 的图标也会缩到最小，应用请求注意时不再从屏幕边缘探出大图标。随时可一键还原。")
                            .font(.dock(.caption))
                            .foregroundColor(.secondary)
                    }

                    Spacer()

                    if systemDock.isBusy {
                        ProgressView().controlSize(.small)
                    } else {
                        Toggle("隐藏原生 macOS Dock", isOn: Binding(
                            get: { systemDock.isSystemDockHidden },
                            set: { systemDock.setSystemDockHidden($0) }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                    }
                }
                .padding(.vertical, 4)

                Toggle("退出 OrbDock 时自动恢复原生 Dock", isOn: $settings.restoreSystemDockOnQuit)

                if let dockError = systemDock.lastErrorMessage {
                    Label(dockError, systemImage: "exclamationmark.triangle.fill")
                        .font(.dock(.caption))
                        .foregroundColor(.orange)
                }
            } header: {
                Text("接替原生 Dock")
            } footer: {
                Text("开启前会自动备份系统原有的 Dock 自动隐藏与延迟设置；关闭或退出时精准还原。")
            }

            Section {
                HStack(spacing: 12) {
                    Image(systemName: accessibility.isTrusted ? "checkmark.shield.fill" : "hand.raised.fill")
                        .font(.dock(.title))
                        .foregroundStyle(accessibility.isTrusted ? Color.green : Color.orange)
                        .frame(width: 30)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("辅助功能")
                            .font(.dock(.body, .semibold))
                        Text("用于在右键菜单中列出并切换窗口、恢复最小化的窗口、点击托盘图标弹出菜单栏菜单，以及打字时收起 Dock。")
                            .font(.dock(.caption))
                            .foregroundColor(.secondary)
                    }

                    Spacer()

                    if accessibility.isTrusted {
                        Text("已授权")
                            .font(.dock(.body, .medium))
                            .foregroundColor(.secondary)
                    } else {
                        Button("授权…") {
                            accessibility.requestTrust()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }
                .padding(.vertical, 4)

                HStack(spacing: 12) {
                    Image(systemName: previews.isCaptureAuthorized ? "checkmark.shield.fill" : "rectangle.dashed.badge.record")
                        .font(.dock(.title))
                        .foregroundStyle(previews.isCaptureAuthorized ? Color.green : Color.orange)
                        .frame(width: 30)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("屏幕录制")
                            .font(.dock(.body, .semibold))
                        Text(previews.isCaptureAuthorized || !hasRequestedCapture
                             ? "只用来生成窗口预览缩略图，画面不会离开这台 Mac。"
                             : "在系统设置中打开 OrbDock 的开关后，点右侧“重新启动”让授权生效。")
                            .font(.dock(.caption))
                            .foregroundColor(.secondary)
                    }

                    Spacer()

                    if previews.isCaptureAuthorized {
                        Text("已授权")
                            .font(.dock(.body, .medium))
                            .foregroundColor(.secondary)
                    } else if hasRequestedCapture {
                        Button("重新启动") {
                            AppRelauncher.relaunch()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    } else {
                        Button("授权…") {
                            hasRequestedCapture = true
                            previews.requestCaptureAccess()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }
                .padding(.vertical, 4)

                HStack {
                    Text("权限状态没有刷新，或者功能还没生效？")
                        .font(.dock(.caption))
                        .foregroundColor(.secondary)
                    Spacer()
                    Button("重新启动 OrbDock") {
                        AppRelauncher.relaunch()
                    }
                    .buttonStyle(.link)
                    .font(.dock(.caption))
                }
            } header: {
                Text("权限")
            } footer: {
                Text("第一次显示“下载”堆栈时，macOS 会询问是否允许 OrbDock 访问“下载”文件夹；第一次清倒废纸篓时，会询问是否允许 OrbDock 控制“访达”。")
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }

    // MARK: - About

    private var aboutView: some View {
        VStack(spacing: 18) {
            Spacer(minLength: 4)

            if let icon = NSApp.applicationIconImage {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: 84, height: 84)
                    .shadow(color: .black.opacity(0.14), radius: 14, y: 6)
            }

            VStack(spacing: 4) {
                Text("OrbDock")
                    .font(.dock(.title, .bold))
                Text("版本 \(updater.currentVersion) · 液态玻璃 Dock，原生 Dock 的升级替代")
                    .font(.dock(.body))
                    .foregroundColor(.secondary)
            }

            Form {
                Section("软件更新") {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(updateStatusTitle)
                                .font(.dock(.body, .medium))
                            if let sub = updateStatusSubtitle {
                                Text(sub)
                                    .font(.dock(.caption))
                                    .foregroundColor(.secondary)
                            }
                        }

                        Spacer()

                        updateActionButton
                    }

                    if case .downloading(_, let progress) = updater.state {
                        ProgressView(value: progress)
                            .progressViewStyle(.linear)
                    }

                    Toggle("启动时自动检查更新", isOn: $updater.autoCheckEnabled)

                    LabeledContent("开源仓库") {
                        Link("github.com/\(UpdateManager.repoOwner)/\(UpdateManager.repoName)", destination: UpdateManager.releasesPageURL)
                            .font(.dock(.body))
                    }
                }

                Section("操作速查") {
                    LabeledContent("唤出 Dock") { shortcutCap("推压屏幕边缘") }
                    LabeledContent("窗口预览") { shortcutCap("在运行中的应用上停留") }
                    LabeledContent("显示 / 收起 Dock") { shortcutCap(settings.hotkeyOption.displayName) }
                    LabeledContent("用键盘选择") { shortcutCap("唤出后按 ← → 或输入名称，回车打开") }
                    LabeledContent("调整顺序 / 移除") { shortcutCap("拖动图标 / 拖出 Dock") }
                    LabeledContent("用某个应用打开文件") { shortcutCap("把文件拖到图标上") }
                    LabeledContent("在访达中显示") { shortcutCap("⌘ + 点击") }
                    LabeledContent("隐藏应用") { shortcutCap("⌥ + 点击") }
                    LabeledContent("窗口列表与选项") { shortcutCap("右键 / 双指轻点") }
                    LabeledContent("强制退出") { shortcutCap("右键菜单中按住 ⌥") }
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
        }
    }

    private var updateStatusTitle: String {
        switch updater.state {
        case .idle:
            return "当前版本 v\(updater.currentVersion)"
        case .checking:
            return "正在检查 GitHub Releases…"
        case .upToDate:
            return "已是最新版本 (v\(updater.currentVersion))"
        case .available(let version, _, _, _, _):
            return "发现新版本 v\(version)"
        case .downloading(let version, let progress):
            return "正在下载 v\(version)（\(Int(progress * 100))%）"
        case .installing(let version):
            return "正在安装 v\(version) 并重启…"
        case .failed:
            return "更新检查未完成"
        }
    }

    private var updateStatusSubtitle: String? {
        switch updater.state {
        case .idle:
            return "支持一键从 GitHub Releases 下载并自动替换更新"
        case .available(_, let notes, _, _, _):
            return notes
        case .failed(let msg):
            return msg
        default:
            return nil
        }
    }

    @ViewBuilder
    private var updateActionButton: some View {
        switch updater.state {
        case .checking, .downloading, .installing:
            ProgressView()
                .controlSize(.small)
        case .available:
            Button("下载并安装") {
                updater.startDownloadAndInstall()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        default:
            Button("检查更新") {
                updater.checkForUpdates(userInitiated: true)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
    }

    // MARK: - Helpers

    private func chooseFolderStacks() {
        NSApp.activate()
        let panel = NSOpenPanel()
        panel.title = "选择要放进 Dock 的文件夹"
        panel.prompt = "添加"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.treatsFilePackagesAsDirectories = false
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            let path = url.standardizedFileURL.path
            if !settings.folderStacks.contains(path) {
                settings.folderStacks.append(path)
            }
        }
    }

    private func permissionHint(_ text: String, action: @escaping () -> Void) -> some View {
        HStack {
            Label(text, systemImage: "exclamationmark.circle.fill")
                .font(.dock(.caption))
                .foregroundColor(.orange)
            Spacer()
            Button("授权…", action: action)
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
    }

    private func shortcutCap(_ text: String) -> some View {
        Text(text)
            .font(.dock(.caption, .medium))
            .foregroundColor(.primary)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(0.06))
            )
    }

    private func itemStatusSubtitle(_ item: DockItem) -> String {
        if item.isActive { return "当前使用中" }
        if item.isRunning {
            return item.isBackgroundOnly ? "后台 / 菜单栏运行中" : "运行中"
        }
        return "未启动"
    }

    private func displayName(forAppID id: String) -> String {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        }
        return URL(fileURLWithPath: id).deletingPathExtension().lastPathComponent
    }

    private func syncLoginItemStatus() {
        let status = SMAppService.mainApp.status
        launchAtLogin = (status == .enabled)
        loginRequiresApproval = (status == .requiresApproval)
    }

    private func toggleLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            syncLoginItemStatus()
            if loginRequiresApproval {
                loginStatusNote = "已在系统登记开机自启，请点击上方按钮在「系统设置 → 登录项」中允许 OrbDock。"
            } else {
                loginStatusNote = launchAtLogin ? "已开启开机自启（建议将 OrbDock.app 拖入「应用程序」文件夹）。" : nil
            }
        } catch {
            syncLoginItemStatus()
            loginStatusNote = "请先将 OrbDock.app 拖入「应用程序」文件夹后再开启开机自启。"
        }
    }
}

/// Lets the app open Preferences on a specific tab (e.g. permissions on first launch).
final class PreferencesNavigation: ObservableObject {
    @Published var selectedTab: PreferencesTab = .appearance
}

/// Clean native behind-window translucent backdrop for the Preferences window.
struct VisualEffectWindowBackdrop: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .windowBackground
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}
