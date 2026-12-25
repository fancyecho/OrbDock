import ServiceManagement
import SwiftUI

/// How OrbDock fits into the system: standing in for the native Dock, starting up, permissions.
struct SystemPage: View {
    @ObservedObject private var settings = OrbDockSettings.shared
    @ObservedObject private var systemDock = SystemDockManager.shared
    @ObservedObject private var accessibility = AccessibilityService.shared
    @ObservedObject private var previews = WindowPreviewService.shared

    @State private var loginItem = SMAppService.mainApp.status
    @State private var loginItemFailed = false
    @State private var hasRequestedCapture = false

    var body: some View {
        PreferencesForm {
            nativeDock
            startup
            permissions
        }
        .onAppear { loginItem = SMAppService.mainApp.status }
    }

    // MARK: Native Dock

    private var nativeDock: some View {
        Section {
            FeatureToggle(
                title: "隐藏原生 Dock",
                detail: "推屏幕边缘、应用请求注意、按 F3 时，出现的都是 OrbDock",
                symbol: "dock.rectangle",
                isOn: Binding(get: { systemDock.isSystemDockHidden }, set: systemDock.setSystemDockHidden)
            )
            .disabled(systemDock.isBusy)

            SettingRow(title: "退出时恢复原生 Dock") {
                Toggle("退出时恢复原生 Dock", isOn: $settings.restoreSystemDockOnQuit)
            }
            .padding(.leading, RowIcon.size + 11)

            if let error = systemDock.lastErrorMessage {
                RowNotice(text: error)
            }
        } header: {
            Text("接替原生 Dock")
        } footer: {
            Footnote("隐藏前会记下它原来的位置、大小和各项设置，恢复时原样还给你。")
        }
    }

    // MARK: Startup

    private var startup: some View {
        Section("启动") {
            FeatureToggle(
                title: "登录时启动", detail: "开机后 Dock 就在那里",
                symbol: "power",
                isOn: Binding(get: { loginItem == .enabled }, set: setLaunchesAtLogin)
            )
            if loginItem == .requiresApproval {
                RowNotice(
                    text: "还差一步：在系统设置的“登录项”里允许 OrbDock。", actionTitle: "打开系统设置",
                    action: SMAppService.openSystemSettingsLoginItems
                )
            } else if loginItemFailed {
                RowNotice(text: "没有设置成功。请先把 OrbDock 放进“应用程序”文件夹再试。")
            }
        }
    }

    private func setLaunchesAtLogin(_ launches: Bool) {
        do {
            if launches {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            loginItemFailed = false
        } catch {
            loginItemFailed = true
        }
        loginItem = SMAppService.mainApp.status
    }

    // MARK: Permissions

    private var permissions: some View {
        Section {
            PermissionRow(
                title: "辅助功能",
                detail: "切换和恢复窗口、弹出菜单栏应用的菜单、显示未读角标、打字时收起",
                symbol: "accessibility", isGranted: accessibility.isTrusted,
                actionTitle: "授权…", action: accessibility.requestTrust
            )
            PermissionRow(
                title: "屏幕录制",
                detail: hasRequestedCapture && !previews.isCaptureAuthorized
                    ? "在系统设置里打开 OrbDock 的开关后，重新启动一次就会生效"
                    : "只用来画窗口预览，画面不会离开这台 Mac",
                symbol: "rectangle.dashed.badge.record", isGranted: previews.isCaptureAuthorized,
                actionTitle: hasRequestedCapture ? "重新启动" : "授权…"
            ) {
                if hasRequestedCapture {
                    AppRelauncher.relaunch()
                } else {
                    hasRequestedCapture = true
                    previews.requestCaptureAccess()
                }
            }
        } header: {
            Text("权限")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Footnote("第一次打开“下载”堆栈或清倒废纸篓时，macOS 还会各询问一次。")
                Button("已经授权却没有生效？重新启动 OrbDock", action: AppRelauncher.relaunch)
                    .buttonStyle(.link)
                    .font(.dock(.caption))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct PermissionRow: View {
    let title: String
    let detail: String
    let symbol: String
    let isGranted: Bool
    let actionTitle: String
    let action: () -> Void

    var body: some View {
        HStack(spacing: 11) {
            RowIcon(symbol: symbol, tint: isGranted ? .accentColor : nil)
            RowLabel(title: title, detail: detail)
            Spacer(minLength: 16)
            if isGranted {
                HStack(spacing: 5) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(OrbAccents.liveEmerald)
                        .accessibilityHidden(true)
                    Text("已授权")
                        .foregroundStyle(.secondary)
                }
                .font(.dock(.body))
                .fixedSize()
            } else {
                Button(actionTitle, action: action)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(.vertical, 1)
        .animation(.easeOut(duration: 0.2), value: isGranted)
    }
}
