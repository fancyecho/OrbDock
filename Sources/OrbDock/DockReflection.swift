import AppKit
import SwiftUI

// MARK: - Configuration

/// How a tile reflects into the band between the icons and the screen edge.
struct DockReflectionConfig: Equatable {
    var style: ReflectionStyle
    var edge: DockEdge
    /// Distance from the tile's frame to the outer edge of the bar, at rest.
    var band: CGFloat
    /// The tile's current magnification; the reflection is shortened to match, so a magnified
    /// icon's reflection still ends at the edge of the glass.
    var scale: CGFloat

    static let off = DockReflectionConfig(style: .off, edge: .bottom, band: 0, scale: 1)

    /// Water only makes sense under the icons: beside a side Dock the reflection is a mirror.
    /// Without the shader (a plain `swift run`) the lake settles into a still mirror too.
    func resolvedStyle(rippleAvailable: Bool) -> ReflectionStyle {
        guard style == .lake else { return style }
        return edge == .bottom && rippleAvailable ? .lake : .mirror
    }
}

/// The reflection's measurements, before the tile's magnification is applied.
struct ReflectionGeometry: Equatable {
    /// Height of the reflection relative to the icon (the far half of a lake is never seen).
    static let squash: CGFloat = 0.72
    /// Transparent margin around an app icon's artwork, as a fraction of its frame.
    static let iconInset: CGFloat = 0.095

    /// How far inside the tile frame the waterline sits, so the reflection meets the artwork
    /// rather than the transparent margin around it.
    let lift: CGFloat
    /// Length of the reflection frame, from where it starts behind the tile to the bar's edge.
    let length: CGFloat
    /// Where the fade begins, as a fraction of `length` (the waterline).
    let fadeStart: CGFloat

    init(tileSize: CGFloat, band: CGFloat, scale: CGFloat, contentInset: CGFloat) {
        lift = tileSize * contentInset * (1 + Self.squash)
        length = max(band, 0) / max(scale, 0.01) + lift
        fadeStart = length > 0 ? lift / length : 0
    }
}

/// The ripple shader, compiled into `OrbDockShaders.metallib` by `build_app.sh`.
enum DockShaders {
    static let library: ShaderLibrary? = {
        guard let url = Bundle.main.url(forResource: "OrbDockShaders", withExtension: "metallib") else {
            return nil
        }
        return ShaderLibrary(url: url)
    }()
}

extension View {
    /// Draws the tile's reflection behind it, into the band toward the screen edge. Apply it to the
    /// tile's artwork after its pressed / hidden styling and before its magnification, so the
    /// reflection mirrors exactly what is drawn and scales from the same waterline.
    func dockReflection(
        _ config: DockReflectionConfig,
        tileSize: CGFloat,
        contentInset: CGFloat = ReflectionGeometry.iconInset,
        pulse: Bool = false,
        wave: Int = 0
    ) -> some View {
        modifier(DockReflectionModifier(
            config: config, tileSize: tileSize, contentInset: contentInset, pulse: pulse, wave: wave
        ))
    }
}

// MARK: - Reflection

private struct DockReflectionModifier: ViewModifier {
    let config: DockReflectionConfig
    let tileSize: CGFloat
    let contentInset: CGFloat
    /// The tile is being pressed: a lake answers with a ripple.
    let pulse: Bool
    /// Any change sends a ripple out too (a file landing on a stack).
    let wave: Int

