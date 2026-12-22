import AppKit
import SwiftUI

/// Picks the tone of small marks on the glass — running dots, dividers — from what lies behind
/// them, the way the system's own glass flips its labels.
///
/// The Dock's appearance says nothing about the wallpaper or window under it: a dark dot is lost
/// on a night photo in light mode. Rather than outline every mark so that it shows on anything, it
/// is drawn light over a dark ground and dark over a light one.
struct BackdropToned<Content: View>: View {
    /// Off while there is nothing to draw, so an unused mark costs nothing.
    var isReading = true
    @ViewBuilder let content: (_ isDarkBackdrop: Bool) -> Content

    @Environment(\.colorScheme) private var colorScheme
    /// Nil until the first reading, and always where the system offers none.
    @State private var isDark: Bool?

    var body: some View {
        content(isDark ?? (colorScheme == .dark))
            .background {
                if isReading {
                    BackdropLumaReader { luma in
                        let next = BackdropTone.isDark(luma: luma, was: isDark ?? (colorScheme == .dark))
                        guard next != isDark else { return }
                        // The first reading simply is the tone; later ones cross-fade to it.
                        withAnimation(isDark == nil ? nil : .easeInOut(duration: 0.25)) { isDark = next }
                    }
                    .accessibilityHidden(true)
                }
            }
    }
}

enum BackdropTone {
    /// Keeps the tone there is — at first the appearance's — until the ground clearly calls for the
    /// other. So a row of marks stays alike over a mixed wallpaper, and a video doesn't make them
    /// flicker.
    static func isDark(luma: Double, was previous: Bool) -> Bool {
        previous ? luma < 0.56 : luma < 0.42
    }
}

/// Reports the average brightness (0…1) of whatever is on screen beneath it, a few times a second
/// and only when it changes. The window server does the averaging: OrbDock never sees the pixels,
/// so this needs no permission.
///
/// Uses the backdrop layer Liquid Glass itself is built on, which is private. Everything is looked
/// up by name; if any of it is ever missing there are no readings, and marks follow the appearance.
private struct BackdropLumaReader: NSViewRepresentable {
    let onChange: (Double) -> Void

    func makeNSView(context: Context) -> ProbeView { ProbeView() }

    func updateNSView(_ view: ProbeView, context: Context) {
        view.receiver.onChange = onChange
    }

    final class ProbeView: NSView {
        let receiver = Receiver()
        private var probe: CALayer?

        /// The window server only watches a layer that is set up inside a window, so the probe is
        /// made on arriving in one rather than along with the view.
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            probe?.removeFromSuperlayer()
            probe = window == nil ? nil : makeProbe()
            guard let probe else { return }
            wantsLayer = true
            layer?.addSublayer(probe)
            needsLayout = true
        }

        private func makeProbe() -> CALayer? {
            guard let type = NSClassFromString("CABackdropLayer") as? CALayer.Type else { return nil }
            let probe = type.init()
            let settings: [(String, Any)] = [
                ("windowServerAware", true), // Windows and desktop behind the Dock, not just its own layers.
                ("scale", 0.25),
                ("tracksLuma", true),
            ]
            for (key, value) in settings {
                let setter = "set" + key.prefix(1).uppercased() + key.dropFirst() + ":"
                guard probe.responds(to: NSSelectorFromString(setter)) else { return nil }
                probe.setValue(value, forKey: key)
            }
            // Drawn too faintly to see, but drawn: a layer that is hidden gets no readings.
            probe.opacity = 0.004
            probe.delegate = receiver
            return probe
        }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            probe?.frame = bounds
            CATransaction.commit()
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    final class Receiver: NSObject, CALayerDelegate {
        var onChange: ((Double) -> Void)?

        @objc(backdropLayer:didChangeLuma:)
        func backdropLayer(_ layer: CALayer, didChangeLuma luma: Double) {
            DispatchQueue.main.async { [weak self] in self?.onChange?(luma) }
        }
    }
}
