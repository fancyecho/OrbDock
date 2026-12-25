import AppKit
import ImageIO
import SwiftUI

/// Your desktop picture, small, for the pages that show what the Dock does on it.
@MainActor
final class DesktopPicture: ObservableObject {
    static let shared = DesktopPicture()

    @Published private(set) var image: NSImage?
    private var source: URL?

    private nonisolated static let maxPixel: CGFloat = 1600

    /// Loads the picture of the main display, unless it is the one already here.
    func refresh() async {
        guard let screen = NSScreen.main, let url = NSWorkspace.shared.desktopImageURL(for: screen), url != source else { return }
        // A picture kept in a privacy-protected folder would raise a consent prompt just to draw
        // a preview; colours stand in instead.
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let protected = ["Desktop", "Documents", "Downloads", "Library/Mobile Documents"].map { home + "/" + $0 }
        guard !protected.contains(where: { url.path.hasPrefix($0) }) else {
            image = nil
            source = nil
            return
        }
        let loaded = await Task.detached(priority: .userInitiated) { () -> CGImage? in
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: Self.maxPixel,
                kCGImageSourceCreateThumbnailWithTransform: true,
            ]
            return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        }.value
        source = loaded == nil ? nil : url
        image = loaded.map { NSImage(cgImage: $0, size: .zero) }
    }
}

/// The desktop picture filling whatever it is behind, or colours where there is none to show.
struct DesktopBackdrop: View {
    @ObservedObject private var picture = DesktopPicture.shared

    var body: some View {
        Group {
            if let image = picture.image {
                // Sized by its surroundings, not the picture: a filled image would otherwise grow them.
                Color.clear
                    .overlay(alignment: .bottom) {
                        // The bottom of the desktop, where the Dock really sits.
                        Image(nsImage: image)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                    }
                    .clipped()
            } else {
                LinearGradient(
                    colors: [Color(red: 0.36, green: 0.52, blue: 0.86), Color(red: 0.62, green: 0.45, blue: 0.80), Color(red: 0.93, green: 0.62, blue: 0.55)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            }
        }
        .task { await picture.refresh() }
    }
}
