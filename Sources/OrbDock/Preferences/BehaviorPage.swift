import SwiftUI

/// When the Dock comes and goes.
struct BehaviorPage: View {
    @ObservedObject private var settings = OrbDockSettings.shared
    @ObservedObject private var appManager = AppManager.shared
    @ObservedObject private var hotKeys = HotKeyManager.shared
    @ObservedObject private var accessibility = AccessibilityService.shared

    var body: some View {
        PreferencesForm {
            Section {
                PictureChoice(
                    title: "显示方式", options: VisibilityPolicy.allCases, selection: $settings.visibilityPolicy,
                    height: 124, name: \.displayName
                ) { policy in
                    PolicyPicture(
                        policy: policy, edge: settings.dockEdge, icons: appManager.pinnedItems.prefix(5).map(\.icon),
                        isSelected: settings.visibilityPolicy == policy
                    )
                }
            } footer: {
                Footnote(settings.visibilityPolicy.detail)
            }

            if settings.visibilityPolicy != .alwaysShow {
                Section("唤出与收起") {
                    SettingRow(title: "唤出", detail: settings.revealSensitivity.detail) {
                        Picker("唤出", selection: $settings.revealSensitivity) {
                            ForEach(RevealSensitivity.allCases) { Text($0.shortName).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .fixedSize()
                    }
                    SettingRow(title: "离开后停留", detail: settings.lingerDuration.detail) {
                        Picker("离开后停留", selection: $settings.lingerDuration) {
                            ForEach(LingerDuration.allCases) { Text($0.shortName).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .fixedSize()
                    }
                    SettingRow(title: "边缘提示条", detail: "Dock 隐藏时，在它会出现的地方留一道细光") {
                        Toggle("边缘提示条", isOn: $settings.showEdgeHint)
                    }
                    SettingRow(title: "打字时收起", detail: "在其他应用里开始打字，Dock 立即让开") {
                        Toggle("打字时收起", isOn: $settings.hideOnTyping)
                    }
                    if settings.hideOnTyping, !accessibility.isTrusted {
                        RowNotice(text: "需要辅助功能权限才能感知打字。", actionTitle: "授权…", action: accessibility.requestTrust)
                    }
                }
            }

            Section("快捷键") {
                SettingRow(title: "显示 / 收起 Dock", detail: "唤出后可以直接用键盘选择应用") {
                    Picker("显示 / 收起 Dock", selection: $settings.hotkeyOption) {
                        ForEach(HotkeyOption.allCases) { Text($0.displayName).tag($0) }
                    }
                    .fixedSize()
                }
                if let error = hotKeys.registrationError {
                    RowNotice(text: error)
                }
            }
        }
        .animation(DockMotion.settle, value: settings.visibilityPolicy)
    }
}

// MARK: - Pictures

/// A little screen acting out what a policy does: the pointer fetches the Dock, or a window makes it
/// step aside. It plays while it is the chosen one or under the pointer, and otherwise holds still.
private struct PolicyPicture: View {
    let policy: VisibilityPolicy
    let edge: DockEdge
    let icons: [NSImage]
    let isSelected: Bool

    @State private var isHovered = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if (isSelected || isHovered), !reduceMotion, policy.scenes.count > 1 {
                PhaseAnimator(policy.scenes) { screen($0) } animation: { $0.arrival }
            } else {
                screen(policy.still)
            }
        }
        .onHover { isHovered = $0 }
    }

    private func screen(_ scene: PolicyScene) -> some View {
        GeometryReader { geometry in
            let stage = PolicyStage(size: geometry.size, edge: edge)
            ZStack {
                DesktopBackdrop()
                window
                    .frame(width: stage.window.width, height: stage.window.height)
                    .position(stage.windowCenter(isOverDock: scene.windowIsOverDock))
                dock
                    .position(stage.dockCenter(isShown: scene.dockIsShown))
                Image(systemName: "cursorarrow")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.55), radius: 1.5, y: 0.5)
                    .position(stage.pointer(isAtEdge: scene.pointerIsAtEdge))
                    .opacity(policy == .autoHide ? 1 : 0)
            }
        }
        .accessibilityHidden(true)
    }

