import AppKit
import Combine
import ScreenCaptureKit

// MARK: - Window Catalog (pure)

/// A window as seen through the Accessibility API.
struct AXWindowSnapshot: Equatable {
    let index: Int
    let windowID: CGWindowID?
    let title: String
    let isMinimized: Bool
    let isMain: Bool
    let frame: CGRect?
}

/// A window as seen through ScreenCaptureKit (includes windows on other Spaces, and closed ones).
struct CaptureWindowSnapshot: Equatable {
    let windowID: CGWindowID
    let title: String?
    let place: WindowPlace
    let frame: CGRect
}

struct WindowCardModel: Identifiable, Equatable {
    enum Location: Equatable {
        case current
        case minimized
        case otherSpace
    }

    let id: String
    let windowID: CGWindowID?
    /// Index into the Accessibility window list, used to raise or close the window.
    let axIndex: Int?
    let title: String
    let location: Location
    let aspectRatio: CGFloat
}

/// Merges the Accessibility view of an app's windows (authoritative: real user windows,
/// including minimized ones) with ScreenCaptureKit's (which also sees other Spaces).
enum WindowCatalog {
    static let maxCards = 10
    static let minimumSize = CGSize(width: 120, height: 80)
    static let defaultAspectRatio: CGFloat = 1.6

    static func merge(
        ax: [AXWindowSnapshot],
        isAccessibilityAvailable: Bool,
        capture: [CaptureWindowSnapshot],
        appName: String
    ) -> [WindowCardModel] {
        var usedCaptureIDs = Set<CGWindowID>()
        var current: [WindowCardModel] = []
        var minimized: [WindowCardModel] = []

        for window in ax {
            let match = matchingCapture(for: window, in: capture, excluding: usedCaptureIDs)
            if let match { usedCaptureIDs.insert(match.windowID) }
            let frame = window.frame ?? match?.frame
            let title = window.title.isEmpty ? (match?.title ?? "") : window.title
            let card = WindowCardModel(
                id: "ax-\(window.windowID ?? match?.windowID ?? CGWindowID(window.index))-\(window.index)",
                windowID: match?.windowID ?? window.windowID,
                axIndex: window.index,
                title: title.isEmpty ? appName : title,
                location: window.isMinimized ? .minimized : .current,
                aspectRatio: aspectRatio(of: frame)
            )
            if window.isMinimized {
                minimized.append(card)
            } else if window.isMain {
                current.insert(card, at: 0)
            } else {
                current.append(card)
            }
        }

        var others: [WindowCardModel] = []
        for window in capture where !usedCaptureIDs.contains(window.windowID) {
            guard let title = window.title, !title.isEmpty,
                  window.frame.width >= minimumSize.width,
                  window.frame.height >= minimumSize.height else { continue }
            let location: WindowCardModel.Location
            switch window.place {
            case .onScreen, .hiddenWithApp:
                // Accessibility lists every such window, save for palettes and panels.
                if isAccessibilityAvailable { continue }
                location = .current
            case .minimized: location = .minimized
            case .otherSpace: location = .otherSpace
            case .putAway: continue
            }
            let card = WindowCardModel(
                id: "sc-\(window.windowID)",
                windowID: window.windowID,
                axIndex: nil,
                title: title,
                location: location,
                aspectRatio: aspectRatio(of: window.frame)
            )
            switch location {
            case .current: current.append(card)
            case .minimized: minimized.append(card)
            case .otherSpace: others.append(card)
            }
        }

        return Array((current + minimized + others).prefix(maxCards))
    }

    private static func matchingCapture(
        for window: AXWindowSnapshot,
        in capture: [CaptureWindowSnapshot],
        excluding used: Set<CGWindowID>
    ) -> CaptureWindowSnapshot? {
        let candidates = capture.filter { !used.contains($0.windowID) }
        if let id = window.windowID, let byID = candidates.first(where: { $0.windowID == id }) {
            return byID
        }
        guard let frame = window.frame else { return nil }
        return candidates.first { candidate in
            abs(candidate.frame.minX - frame.minX) <= 2 &&
            abs(candidate.frame.minY - frame.minY) <= 2 &&
            abs(candidate.frame.width - frame.width) <= 2 &&
            abs(candidate.frame.height - frame.height) <= 2 &&
            (window.title.isEmpty || candidate.title == nil || candidate.title == window.title)
        }
    }

    static func aspectRatio(of frame: CGRect?) -> CGFloat {
        guard let frame, frame.width > 1, frame.height > 1 else { return defaultAspectRatio }
        return frame.width / frame.height
    }
}

// MARK: - Preview Service

/// Lists an app's windows and captures their thumbnails.
///
/// Thumbnails need Screen Recording permission; without it the window layer still works with
/// titles and app icons. ScreenCaptureKit is never touched before permission is granted, so
/// OrbDock does not trigger the system prompt on its own.
final class WindowPreviewService: ObservableObject {
    static let shared = WindowPreviewService()

    struct Snapshot {
        let cards: [WindowCardModel]
        let axWindows: [AppWindowInfo]
    }

