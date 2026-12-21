import AppKit
import SwiftUI

// MARK: - Native macOS 26/27 Liquid Glass Helpers (with macOS 14–15 Fallback)

struct FallbackVisualEffect: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .hudWindow
    var cornerRadius: CGFloat = 0

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = .behindWindow
        view.state = .active
        view.wantsLayer = true
        view.layer?.cornerRadius = cornerRadius
        view.layer?.masksToBounds = true
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.state = .active
        nsView.layer?.cornerRadius = cornerRadius
    }
}

struct OrbGlassModifier<S: InsettableShape>: ViewModifier {
    let theme: AppearanceTheme
    let shape: S
    let interactive: Bool
    let fallbackCornerRadius: CGFloat
    var glassID: String? = nil
    var namespace: Namespace.ID? = nil
    /// Draw "晶莹通透" as see-through crystal (the Dock bar) rather than glass. Surfaces that
    /// carry text keep frosted glass so they stay legible over any wallpaper.
    var crystalWhenClear = false

    @ObservedObject private var settings = OrbDockSettings.shared
    @Environment(\.colorScheme) private var colorScheme

    @ViewBuilder
    func body(content: Content) -> some View {
        if theme == .clearGlass && crystalWhenClear {
            if #available(macOS 26.0, *), ClearDockGlassView.isSupported {
                content
                    .background { ClearDockGlass() }
                    .overlay {
                        if settings.softenGlassRim {
                            rimSoftener
                        }
                    }
            } else {
                content.background {
                    CrystalGlass(shape: shape, softRim: settings.softenGlassRim)
                }
            }
        } else if #available(macOS 26.0, *) {
            Group {
                if let glassID, let namespace {
                    // Shapes sharing an ID inside one GlassEffectContainer morph into each other.
                    content
                        .glassEffect(resolvedGlass, in: shape)
                        .glassEffectID(glassID, in: namespace)
                } else {
                    content
                        .glassEffect(resolvedGlass, in: shape)
                }
            }
            .overlay {
                if settings.softenGlassRim {
                    rimSoftener
                }
            }
        } else {
            content
                .background(
                    ZStack {
                        FallbackVisualEffect(
                            material: theme == .darkGlass ? .hudWindow : .popover,
                            cornerRadius: fallbackCornerRadius
                        )
                        shape
                            .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.75)
                    }
                )
        }
    }

    /// Liquid Glass offers no control over its specular strength, so a hairline of shade along
    /// the inside of the edge — strongest at the top, where the highlight is brightest — takes
    /// the glare off without hiding the glass.
    ///
    /// It must stay no wider than the highlight itself: anything wider reads as a grey outline,
    /// which on a panel the size of a stack looks like a thick frame.
    private var rimSoftener: some View {
        let isDark = colorScheme == .dark || theme == .darkGlass
        let top = isDark ? 0.26 : 0.07
        let bottom = isDark ? 0.10 : 0.02
        return shape
            .strokeBorder(
                LinearGradient(
                    colors: [Color.black.opacity(top), Color.black.opacity(bottom)],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                lineWidth: 0.8
            )
            .allowsHitTesting(false)
    }

    @available(macOS 26.0, *)
    private var resolvedGlass: Glass {
        let base: Glass
        switch theme {
        case .systemGlass:
            base = .regular
        case .clearGlass:
            // In OrbDock's transparent panels `.clear` renders as a flat grey frost (see
            // CrystalGlass); the regular glass reads better on the surfaces that carry text.
            base = .regular
        case .darkGlass:
            base = .regular.tint(Color.black.opacity(0.36))
        }
        return interactive ? base.interactive() : base
    }
}

extension View {
    func orbGlass<S: InsettableShape>(
        theme: AppearanceTheme,
        in shape: S,
        interactive: Bool = false,
        fallbackCornerRadius: CGFloat = 24,
        morphID: String? = nil,
        in namespace: Namespace.ID? = nil,
        crystalWhenClear: Bool = false
    ) -> some View {
        modifier(OrbGlassModifier(
            theme: theme,
            shape: shape,
            interactive: interactive,
            fallbackCornerRadius: fallbackCornerRadius,
            glassID: morphID,
            namespace: namespace,
            crystalWhenClear: crystalWhenClear
        ))
    }

    @ViewBuilder
    func applyOrbColorScheme(_ theme: AppearanceTheme) -> some View {
        if theme == .darkGlass {
            self.environment(\.colorScheme, .dark)
        } else {
            self
        }
    }
}

// MARK: - Clear Dock Glass

/// "晶莹通透" for the Dock bar: the system's own clear Liquid Glass, tuned to see through.
///
/// In a transparent window like OrbDock's panel, clear glass comes out as a flat grey frost: its
/// shader blurs what it captures (`inputBlurRadius` 7) and lifts the blacks
/// (`inputFaceColorMatrixBlack` 0.2) from a half-resolution capture. The native Dock instead
/// shows the desktop crisply and only bends it at the rim. This keeps the real glass — its
/// refraction, highlights and edge — and retunes that shader to match: a sharp full-resolution
/// capture, almost no blur, refraction confined to a narrow band at the edge, and a slight lift.
///
/// The parameters belong to a private Core Animation filter (`glassBackground`), so they are set
/// by key path. AppKit recomputes them for every new size (after `layout`, at commit), so the
/// view observes the filter and re-applies its tuning in the same transaction — no frame is ever
/// drawn with the frosted defaults, even mid-animation. If the layer is ever missing, the glass
/// simply keeps the system's own look.
@available(macOS 26.0, *)
final class ClearDockGlassView: NSGlassEffectView {
    static var isSupported: Bool { NSClassFromString("CABackdropLayer") != nil }

