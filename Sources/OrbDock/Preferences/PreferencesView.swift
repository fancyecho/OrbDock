import AppKit
import Combine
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

    /// ⌘1 to ⌘5, in order.
    var shortcut: KeyEquivalent {
        KeyEquivalent(Character("\((Self.allCases.firstIndex(of: self) ?? 0) + 1)"))
    }
}

/// Lets the app open Preferences on a specific tab (e.g. permissions on first launch).
final class PreferencesNavigation: ObservableObject {
    @Published var selectedTab: PreferencesTab = .appearance
}

/// The preferences window: glass tabs in its toolbar, and the page they stand over.
enum PreferencesWindow {
    static let width: CGFloat = 700
    static let height: CGFloat = 690
    static let minHeight: CGFloat = 520

    static func make(navigation: PreferencesNavigation, updater: UpdateManager = .shared) -> NSWindow {
        let hosting = NSHostingController(rootView: PreferencesView(navigation: navigation, updater: updater))
        hosting.sceneBridgingOptions = [.toolbars]
        let window = NSWindow(contentViewController: hosting)
        window.title = "OrbDock"
        window.styleMask = [.titled, .closable, .resizable, .fullSizeContentView]
        window.toolbarStyle = .unified
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.titlebarSeparatorStyle = .none
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: width, height: height))
        window.center()
        return window
    }
}

struct PreferencesView: View {
    @ObservedObject var navigation: PreferencesNavigation
    @ObservedObject var updater: UpdateManager
    @ObservedObject private var accessibility = AccessibilityService.shared
    @ObservedObject private var previews = WindowPreviewService.shared

    /// Picks up permissions granted in System Settings while this window stays open.
    private let permissionPoll = Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()

    var body: some View {
        page
            .id(navigation.selectedTab)
            .transition(.opacity)
            .frame(width: PreferencesWindow.width)
            .frame(minHeight: PreferencesWindow.minHeight, maxHeight: .infinity)
            .background { WindowBackdrop().ignoresSafeArea() }
            .toolbar {
                if #available(macOS 26.0, *) {
                    ToolbarItem(placement: .principal) { tabs }
                        .sharedBackgroundVisibility(.hidden)
                } else {
                    ToolbarItem(placement: .principal) { tabs }
                }
            }
            .sheet(isPresented: $updater.isShowingRelease) { ReleaseSheet(updater: updater) }
            .onAppear {
                AppManager.shared.refresh()
                SystemDockManager.shared.syncStateFromSystem()
                refreshPermissions()
            }
            .onReceive(permissionPoll) { _ in refreshPermissions() }
    }

    private var tabs: some View {
        PreferencesTabs(selection: $navigation.selectedTab, highlighted: updater.availableVersion == nil ? nil : .about)
    }

    @ViewBuilder
    private var page: some View {
        switch navigation.selectedTab {
        case .appearance: AppearancePage()
        case .behavior: BehaviorPage()
        case .content: ContentPage()
        case .system: SystemPage()
        case .about: AboutPage(updater: updater)
        }
    }

    private func refreshPermissions() {
        accessibility.refreshTrust()
        previews.refreshAuthorization()
    }
}

/// The tabs, on one pill of glass over whatever the page has at its top.
private struct PreferencesTabs: View {
    @Binding var selection: PreferencesTab
    /// A tab with something new on it, marked with a dot.
    let highlighted: PreferencesTab?

    @Namespace private var namespace

    var body: some View {
        OrbGlassGroup {
            HStack(spacing: 2) {
                ForEach(PreferencesTab.allCases, content: tab)
            }
            .padding(3.5)
            .orbGlass(theme: .systemGlass, in: Capsule(style: .continuous), fallbackCornerRadius: 18)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("偏好设置页面")
    }

    private func tab(_ tab: PreferencesTab) -> some View {
        let isSelected = selection == tab
        return Button {
            withAnimation(DockMotion.settle) { selection = tab }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: tab.icon)
                    .font(.dock(.caption, .semibold))
                    .frame(width: 15)
                // As wide as it is when selected, so the others stay put as the weight changes.
                ZStack {
                    Text(tab.rawValue).fontWeight(.semibold).hidden()
                    Text(tab.rawValue).fontWeight(isSelected ? .semibold : .medium)
                }
                .font(.dock(.body))
            }
            .foregroundStyle(.primary)
            .opacity(isSelected ? 1 : 0.72)
            .padding(.horizontal, 11)
            .frame(height: 29)
            .background {
                if isSelected {
                    Capsule(style: .continuous)
                        .fill(Color.primary.opacity(0.11))
                        .matchedGeometryEffect(id: "selection", in: namespace)
                }
            }
            .overlay(alignment: .topTrailing) {
                if highlighted == tab {
                    Circle()
                        .fill(Color.accentColor)
                        .frame(width: 6, height: 6)
                        .offset(x: -7, y: 6)
                        .accessibilityLabel("有新版本")
                }
            }
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .keyboardShortcut(tab.shortcut, modifiers: .command)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// The window's own ground: the desktop's colours, barely.
private struct WindowBackdrop: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .windowBackground
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}
