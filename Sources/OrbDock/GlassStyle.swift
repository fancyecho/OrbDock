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

    @ObservedObject private var settings = OrbDockSettings.shared
    @Environment(\.colorScheme) private var colorScheme

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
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
            base = .clear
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
        in namespace: Namespace.ID? = nil
    ) -> some View {
        modifier(OrbGlassModifier(
            theme: theme,
            shape: shape,
            interactive: interactive,
            fallbackCornerRadius: fallbackCornerRadius,
            glassID: morphID,
            namespace: namespace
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
