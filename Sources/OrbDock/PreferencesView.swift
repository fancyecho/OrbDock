import AppKit
import ServiceManagement
import SwiftUI

enum PreferencesTab: String, CaseIterable, Identifiable {
    case general = "外观与手感"
    case apps = "应用监控"
    case systemDock = "系统 Dock"
    case about = "关于"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .general: return "sparkles"
        case .apps: return "square.stack.3d.up.fill"
        case .systemDock: return "dock.rectangle"
        case .about: return "info.circle"
        }
    }
}

/// Modern macOS 26 / 27 Native Liquid Glass Preferences UI:
/// - Full-size content window with seamless transparent titlebar (ZERO clunky grey bar or 2014 sidebar slab)
/// - Centered floating Liquid Glass segmented pill navigation (`glassEffect` + matchedGeometryEffect)
/// - Native macOS 26/27 `.formStyle(.grouped)` controls with airy spacing and native glass surfaces
struct PreferencesView: View {
    @ObservedObject var settings = OrbDockSettings.shared
    @ObservedObject var appManager = AppManager.shared
    @ObservedObject var systemDock = SystemDockManager.shared
    @ObservedObject var updater = UpdateManager.shared
    @ObservedObject var hotKeyManager = HotKeyManager.shared

    @State private var selectedTab: PreferencesTab = .general
    @State private var launchAtLogin: Bool = (SMAppService.mainApp.status == .enabled)
    @State private var loginRequiresApproval: Bool = (SMAppService.mainApp.status == .requiresApproval)
    @State private var loginStatusNote: String? = nil
    @State private var showResetPinsConfirmation: Bool = false
    @Namespace private var tabNamespace