    @Published private(set) var thumbnails: [CGWindowID: NSImage] = [:]
    @Published private(set) var isCaptureAuthorized: Bool = CGPreflightScreenCaptureAccess()

    private let accessibility = AccessibilityService.shared
    private var captureTask: Task<Void, Never>?
    private static let thumbnailMaxPixels = CGSize(width: 520, height: 340)

    private init() {}

    @discardableResult
    func refreshAuthorization() -> Bool {
        let authorized = CGPreflightScreenCaptureAccess()
        if authorized != isCaptureAuthorized {
            isCaptureAuthorized = authorized
        }
        return authorized
    }

    /// The system prompt only ever appears once, so the settings page is opened as well.
    func requestCaptureAccess() {
        _ = CGRequestScreenCaptureAccess()
        refreshAuthorization()
        if !isCaptureAuthorized {
            PrivacySettingsPane.screenRecording.open()
        }
    }

    /// Delivers the app's windows: immediately from Accessibility, then again once
    /// ScreenCaptureKit has reported windows on other Spaces. Thumbnails stream in afterwards.
    ///
    /// When the windows are already showing (`isRefresh`), only the full answer is delivered, so
    /// those on other Spaces don't drop out and come back.
    func loadWindows(pid: pid_t, appName: String, isRefresh: Bool = false, update: @escaping (Snapshot) -> Void) {
        captureTask?.cancel()

        let axWindows = accessibility.windows(of: pid)
        let axSnapshots = axWindows.enumerated().map { index, window in
            AXWindowSnapshot(
                index: index,
                windowID: window.windowID,
                title: window.title,
                isMinimized: window.isMinimized,
                isMain: window.isMain,
                frame: window.frame
            )
        }
        let axAvailable = accessibility.isTrusted

        let immediate = WindowCatalog.merge(ax: axSnapshots, isAccessibilityAvailable: axAvailable, capture: [], appName: appName)
        let canCapture = refreshAuthorization()
        if !canCapture || (!immediate.isEmpty && !isRefresh) {
            update(Snapshot(cards: immediate, axWindows: axWindows))
        }
        guard canCapture else { return }

        captureTask = Task { [weak self] in
            let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            guard !Task.isCancelled else { return }
            guard let content else {
                guard isRefresh else { return }
                await MainActor.run {
                    guard !Task.isCancelled else { return }
                    update(Snapshot(cards: immediate, axWindows: axWindows))
                }
                return
            }
            let appWindows = content.windows.filter {
                $0.owningApplication?.processID == pid && $0.windowLayer == 0
            }
            let records = await MainActor.run { WindowRecords.of(appWindows.map(\.windowID)) }
            let captureSnapshots = appWindows.map {
                CaptureWindowSnapshot(
                    windowID: $0.windowID,
                    title: $0.title,
                    place: WindowPlace(isOnScreen: $0.isOnScreen, record: records[$0.windowID]),
                    frame: $0.frame
                )
            }
            let cards = WindowCatalog.merge(
                ax: axSnapshots,
                isAccessibilityAvailable: axAvailable,
                capture: captureSnapshots,
                appName: appName
            )
            await MainActor.run {
                guard !Task.isCancelled else { return }
                update(Snapshot(cards: cards, axWindows: axWindows))
            }

            let wanted = Set(cards.compactMap(\.windowID))
            await MainActor.run { [weak self] in
                self?.pruneThumbnails(keeping: wanted)
            }
            let windowsToCapture = appWindows.filter { wanted.contains($0.windowID) }
            await self?.captureThumbnails(of: windowsToCapture)
        }
    }

    /// Bounds the cache; the windows about to be shown keep their (stale but instant) previews.
    private func pruneThumbnails(keeping wanted: Set<CGWindowID>) {
        guard thumbnails.count > 60 else { return }
        thumbnails = thumbnails.filter { wanted.contains($0.key) }
    }

    func cancelLoading() {
        captureTask?.cancel()
        captureTask = nil
    }

    private func captureThumbnails(of windows: [SCWindow]) async {
        await withTaskGroup(of: (CGWindowID, NSImage?).self) { group in
            for window in windows {
                group.addTask {
                    (window.windowID, await Self.captureThumbnail(of: window))
                }
            }
            for await (windowID, image) in group {
                guard !Task.isCancelled, let image else { continue }
                await MainActor.run { [weak self] in
                    self?.thumbnails[windowID] = image
                }
            }
        }
    }

    private static func captureThumbnail(of window: SCWindow) async -> NSImage? {
        let frame = window.frame
        guard frame.width > 1, frame.height > 1 else { return nil }
        let scale = min(thumbnailMaxPixels.width / frame.width, thumbnailMaxPixels.height / frame.height, 2)
        let config = SCStreamConfiguration()
        config.width = max(1, Int(frame.width * scale))
        config.height = max(1, Int(frame.height * scale))
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        config.captureResolution = .nominal
        let filter = SCContentFilter(desktopIndependentWindow: window)
        guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) else {
            return nil
        }
        return NSImage(cgImage: image, size: NSSize(width: image.width / 2, height: image.height / 2))
    }
}
