import AppKit
import ApplicationServices
import Combine

/// One tile of the system Dock as read from its Accessibility tree.
struct SystemDockTile: Equatable {
    let path: String?
    let title: String?
    let origin: CGPoint
    let isRunningApplication: Bool
}

/// Works out which apps are asking for attention from where the system Dock draws them.
///
/// `NSApp.requestUserAttention` is only handled by the system Dock, which bounces the app's tile.
/// It does so even while hidden, and its Accessibility tree reports the tile's live position —
/// so a running app whose tile has left the row is mid-bounce.
enum AttentionDetector {
    /// How far a tile must leave the row to count as bouncing (the hop is ~100 pt).
    static let threshold: CGFloat = 8

    static func bouncing(in tiles: [SystemDockTile]) -> [SystemDockTile] {
        guard tiles.count >= 2 else { return [] }
        let xs = tiles.map(\.origin.x).sorted()
        let ys = tiles.map(\.origin.y).sorted()
        let medianX = xs[xs.count / 2]
        let medianY = ys[ys.count / 2]
        // The row runs along the axis where positions differ; tiles share the other ("cross")
        // coordinate, and a bounce moves a tile along it.
        let spreadX = tiles.filter { abs($0.origin.x - medianX) > threshold }.count
        let spreadY = tiles.filter { abs($0.origin.y - medianY) > threshold }.count
        let crossIsY = spreadY <= spreadX
        return tiles.filter { tile in
            guard tile.isRunningApplication else { return false }
            let offset = crossIsY ? tile.origin.y - medianY : tile.origin.x - medianX
            return abs(offset) > threshold
        }
    }
}

/// Mirrors the system Dock's attention bounces, so OrbDock can bounce the same apps.
///
/// Polls twice a second off the main thread (one batched Accessibility read per tile) and keeps
/// an app flagged for a moment after its last hop, since the system Dock rests between bounces.
final class DockAttentionService: ObservableObject {
    static let shared = DockAttentionService()

    struct Requests: Equatable {
        var paths: Set<String> = []
        var names: Set<String> = []
    }

    @Published private(set) var requests = Requests()

    /// The system Dock rests ~1 s between hops; longer than that without one means it stopped.
    static let holdAfterLastHop: TimeInterval = 2.4

    private let queue = DispatchQueue(label: "com.orbdock.attention", qos: .utility)
    private var timer: Timer?
    private var isReading = false
    private var lastHop: [String: Date] = [:]
    private var activationObserver: NSObjectProtocol?

    private init() {}

    func start() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.poll()
        }
        timer.tolerance = 0.15
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        // An app that comes to the front has been answered: stop bouncing it right away.
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            self?.clear(app)
        }
        poll()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        if let activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(activationObserver) }
        activationObserver = nil
        lastHop = [:]
        if requests != Requests() { requests = Requests() }
    }

    func isRequesting(_ item: DockItem) -> Bool {
        guard !item.isActive, item.isRunning else { return false }
        // The system Dock also hops an app while it launches; that is not a request.
        if let pid = item.pid, let app = NSRunningApplication(processIdentifier: pid), !app.isFinishedLaunching {
            return false
        }
        return requests.paths.contains(item.appURL.standardizedFileURL.path) || requests.names.contains(item.name)
    }

    private func poll() {
        guard AXIsProcessTrusted(), !isReading else { return }
        isReading = true
        queue.async { [weak self] in
            let bouncing = AttentionDetector.bouncing(in: Self.readSystemDockTiles())
            DispatchQueue.main.async {
                guard let self else { return }
                self.isReading = false
                self.record(bouncing, at: Date())
            }
        }
    }

    private func record(_ bouncing: [SystemDockTile], at now: Date) {
        for tile in bouncing {
            if let path = tile.path { lastHop["path:" + path] = now }
            if let title = tile.title { lastHop["name:" + title] = now }
        }
        lastHop = lastHop.filter { now.timeIntervalSince($0.value) < Self.holdAfterLastHop }
        var next = Requests()
        for key in lastHop.keys {
            if key.hasPrefix("path:") { next.paths.insert(String(key.dropFirst(5))) }
            if key.hasPrefix("name:") { next.names.insert(String(key.dropFirst(5))) }
        }
        if next != requests { requests = next }
    }

    private func clear(_ app: NSRunningApplication) {
        if let path = app.bundleURL?.standardizedFileURL.path { lastHop["path:" + path] = nil }
        if let name = app.localizedName { lastHop["name:" + name] = nil }
        record([], at: Date())
    }

    private static let tileAttributes = [
        kAXPositionAttribute, kAXURLAttribute, kAXTitleAttribute, "AXIsApplicationRunning", kAXSubroleAttribute
    ] as CFArray

    private static func readSystemDockTiles() -> [SystemDockTile] {
        guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else {
            return []
        }
        let app = AXUIElementCreateApplication(dock.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.3)
        var tiles: [SystemDockTile] = []
        for list in AXAttribute.elements(app, kAXChildrenAttribute) ?? [] {
            let role: String? = AXAttribute.value(list, kAXRoleAttribute)
            guard role == kAXListRole else { continue }
            for element in AXAttribute.elements(list, kAXChildrenAttribute) ?? [] {
                var raw: CFArray?
                guard AXUIElementCopyMultipleAttributeValues(element, tileAttributes, [], &raw) == .success,
                      let values = raw as? [AnyObject], values.count == 5 else { continue }
                var origin = CGPoint.zero
                guard CFGetTypeID(values[0]) == AXValueGetTypeID(),
                      AXValueGetValue(unsafeBitCast(values[0], to: AXValue.self), .cgPoint, &origin) else { continue }
                let url = values[1] as? URL
                let subrole = values[4] as? String
                let running = (values[3] as? NSNumber)?.boolValue ?? false
                tiles.append(SystemDockTile(
                    path: url?.standardizedFileURL.path,
                    title: values[2] as? String,
                    origin: origin,
                    isRunningApplication: subrole == "AXApplicationDockItem" && running
                ))
            }
        }
        return tiles
    }
}