    var body: some View {
        VStack(spacing: 0) {
            // Seamless macOS 26/27 Liquid Glass Floating Header Bar (Traffic lights sit cleanly on the left)
            topGlassTabBar
                .padding(.top, 14)
                .padding(.bottom, 10)
                .padding(.horizontal, 20)

            // Main Native Content Area
            Group {
                switch selectedTab {
                case .general:
                    generalForm
                case .apps:
                    appsForm
                case .systemDock:
                    systemDockForm
                case .about:
                    aboutView
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 560, height: 570)
        .background(
            VisualEffectWindowBackdrop()
                .ignoresSafeArea()
        )
        .onAppear {
            appManager.refresh()
            systemDock.syncStateFromSystem()
            syncLoginItemStatus()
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

    // MARK: - macOS 26/27 Floating Liquid Glass Pill Navigation

    private var topGlassTabBar: some View {
        HStack {
            Spacer(minLength: 62) // Clear breathing room for macOS traffic light buttons

            OrbGlassGroup {
                HStack(spacing: 2) {
                    ForEach(PreferencesTab.allCases) { tab in
                        let isSelected = (selectedTab == tab)
                        Button {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                                selectedTab = tab
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: tab.icon)
                                    .font(.system(size: 11.5, weight: .semibold))
                                Text(tab.rawValue)
                                    .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                            }
                            .foregroundColor(isSelected ? .primary : .secondary)
                            .padding(.horizontal, 12)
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
                    }
                }
                .padding(3.5)
                .orbGlass(theme: .systemGlass, in: Capsule(style: .continuous), interactive: false, fallbackCornerRadius: 18)
            }

            Spacer(minLength: 62)
        }
    }

    // MARK: - Tab 1: General & Trackpad Feel (100% Native macOS 26/27 Grouped Form)

    private var generalForm: some View {
        Form {
            Section {
                Picker("展开形态", selection: $settings.layoutMode) {
                    Text("智能自适应（贴边胶囊 · 悬浮镂空环）").tag(LayoutMode.autoAdaptive)
                    Text("始终镂空环形盘").tag(LayoutMode.radial)
                    Text("始终紧凑胶囊条").tag(LayoutMode.compactPill)
                }

                Picker("液态玻璃风格", selection: $settings.appearanceTheme) {
                    ForEach(AppearanceTheme.allCases) { theme in
                        Text(theme.displayName).tag(theme)
                    }
                }
                .pickerStyle(.segmented)

                Picker("平时停靠方式", selection: $settings.restingMode) {
                    Text("自动（靠边胶囊 / 离边圆点）").tag(RestingMode.autoMagnetic)
                    Text("始终悬浮圆点").tag(RestingMode.floatingOrbOnly)
                    Text("平时隐藏（仅快捷键呼出）").tag(RestingMode.hotkeyOnly)
                }

                LabeledContent("收起态不透明度") {
                    HStack(spacing: 10) {
                        Slider(value: $settings.idleOpacity, in: 0.35...1.0, step: 0.05)
                            .frame(width: 150)
                        Text("\(Int(settings.idleOpacity * 100))%")
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundColor(.secondary)
                            .frame(width: 38, alignment: .trailing)
                    }
                }
            } header: {
                Text("外观与停靠")
            }

            Section {
                Picker("唤出触发方式", selection: $settings.triggerMode) {
                    ForEach(TriggerMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }

                if settings.triggerMode == .hoverAndClick {
                    Picker("悬停防误触延迟", selection: $settings.hoverDelayMs) {
                        Text("0ms · 极速无延迟").tag(0)
                        Text("90ms · 轻防误触（推荐）").tag(90)
                        Text("160ms · 中等防误触").tag(160)
                        Text("260ms · 强防误触").tag(260)
                    }
                }

                Picker("随光标呼出快捷键", selection: $settings.hotkeyOption) {
                    ForEach(HotkeyOption.allCases) { option in
                        Text(option.displayName).tag(option)
                    }
                }

                if let hotkeyError = hotKeyManager.registrationError {
                    Label(hotkeyError, systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 11.5))
                        .foregroundColor(.orange)
                }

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
                Text("触控板手感与快捷键")
            } footer: {
                Text(settings.hapticIntensity.descriptionText)
            }

            Section {
                Toggle("淡化未启动的固定应用", isOn: $settings.dimUnlaunchedApps)

                Picker("临时运行区显示上限", selection: $settings.maxVisibleTransient) {
                    Text("最多 3 个（极简）").tag(3)
                    Text("最多 5 个（推荐）").tag(5)
                    Text("最多 8 个").tag(8)
                    Text("不限制").tag(50)
                }

                Toggle("登录时自动启动 OrbDock", isOn: Binding(
                    get: { launchAtLogin },
                    set: { toggleLaunchAtLogin($0) }
                ))

                if loginRequiresApproval {
                    HStack {
                        Label("需要在系统设置「登录项」中批准 OrbDock", systemImage: "exclamationmark.circle.fill")
                            .font(.system(size: 11.5))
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
                Text("行为与启动")
            } footer: {
                if let note = loginStatusNote {
                    Text(note)
                } else {
                    Text("未启动应用会自动轻微降饱和，让正在运行和后台活跃的应用一眼跳出来。")
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }

    // MARK: - Tab 2: Apps & Background Monitor

    private var appsForm: some View {
        Form {
            Section {
                ForEach(appManager.pinnedItems) { item in
                    HStack(spacing: 10) {
                        Image(nsImage: item.icon)
                            .resizable()
                            .frame(width: 24, height: 24)

                        VStack(alignment: .leading, spacing: 1) {
                            Text(item.name)
                                .font(.system(size: 13, weight: .medium))
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(itemStatusColor(item))
                                    .frame(width: 5.5, height: 5.5)
                                Text(itemStatusSubtitle(item))
                                    .font(.system(size: 11))
                                    .foregroundColor(.secondary)
                            }
                        }

                        Spacer()

                        if item.isRunning {
                            Button("退出") {
                                appManager.quitApp(item, force: false)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }

                        Button(role: .destructive) {
                            appManager.togglePin(item)
                        } label: {
                            Image(systemName: "pin.slash")
                        }
                        .buttonStyle(.borderless)
                        .foregroundColor(.secondary)
                        .help("取消固定（退出后不显示）")
                    }
                    .padding(.vertical, 1)
                }
                .onMove { source, destination in
                    appManager.movePinned(fromOffsets: source, toOffset: destination)
                }
            } header: {
                HStack {
                    Text("已固定应用（\(appManager.pinnedItems.count)）· 拖动可排序")
                    Spacer()
                    Button {
                        appManager.promptAndPinApp()
                    } label: {
                        Label("添加应用", systemImage: "plus")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .buttonStyle(.link)
                }
            }

            Section {
                if appManager.userBackgroundItems.isEmpty {
                    Text("当前没有未固定的用户级后台或菜单栏应用正在运行。")
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                } else {
                    ForEach(appManager.userBackgroundItems) { item in
                        HStack(spacing: 10) {
                            Image(nsImage: item.icon)
                                .resizable()
                                .frame(width: 22, height: 22)

                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.name)
                                    .font(.system(size: 13, weight: .medium))
                                HStack(spacing: 4) {
                                    Circle().fill(OrbAccents.liveEmerald).frame(width: 5.5, height: 5.5)
                                    Text("后台 / 菜单栏运行中")
                                        .font(.system(size: 11))
                                        .foregroundColor(OrbAccents.liveEmerald)
                                }
                            }

                            Spacer()

                            Button("固定监控") {
                                appManager.togglePin(item)
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)

                            Button("退出") {
                                appManager.quitApp(item, force: false)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                        .padding(.vertical, 1)
                    }
                }
            } header: {
                Text("检测到的后台 / 菜单栏运行中（\(appManager.userBackgroundItems.count)）")
            } footer: {
                HStack {
                    Button("重新同步系统 Dock 应用") {
                        showResetPinsConfirmation = true
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 11.5))

                    Spacer()

                    Button("刷新状态") {
                        appManager.refresh()
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 11.5))
                }
                .padding(.top, 4)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }

    // MARK: - Tab 3: System Dock Replacement

    private var systemDockForm: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    Image(systemName: systemDock.isSystemDockHidden ? "eye.slash.circle.fill" : "dock.rectangle")
                        .font(.system(size: 28))
                        .foregroundStyle(systemDock.isSystemDockHidden ? OrbAccents.activeCyan : .secondary)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(systemDock.isSystemDockHidden ? "原生 macOS Dock 已彻底隐藏" : "彻底隐藏原生 macOS Dock")
                            .font(.system(size: 13.5, weight: .semibold))
                        Text("开启后光标滑到屏幕底部不会弹出原生 Dock，随时可一键无损还原。")
                            .font(.system(size: 11.5))
                            .foregroundColor(.secondary)
                    }

                    Spacer()

                    if systemDock.isBusy {
                        ProgressView().controlSize(.small)
                    } else {
                        Toggle("", isOn: Binding(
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
                        .font(.system(size: 11.5))
                        .foregroundColor(.orange)
                }
            } header: {
                Text("原生 Dock 接管")
            } footer: {
                Text("开启前会自动备份系统原有的 Dock 自动隐藏与延迟设置；关闭或退出时精准还原，无任何残留。")
            }

            if systemDock.isSystemDockHidden {
                Section {
                    Button("立即恢复原生 macOS Dock") {
                        systemDock.setSystemDockHidden(false)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }

    // MARK: - Tab 4: About (Clean Apple Tahoe Minimal Style)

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
                    .font(.system(size: 22, weight: .bold))
                Text("版本 \(updater.currentVersion) · 液态玻璃自适应悬浮启动器")
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
            }

            Form {
                Section("软件更新") {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(updateStatusTitle)
                                .font(.system(size: 13, weight: .medium))
                            if let sub = updateStatusSubtitle {
                                Text(sub)
                                    .font(.system(size: 11))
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
                            .font(.system(size: 12))
                    }
                }

                Section("快捷操作") {
                    LabeledContent("呼出镂空星环") {
                        shortcutCap(settings.hotkeyOption.displayName)
                    }
                    LabeledContent("调整停靠边缘") {
                        Text("拖动胶囊顶部抓手或星环中心")
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                    }
                    LabeledContent("在访达中显示") {
                        shortcutCap("⌘ + 点击")
                    }
                    LabeledContent("隐藏运行中应用") {
                        shortcutCap("⌥ + 点击")
                    }
                    LabeledContent("固定、排序或退出") {
                        shortcutCap("双指轻点 / 右键")
                    }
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

    private func shortcutCap(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11.5, weight: .medium, design: .monospaced))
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

    private func itemStatusColor(_ item: DockItem) -> Color {
        if item.isActive { return OrbAccents.activeCyan }
        if item.isRunning { return item.isBackgroundOnly ? OrbAccents.liveEmerald : .primary.opacity(0.75) }
        return .secondary.opacity(0.4)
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

/// Clean native behind-window translucent backdrop for modern macOS 26/27 Settings window.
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