    private var window: some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(colorScheme == .dark ? Color(white: 0.2) : .white)
            .overlay(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 2.5) {
                        ForEach([Color.red, .yellow, .green], id: \.self) { Circle().fill($0).frame(width: 4, height: 4) }
                    }
                    .padding(.bottom, 1)
                    ForEach([0.72, 0.86, 0.5], id: \.self) { line in
                        Capsule().fill(Color.primary.opacity(0.14)).frame(width: 74 * line, height: 3)
                    }
                }
                .padding(6)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5)
            }
            .shadow(color: .black.opacity(0.3), radius: 6, y: 3)
    }

    private var dock: some View {
        let tiles = ForEach(Array(icons.enumerated()), id: \.offset) { _, icon in
            IconImage(image: icon, size: PolicyStage.iconSize)
        }
        return Group {
            if edge.isVertical { VStack(spacing: 1.5) { tiles } } else { HStack(spacing: 1.5) { tiles } }
        }
        .padding(edge.isVertical ? .vertical : .horizontal, 3)
        .frame(width: edge.isVertical ? PolicyStage.dockThickness : nil, height: edge.isVertical ? nil : PolicyStage.dockThickness)
        .background(.ultraThinMaterial, in: .rect(cornerRadius: 6.5, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 6.5, style: .continuous).strokeBorder(.white.opacity(0.35), lineWidth: 0.5) }
        .fixedSize()
    }
}

/// One moment of a `PolicyPicture`.
private struct PolicyScene: Equatable {
    var dockIsShown: Bool
    var pointerIsAtEdge = false
    var windowIsOverDock = false
    /// How long the moment before it is held.
    var after: TimeInterval = 0.8

    var arrival: Animation { .spring(response: 0.45, dampingFraction: 0.86).delay(after) }
}

private extension VisibilityPolicy {
    var scenes: [PolicyScene] {
        switch self {
        case .autoHide:
            return [
                PolicyScene(dockIsShown: false, after: 0.9),
                PolicyScene(dockIsShown: false, pointerIsAtEdge: true, after: 0.9),
                PolicyScene(dockIsShown: true, pointerIsAtEdge: true, after: 0.1),
                PolicyScene(dockIsShown: true, after: 1.1),
            ]
        case .smartHide:
            return [
                PolicyScene(dockIsShown: true, after: 0.5),
                PolicyScene(dockIsShown: true, windowIsOverDock: true, after: 1.3),
                PolicyScene(dockIsShown: false, windowIsOverDock: true, after: 0.05),
                PolicyScene(dockIsShown: false, after: 1.3),
            ]
        case .alwaysShow:
            return [still]
        }
    }

    /// The moment that says the most by itself.
    var still: PolicyScene {
        switch self {
        case .autoHide: return PolicyScene(dockIsShown: false, pointerIsAtEdge: true)
        case .smartHide, .alwaysShow: return PolicyScene(dockIsShown: true)
        }
    }
}

/// Where things stand on the little screen, for a Dock on any edge.
private struct PolicyStage {
    let size: CGSize
    let edge: DockEdge

    static let iconSize: CGFloat = 14
    static let dockThickness: CGFloat = 19
    private static let gap: CGFloat = 4

    var window: CGSize { CGSize(width: size.width * 0.52, height: size.height * 0.5) }

    func dockCenter(isShown: Bool) -> CGPoint {
        along(edge, inset: isShown ? Self.gap + Self.dockThickness / 2 : -Self.dockThickness)
    }

    func pointer(isAtEdge: Bool) -> CGPoint {
        guard !isAtEdge else {
            let point = along(edge, inset: 5)
            return CGPoint(x: point.x + (edge.isVertical ? 0 : 12), y: point.y + (edge.isVertical ? 10 : 2))
        }
        return CGPoint(x: size.width * 0.72, y: size.height * 0.36)
    }

    /// Resting clear of the Dock, or pulled across the place where it is.
    func windowCenter(isOverDock: Bool) -> CGPoint {
        let extent = edge.isVertical ? window.width : window.height
        return along(edge, inset: extent / 2 + (isOverDock ? 4 : 34))
    }

    private func along(_ edge: DockEdge, inset: CGFloat) -> CGPoint {
        switch edge {
        case .bottom: return CGPoint(x: size.width / 2, y: size.height - inset)
        case .left: return CGPoint(x: inset, y: size.height / 2)
        case .right: return CGPoint(x: size.width - inset, y: size.height / 2)
        }
    }
}
