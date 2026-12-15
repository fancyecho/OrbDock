import CoreGraphics

/// Geometry of the window strip that grows out of a Dock icon: a row of window cards for a
/// bottom Dock, a column for side Docks. Shared by rendering and hit testing.
struct WindowStripLayout: Equatable {
    struct Card: Equatable {
        /// Whole card (thumbnail + title), strip-local, top-left origin.
        let frame: CGRect
        let thumbnailFrame: CGRect
        let titleFrame: CGRect
        let closeButtonFrame: CGRect
    }

    static let padding: CGFloat = 12
    static let headerHeight: CGFloat = 28
    static let spacing: CGFloat = 10
    static let titleHeight: CGFloat = 22
    static let closeButtonSize: CGFloat = 18
    static let rowThumbnailHeight: CGFloat = 118
    static let columnThumbnailWidth: CGFloat = 200
    static let minimumWidth: CGFloat = 190
    static let minimumScale: CGFloat = 0.45

    let size: CGSize
    let cards: [Card]
    let isVertical: Bool

    /// Cards shrink down to `minimumScale` to fit; past that, trailing cards are left out so
    /// the strip never runs off screen (callers show `cards.count` of their windows).
    static func make(aspectRatios: [CGFloat], vertical: Bool, maxLength: CGFloat) -> WindowStripLayout {
        var ratios = aspectRatios
        while true {
            let layout = vertical
                ? column(aspectRatios: ratios, maxHeight: maxLength)
                : row(aspectRatios: ratios, maxWidth: maxLength)
            let length = vertical ? layout.size.height : layout.size.width
            if length <= maxLength + 0.5 || ratios.count <= 1 {
                return layout
            }
            ratios.removeLast()
        }
    }

    // MARK: Row (bottom Dock)

    private static func row(aspectRatios: [CGFloat], maxWidth: CGFloat) -> WindowStripLayout {
        let count = aspectRatios.count
        var height = rowThumbnailHeight
        var widths = aspectRatios.map { clamp(height * $0, height * 0.7, height * 1.9) }
        let gaps = spacing * CGFloat(max(count - 1, 0))
        let natural = padding * 2 + widths.reduce(0, +) + gaps
        if natural > maxWidth, !widths.isEmpty {
            let scale = max(minimumScale, (maxWidth - padding * 2 - gaps) / widths.reduce(0, +))
            height *= scale
            widths = widths.map { $0 * scale }
        }
        let contentWidth = widths.reduce(0, +) + gaps
        let width = max(contentWidth + padding * 2, minimumWidth)
        var x = (width - contentWidth) / 2
        let top = padding + headerHeight

        let cards: [Card] = widths.map { cardWidth in
            defer { x += cardWidth + spacing }
            return card(thumbnail: CGRect(x: x, y: top, width: cardWidth, height: height))
        }
        return WindowStripLayout(
            size: CGSize(width: width, height: top + height + titleHeight + padding),
            cards: cards,
            isVertical: false
        )
    }

    // MARK: Column (side Docks)

    private static func column(aspectRatios: [CGFloat], maxHeight: CGFloat) -> WindowStripLayout {
        let count = aspectRatios.count
        var width = columnThumbnailWidth
        var heights = aspectRatios.map { clamp(width / max($0, 0.1), width * 0.45, width) }
        let fixed = padding * 2 + headerHeight + titleHeight * CGFloat(count) + spacing * CGFloat(max(count - 1, 0))
        if fixed + heights.reduce(0, +) > maxHeight, !heights.isEmpty {
            let scale = max(minimumScale, (maxHeight - fixed) / heights.reduce(0, +))
            width *= scale
            heights = heights.map { $0 * scale }
        }
        var y = padding + headerHeight
        let stripWidth = max(width + padding * 2, minimumWidth)
        let x = (stripWidth - width) / 2

        let cards: [Card] = heights.map { cardHeight in
            defer { y += cardHeight + titleHeight + spacing }
            return card(thumbnail: CGRect(x: x, y: y, width: width, height: cardHeight))
        }
        let contentBottom = cards.last.map { $0.frame.maxY } ?? (padding + headerHeight)
        return WindowStripLayout(
            size: CGSize(width: stripWidth, height: contentBottom + padding),
            cards: cards,
            isVertical: true
        )
    }

    private static func card(thumbnail: CGRect) -> Card {
        let title = CGRect(x: thumbnail.minX, y: thumbnail.maxY, width: thumbnail.width, height: titleHeight)
        let close = CGRect(x: thumbnail.minX + 6, y: thumbnail.minY + 6, width: closeButtonSize, height: closeButtonSize)
        return Card(frame: thumbnail.union(title), thumbnailFrame: thumbnail, titleFrame: title, closeButtonFrame: close)
    }

    private static func clamp(_ value: CGFloat, _ lower: CGFloat, _ upper: CGFloat) -> CGFloat {
        min(max(value, lower), upper)
    }

    // MARK: Hit Testing

    func cardIndex(at point: CGPoint) -> Int? {
        cards.firstIndex { $0.frame.insetBy(dx: -Self.spacing / 2, dy: -Self.spacing / 2).contains(point) }
    }

    func isCloseButton(at point: CGPoint, card index: Int) -> Bool {
        guard cards.indices.contains(index) else { return false }
        return cards[index].closeButtonFrame.insetBy(dx: -4, dy: -4).contains(point)
    }
}