    func body(content: Content) -> some View {
        let style = config.resolvedStyle(rippleAvailable: DockShaders.library != nil)
        if style == .off {
            content
        } else {
            let geometry = ReflectionGeometry(
                tileSize: tileSize,
                band: config.band,
                scale: config.scale,
                contentInset: contentInset
            )
            content.background(alignment: frameAlignment) {
                reflection(of: content, style: style, geometry: geometry)
                    .offset(offset(for: geometry))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }

    private func reflection(of content: Content, style: ReflectionStyle, geometry: ReflectionGeometry) -> some View {
        let vertical = config.edge != .bottom
        let squash = ReflectionGeometry.squash
        return content
            .scaleEffect(x: vertical ? -1 : 1, y: vertical ? 1 : -1)
            .scaleEffect(x: vertical ? squash : 1, y: vertical ? 1 : squash, anchor: frameAlignment.unitPoint)
            .modifier(RippleIfLake(isLake: style == .lake, depth: geometry.length, pulse: pulse, wave: wave))
            .frame(
                width: vertical ? geometry.length : tileSize,
                height: vertical ? tileSize : geometry.length,
                alignment: frameAlignment
            )
            .clipped()
            .blur(radius: 0.45)
            .mask(fade(geometry: geometry))
            .opacity(style == .lake ? 0.55 : 0.5)
    }

    /// Opaque at the waterline, half strength by 40% of the way out, gone at the bar's edge.
    private func fade(geometry: ReflectionGeometry) -> LinearGradient {
        let start = geometry.fadeStart
        return LinearGradient(
            stops: [
                .init(color: .black, location: 0),
                .init(color: .black, location: start),
                .init(color: .black.opacity(0.5), location: start + (1 - start) * 0.4),
                .init(color: .clear, location: 1),
            ],
            startPoint: frameAlignment.unitPoint,
            endPoint: frameAlignment.opposite
        )
    }

    /// The side of the reflection's frame that meets the tile — the waterline. The frame is
    /// aligned to the tile there, then pushed out past it toward the screen edge.
    private var frameAlignment: Alignment {
        switch config.edge {
        case .bottom: return .top
        case .left: return .trailing
        case .right: return .leading
        }
    }

    private func offset(for geometry: ReflectionGeometry) -> CGSize {
        let shift = tileSize - geometry.lift
        switch config.edge {
        case .bottom: return CGSize(width: 0, height: shift)
        case .left: return CGSize(width: -shift, height: 0)
        case .right: return CGSize(width: shift, height: 0)
        }
    }
}

private extension Alignment {
    var unitPoint: UnitPoint {
        switch self {
        case .top: return .top
        case .leading: return .leading
        case .trailing: return .trailing
        default: return .bottom
        }
    }

    var opposite: UnitPoint {
        switch self {
        case .top: return .bottom
        case .leading: return .trailing
        case .trailing: return .leading
        default: return .top
        }
    }
}

// MARK: - Ripple

private struct RippleIfLake: ViewModifier {
    let isLake: Bool
    let depth: CGFloat
    let pulse: Bool
    let wave: Int

    func body(content: Content) -> some View {
        if isLake, let library = DockShaders.library {
            content.modifier(LakeRipple(library: library, depth: depth, pulse: pulse, wave: wave))
        } else {
            content
        }
    }
}

/// A still lake with a fixed ripple; pressing the tile (or a file landing on it) sends a wave
/// out across it.
///
/// The timeline only runs during that wave, so a resting Dock costs nothing to keep on screen.
private struct LakeRipple: ViewModifier {
    let library: ShaderLibrary
    let depth: CGFloat
    let pulse: Bool
    let wave: Int

    @State private var pulseStart: Date?

    private static let restingAmplitude: CGFloat = 1.35
    private static let pulseAmplitude: CGFloat = 2.0
    private static let wavelength: CGFloat = 3.0
    private static let pulseDuration: TimeInterval = 1.4

    func body(content: Content) -> some View {
        TimelineView(.animation(paused: pulseStart == nil)) { timeline in
            let wave = wave(at: timeline.date)
            content.distortionEffect(
                library.lakeRipple(
                    .float(depth),
                    .float(wave.amplitude),
                    .float(Self.wavelength),
                    .float(wave.phase)
                ),
                maxSampleOffset: CGSize(width: (Self.restingAmplitude + Self.pulseAmplitude) * 1.25 + 1, height: 0)
            )
        }
        .onChange(of: pulse) { _, isPressed in
            if isPressed { startPulse() }
        }
        .onChange(of: wave) { _, _ in
            startPulse()
        }
    }

    private func startPulse() {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let start = Date()
        pulseStart = start
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.pulseDuration) {
            if pulseStart == start {
                pulseStart = nil
            }
        }
    }

    /// The wave swells on press, then settles back to the resting ripple while travelling outward.
    private func wave(at date: Date) -> (amplitude: CGFloat, phase: CGFloat) {
        guard let pulseStart else { return (Self.restingAmplitude, 0) }
        let elapsed = CGFloat(max(0, date.timeIntervalSince(pulseStart)))
        let swell = Self.pulseAmplitude * exp(-3.2 * elapsed)
        return (Self.restingAmplitude + swell, -11 * elapsed)
    }
}
