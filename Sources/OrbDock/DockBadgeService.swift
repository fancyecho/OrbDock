import AppKit
import ApplicationServices
import Combine

/// Mirrors the notification badges macOS draws on Dock icons (unread counts etc.).
///
/// Apps set badges through `NSDockTile`, which only the system Dock renders. The system Dock keeps
/// running while hidden and exposes each tile's badge as `AXStatusLabel`, so OrbDock reads them
/// from its Accessibility tree — only while the Dock is visible, and never on the main thread.
final class DockBadgeService: ObservableObject {
    static let shared = DockBadgeService()

    struct Badges: Equatable {
        var byPath: [String: String] = [:]
        var byName: [String: String] = [:]
    }

    @Published private(set) var badges = Badges()

    private let queue = DispatchQueue(label: "com.orbdock.badges", qos: .utility)
    private var timer: Timer?
    private var isReading = false

    private init() {}

    func start() {
        refresh()
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 2.5, repeats: true) { [weak self] _ in
            self?.refresh()
        }
        timer.tolerance = 0.6
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    func refresh() {
        guard AXIsProcessTrusted() else {
            if badges != Badges() { badges = Badges() }
            return
        }
        guard !isReading else { return }
        isReading = true
        queue.async { [weak self] in
            let result = Self.readSystemDockBadges()
            DispatchQueue.main.async {
                guard let self else { return }
                self.isReading = false
                if self.badges != result {
                    self.badges = result
                }
            }
        }
    }

    func badge(for item: DockItem) -> String? {
        Self.badge(for: item.appURL, name: item.name, in: badges)
    }

    static func badge(for appURL: URL, name: String, in badges: Badges) -> String? {
        if let label = badges.byPath[appURL.standardizedFileURL.path] {
            return displayText(label)
        }
        return badges.byName[name].map(displayText)
    }

    /// Keeps badges compact: long counts collapse to "99+" like the system Dock.
    static func displayText(_ label: String) -> String {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        if let count = Int(trimmed), count > 99 { return "99+" }
        return trimmed.count > 4 ? String(trimmed.prefix(3)) + "…" : trimmed
    }

    private static func readSystemDockBadges() -> Badges {
        guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else {
            return Badges()
        }
        let app = AXUIElementCreateApplication(dock.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.5)

        var result = Badges()
        for list in AXAttribute.elements(app, kAXChildrenAttribute) ?? [] {
            let role: String? = AXAttribute.value(list, kAXRoleAttribute)
            guard role == kAXListRole else { continue }
            for tile in AXAttribute.elements(list, kAXChildrenAttribute) ?? [] {
                guard let label: String = AXAttribute.value(tile, "AXStatusLabel"), !label.isEmpty else { continue }
                if let url: URL = AXAttribute.value(tile, kAXURLAttribute) {
                    result.byPath[url.standardizedFileURL.path] = label
                }
                if let title: String = AXAttribute.value(tile, kAXTitleAttribute) {
                    result.byName[title] = label
                }
            }
        }
        return result
    }
}
