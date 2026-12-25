import SwiftUI

/// How the Dock looks and feels. The Dock itself stays in view at the top, on your own desktop, so
/// whatever is changed further down is seen as it changes.
struct AppearancePage: View {
    @ObservedObject private var settings = OrbDockSettings.shared
    @ObservedObject private var appManager = AppManager.shared

    var body: some View {
        GeometryReader { geometry in
            let toolbar = geometry.safeAreaInsets.top
            VStack(spacing: 0) {
                DockPreview(settings: settings, appManager: appManager, topInset: toolbar)
                    .frame(height: toolbar + DockPreview.height(edge: settings.dockEdge))
                    .clipped()
                    .overlay(alignment: .bottom) {
                        Rectangle().fill(Color.primary.opacity(0.12)).frame(height: 0.5)
                    }
                options
            }
            .ignoresSafeArea(edges: .top)
            .animation(DockMotion.settle, value: settings.dockEdge)
        }
    }

    private var options: some View {
        PreferencesForm {
            Section {
                PictureChoice(
                    title: "玻璃质感", options: AppearanceTheme.allCases, selection: $settings.appearanceTheme,
                    name: \.displayName
                ) { theme in
                    GlassPicture(theme: theme, icons: sampleIcons)
                }
                PictureChoice(
                    title: "图标倒影", options: ReflectionStyle.allCases, selection: $settings.reflectionStyle,
                    name: \.displayName
                ) { style in
                    ReflectionPicture(style: style, icon: sampleIcons.first)
                }
            } footer: {
                if settings.reflectionStyle == .lake {
                    Footnote(settings.dockEdge == .bottom
                        ? "点一下预览里的图标，看湖面荡开涟漪。"
                        : "湖面只在屏幕底部出现，Dock 在两侧时倒影是镜面。")
                }
            }

            Section {
                Picker("位置", selection: $settings.dockEdge) {
                    ForEach(DockEdge.allCases) { Text($0.displayName).tag($0) }
                }
                .pickerStyle(.segmented)

                ValueSlider(
                    title: "图标大小", value: $settings.iconSize, range: OrbDockSettings.iconSizeRange, step: 2,
                    symbol: "app.fill", label: "\(Int(settings.iconSize)) pt"
                )

                Toggle("悬停时放大图标", isOn: $settings.magnifyOnHover.animation(DockMotion.settle))

                if settings.magnifyOnHover {
                    ValueSlider(
                        title: "放大程度", value: $settings.magnification, range: OrbDockSettings.magnificationRange,
                        symbol: "plus.magnifyingglass", label: String(format: "%.2f×", 1 + settings.magnification)
                    )
                }
            } footer: {
                Footnote("应用多到放不下时，图标会自动缩小。")
            }

            Section {
                Picker("触控板触感", selection: $settings.hapticIntensity) {
                    ForEach(HapticIntensity.allCases) { Text($0.displayName).tag($0) }
                }
                .pickerStyle(.segmented)
                .onChange(of: settings.hapticIntensity) { _, level in
                    if level != .off { HapticsManager.shared.confirm() }
                }
            } footer: {
                Footnote(settings.hapticIntensity.descriptionText)
            }
        }
    }

    private var sampleIcons: [NSImage] { appManager.pinnedItems.prefix(3).map(\.icon) }
}

/// A corner of the desktop with a short bar of the glass in question.
private struct GlassPicture: View {
    let theme: AppearanceTheme
    let icons: [NSImage]

    var body: some View {
        ZStack {
            DesktopBackdrop()
            HStack(spacing: 7) {
                ForEach(Array(icons.enumerated()), id: \.offset) { _, icon in
                    IconImage(image: icon, size: 28)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 42)
            .background {
                OrbGlassGroup {
                    Color.clear.orbGlass(theme: theme, in: DockBarShape(), fallbackCornerRadius: 17, crystalWhenClear: true)
                }
            }
            .applyOrbColorScheme(theme)
        }
    }
}

/// One icon close up at the waterline: nothing under it, its mirror image, or its image on water.
private struct ReflectionPicture: View {
    let style: ReflectionStyle
    let icon: NSImage?

    private static let iconSize: CGFloat = 46
    /// Where the icon's artwork meets its reflection, from the top.
    private static let waterline: CGFloat = 46

    var body: some View {
        DesktopBackdrop()
            .scaleEffect(1.3)
            .blur(radius: 22)
            .overlay(alignment: .top) { scene }
            .compositingGroup()
    }

    private var scene: some View {
        ZStack(alignment: .top) {
            if style != .off {
                LinearGradient(colors: [.white.opacity(0.20), .white.opacity(0.04)], startPoint: .top, endPoint: .bottom)
                    .padding(.top, Self.waterline)
            }
            if let icon {
                let inset = Self.iconSize * ReflectionGeometry.iconInset
                if style != .off { reflection(of: icon).padding(.top, Self.waterline - inset) }
                if style == .lake { ripples }
                IconImage(image: icon, size: Self.iconSize)
                    .padding(.top, Self.waterline - Self.iconSize + inset)
            }
        }
    }

    private func reflection(of icon: NSImage) -> some View {
        IconImage(image: icon, size: Self.iconSize)
            .scaleEffect(x: 1, y: -1)
            .blur(radius: style == .lake ? 1.6 : 0.3)
            .opacity(style == .lake ? 0.75 : 0.62)
            .mask {
                LinearGradient(colors: [.black, .black.opacity(0)], startPoint: .top, endPoint: .init(x: 0.5, y: 0.72))
            }
    }

    /// Rings spreading from where the icon touches the water.
    private var ripples: some View {
        ZStack {
            ForEach(0..<3) { ring in
                Ellipse()
                    .stroke(.white.opacity(0.55 - Double(ring) * 0.16), lineWidth: 1)
                    .frame(width: 58 + CGFloat(ring) * 34, height: 9 + CGFloat(ring) * 8)
            }
        }
        .frame(height: 0)
        .padding(.top, Self.waterline + 5)
    }
}