    /// Shader overrides, measured against the native Dock on a real wallpaper.
    static func tuning(isDark: Bool) -> [String: Any] {
        [
            "inputBlurRadius": 0.2,
            "inputInnerRefractionAmount": -14,
            "inputInnerRefractionHeight": 9,
            // A touch of lift reads as glass on light wallpapers; in the dark it reads as haze.
            "inputFaceColorMatrixBlack": isDark ? 0.0 : 0.06,
            "inputFaceColorMatrixSaturation": 1.12,
        ]
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        style = .clear
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        style = .clear
    }

    private weak var observedBackdrop: CALayer?
    private var filterObservation: NSKeyValueObservation?
    private var isApplyingTuning = false

    override func layout() {
        super.layout()
        // Same outline as DockBarShape: the radius follows the bar's thickness, so it stays a
        // drop while collapsed and the Dock's bar when open.
        let radius = min(bounds.width, bounds.height) * DockBarShape.radiusRatio
        if abs(cornerRadius - radius) > 0.01 {
            cornerRadius = radius
        }
        applyTuning()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyTuning()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        applyTuning()
    }

    private func applyTuning() {
        guard let layer, !isApplyingTuning else { return }
        isApplyingTuning = true
        defer { isApplyingTuning = false }
        let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let tuning = Self.tuning(isDark: isDark)
        for backdrop in Self.backdropLayers(in: layer) {
            watch(backdrop)
            if (backdrop.value(forKey: "scale") as? NSNumber)?.doubleValue != 1 {
                backdrop.setValue(1.0, forKey: "scale")
            }
            for (key, value) in tuning {
                let path = "filters.glassBackground.\(key)"
                let current = (backdrop.value(forKeyPath: path) as? NSNumber)?.doubleValue
                if current != (value as? NSNumber)?.doubleValue {
                    backdrop.setValue(value, forKeyPath: path)
                }
            }
        }
    }

    /// Re-tunes whenever AppKit rewrites the glass filter (it does on every size change).
    private func watch(_ backdrop: CALayer) {
        guard backdrop !== observedBackdrop else { return }
        observedBackdrop = backdrop
        filterObservation = backdrop.observe(\.filters, options: [.new]) { [weak self] _, _ in
            self?.applyTuning()
        }
    }

    private static func backdropLayers(in layer: CALayer) -> [CALayer] {
        let own = NSStringFromClass(type(of: layer)) == "CABackdropLayer"
            && (layer.filters ?? []).contains { ($0 as? NSObject)?.value(forKey: "name") as? String == "glassBackground" }
        return (own ? [layer] : []) + (layer.sublayers ?? []).flatMap(backdropLayers)
    }
}

@available(macOS 26.0, *)
struct ClearDockGlass: NSViewRepresentable {
    func makeNSView(context: Context) -> ClearDockGlassView {
        ClearDockGlassView(frame: .zero)
    }

    func updateNSView(_ view: ClearDockGlassView, context: Context) {
        view.needsLayout = true
    }
}

/// "晶莹通透" for the Dock bar before macOS 26.
///
/// Liquid Glass can't see past its own window, so in OrbDock's transparent panels every glass
/// variant falls back to the same frosted material — the clear one even greyer — and the setting
/// looked no different from standard glass. This keeps the bar see-through instead: a thin wash
/// of the lightest system material, a sheen across the top and a specular rim, so the desktop
/// stays crisp behind the icons.
struct CrystalGlass<S: InsettableShape>: View {
    let shape: S
    /// Follows "柔化玻璃边缘高光": a quieter rim.
    let softRim: Bool

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isDark = colorScheme == .dark
        let rim = softRim ? 0.6 : 0.85
        ZStack {
            shape.fill(.ultraThinMaterial)
                .opacity(isDark ? 0.6 : 0.5)
            shape.inset(by: 1.5)
                .fill(LinearGradient(
                    colors: [.white.opacity(isDark ? 0.10 : 0.18), .white.opacity(0)],
                    startPoint: .top,
                    endPoint: .center
                ))
            shape.strokeBorder(
                LinearGradient(
                    colors: [.white.opacity(0.75 * rim), .white.opacity(0.12 * rim), .white.opacity(0.32 * rim)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                lineWidth: 1
            )
        }
        .shadow(color: .black.opacity(isDark ? 0.26 : 0.14), radius: 12, y: 4)
        .allowsHitTesting(false)
    }
}

/// Groups nearby glass shapes so they render together (and can blend when closer than `spacing`).
struct OrbGlassGroup<Content: View>: View {
    var spacing: CGFloat = 0
    @ViewBuilder let content: () -> Content

    var body: some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content()
            }
        } else {
            content()
        }
    }
}

// MARK: - Semantic Accent Palette

enum OrbAccents {
    static let activeCyan = Color(red: 0.08, green: 0.56, blue: 1.0)
    static let liveEmerald = Color(red: 0.16, green: 0.78, blue: 0.44)
    static let transientAmber = Color(red: 0.94, green: 0.62, blue: 0.14)
}
