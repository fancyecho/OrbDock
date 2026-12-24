import AppKit
import SwiftUI

/// The window layer: an app's windows as live thumbnails, grown out of its Dock icon.
struct WindowStripState: Equatable {
    enum Phase: Equatable {
        /// A small glass droplet on the bar, the morph's starting and ending shape.
        case bud
        case open
    }

    let appID: String
    let appName: String
    let pid: pid_t
    var cards: [WindowCardModel]
    var layout: WindowStripLayout
    /// Strip frame in panel (SwiftUI) coordinates.
    var frame: CGRect
    var budFrame: CGRect
    var phase: Phase
    var hoveredCard: Int?
    var isHoveringClose: Bool
}

struct WindowStripView: View {
    let state: WindowStripState
    let appIcon: NSImage
    @ObservedObject var previews: WindowPreviewService

    var body: some View {
        let layout = state.layout
        let padding = WindowStripLayout.padding

        ZStack(alignment: .topLeading) {
            header
                .frame(width: layout.size.width - padding * 2, height: WindowStripLayout.headerHeight, alignment: .leading)
                .offset(x: padding, y: padding - 2)

            ForEach(Array(state.cards.enumerated()), id: \.element.id) { index, card in
                if layout.cards.indices.contains(index) {
                    let geometry = layout.cards[index]
                    WindowCardView(
                        card: card,
                        geometry: geometry,
                        thumbnail: card.windowID.flatMap { previews.thumbnails[$0] },
                        appIcon: appIcon,
                        isHovered: state.hoveredCard == index,
                        isHoveringClose: state.hoveredCard == index && state.isHoveringClose
                    )
                    .frame(width: geometry.frame.width, height: geometry.frame.height)
                    .position(x: geometry.frame.midX, y: geometry.frame.midY)
                }
            }
        }
        .frame(width: layout.size.width, height: layout.size.height, alignment: .topLeading)
    }

    private var header: some View {
        HStack(spacing: 6) {
            IconImage(image: appIcon, size: 16)
            Text(state.appName)
                .font(.dock(.body, .semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
            Spacer(minLength: 6)
            Text("\(state.cards.count) 个窗口")
                .font(.dock(.caption, .medium))
                .foregroundStyle(.primary.opacity(0.62))
        }
    }
}

private struct WindowCardView: View {
    let card: WindowCardModel
    let geometry: WindowStripLayout.Card
    let thumbnail: NSImage?
    let appIcon: NSImage
    let isHovered: Bool
    let isHoveringClose: Bool

    private let corner: CGFloat = 10

    var body: some View {
        let thumbSize = geometry.thumbnailFrame.size
        VStack(spacing: 0) {
            ZStack {
                if let thumbnail {
                    Image(nsImage: thumbnail)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: corner - 2, style: .continuous))
                        .shadow(color: .black.opacity(0.22), radius: 5, y: 2)
                        .opacity(card.location == .current ? 1 : 0.78)
                        .transition(.opacity)
                } else {
                    RoundedRectangle(cornerRadius: corner, style: .continuous)
                        .fill(Color.primary.opacity(0.07))
                        .overlay(IconImage(image: appIcon, size: min(40, thumbSize.height * 0.42)).opacity(0.9))
                }
            }
            .frame(width: thumbSize.width - 6, height: thumbSize.height - 6)
            .frame(width: thumbSize.width, height: thumbSize.height)
            .background(
                RoundedRectangle(cornerRadius: corner + 2, style: .continuous)
                    .fill(Color.primary.opacity(isHovered ? 0.1 : 0))
            )
            .overlay(alignment: .bottomLeading) { locationChip.padding(9) }
            .overlay(alignment: .topLeading) {
                if isHovered && card.axIndex != nil {
                    CloseWindowButton(isHighlighted: isHoveringClose)
                        .padding(6)
                        .transition(.scale(scale: 0.6).combined(with: .opacity))
                }
            }
            .scaleEffect(isHovered ? 1.03 : 1)
            .animation(DockMotion.track, value: isHovered)
            .animation(.easeOut(duration: 0.2), value: thumbnail != nil)

            // A constant weight: bolding on hover would cut the title elsewhere under the pointer.
            Text(card.title)
                .font(.dock(.caption, .medium))
                .foregroundStyle(.primary.opacity(isHovered ? 1 : 0.85))
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.horizontal, 4)
                .frame(width: geometry.titleFrame.width, height: geometry.titleFrame.height)
        }
    }

    @ViewBuilder
    private var locationChip: some View {
        switch card.location {
        case .current:
            EmptyView()
        case .minimized:
            Chip(text: "已最小化", systemImage: "arrow.down.right.and.arrow.up.left")
        case .otherSpace:
            Chip(text: "其他桌面", systemImage: "rectangle.on.rectangle")
        }
    }
}

private struct Chip: View {
    let text: String
    let systemImage: String

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: systemImage)
                .font(.system(size: 8, weight: .bold))
            Text(text)
                .font(.dock(.caption, .semibold))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(Capsule().fill(Color.black.opacity(0.55)))
    }
}

private struct CloseWindowButton: View {
    let isHighlighted: Bool

    var body: some View {
        ZStack {
            Circle()
                .fill(Color(red: 1.0, green: 0.37, blue: 0.34))
            Image(systemName: "xmark")
                .font(.system(size: 8, weight: .heavy))
                .foregroundStyle(Color.black.opacity(isHighlighted ? 0.7 : 0.45))
        }
        .frame(width: WindowStripLayout.closeButtonSize, height: WindowStripLayout.closeButtonSize)
        .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
        .scaleEffect(isHighlighted ? 1.15 : 1)
        .animation(DockMotion.track, value: isHighlighted)
    }
}

// MARK: - Interaction

struct WindowStripInteractionOverlay: NSViewRepresentable {
    let controller: DockController

    func makeNSView(context: Context) -> WindowStripInteractionView {
        let view = WindowStripInteractionView()
        view.controller = controller
        return view
    }

    func updateNSView(_ nsView: WindowStripInteractionView, context: Context) {
        nsView.controller = controller
    }
}

final class WindowStripInteractionView: NSView {
    weak var controller: DockController?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }
    override func accessibilityLabel() -> String? { "窗口预览" }
    override func accessibilityChildren() -> [Any]? { controller?.accessibilityWindowCards(in: self) }

    override func mouseDown(with event: NSEvent) {
        // Claimed so the matching mouse-up is delivered here.
    }

    override func mouseUp(with event: NSEvent) {
        controller?.stripMouseUp(event: event)
    }

    override func rightMouseDown(with event: NSEvent) {
        controller?.stripRightMouseDown(event: event, in: self)
    }
}
