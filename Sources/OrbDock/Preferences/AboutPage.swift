import SwiftUI

/// OrbDock itself: its version, whether there is a newer one, and what the Dock answers to.
struct AboutPage: View {
    @ObservedObject var updater: UpdateManager
    @ObservedObject private var settings = OrbDockSettings.shared

    var body: some View {
        PreferencesForm {
            Section {
                UpdateRow(updater: updater)
                Toggle("自动检查更新", isOn: $updater.autoCheckEnabled)
                LabeledContent("源代码") {
                    Link("github.com/\(UpdateManager.repoOwner)/\(UpdateManager.repoName)", destination: UpdateManager.repositoryURL)
                }
            } header: {
                masthead
            }

            Section("唤出与选择") {
                LabeledContent("唤出 Dock") { KeyCaps("推屏幕边缘") }
                LabeledContent("显示 / 收起，并用键盘选择") { KeyCaps(settings.hotkeyOption.keyCaps) }
                LabeledContent("移动选择") { KeyCaps("←", "→") }
                LabeledContent("按名称跳转") { KeyCaps("直接输入") }
                LabeledContent("打开选中的") { KeyCaps("↩") }
            }

            Section("在图标上") {
                LabeledContent("看它的窗口") { KeyCaps("鼠标停留") }
                LabeledContent("窗口列表与更多选项") { KeyCaps("右键") }
                LabeledContent("在访达中显示") { KeyCaps("⌘", "点击") }
                LabeledContent("隐藏应用") { KeyCaps("⌥", "点击") }
                LabeledContent("强制退出") { KeyCaps("右键", "⌥") }
            }

            Section("拖动") {
                LabeledContent("调整顺序") { KeyCaps("沿 Dock 拖动图标") }
                LabeledContent("移除") { KeyCaps("拖出 Dock") }
                LabeledContent("用某个应用打开文件") { KeyCaps("把文件拖到图标上") }
            }
        }
    }

    private var masthead: some View {
        VStack(spacing: 0) {
            let icon = NSApp.applicationIconImage ?? NSImage()
            IconImage(image: icon, size: 104)
                .background {
                    // The icon's own colours, let loose behind it.
                    IconImage(image: icon, size: 104)
                        .scaleEffect(1.5)
                        .blur(radius: 46)
                        .opacity(0.5)
                }
                .accessibilityHidden(true)
            Text("OrbDock")
                .font(.dock(.title, .bold))
                .foregroundStyle(.primary)
                .padding(.top, 12)
            Text("用液态玻璃做的 Dock")
                .font(.dock(.body))
                .foregroundStyle(.secondary)
                .padding(.top, 3)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 14)
        .padding(.bottom, 26)
    }
}
