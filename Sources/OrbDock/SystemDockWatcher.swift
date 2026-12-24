import AppKit

/// Tells the moment the system Dock comes on screen, and when it is gone again.
///
/// Mission Control and App Exposé bring it up whatever its settings say. macOS announces neither to
/// other apps, but the window server does report when a given window is shown or hidden. Nothing
/// polls, and it doesn't matter which process draws Mission Control (it moved out of the Dock).
final class SystemDockWatcher {
    static let shared = SystemDockWatcher()

    /// Called on the main thread.
    var onChange: ((Bool) -> Void)?
    private(set) var isDockOnScreen = false

    private typealias ConnectionID = @convention(c) () -> Int32
    private typealias EventHandler = @convention(c) (UInt32, UnsafeMutableRawPointer?, Int, UnsafeMutableRawPointer?, Int32) -> Void
    private typealias RegisterHandler = @convention(c) (Int32, EventHandler, UInt32, UnsafeMutableRawPointer?) -> Int32
    private typealias RequestEvents = @convention(c) (Int32, UnsafePointer<CGWindowID>, Int32) -> Int32

    private enum WindowEvent {
        static let becameVisible: UInt32 = 815
        static let becameInvisible: UInt32 = 816
    }

    private static let attachRetries = 20
    private static let attachRetryDelay: TimeInterval = 0.5

    private var requestEvents: ((Set<CGWindowID>) -> Void)?
    private var dockWindows: Set<CGWindowID> = []
    private var visibleWindows: Set<CGWindowID> = []
    private var dockExit: DispatchSourceProcess?
    private var screenObserver: NSObjectProtocol?

    private init() {}

    func start() {
        guard requestEvents == nil,
              let connectionID = PrivateSymbol.find("SLSMainConnectionID", as: ConnectionID.self),
              let register = PrivateSymbol.find("SLSRegisterConnectionNotifyProc", as: RegisterHandler.self),
              let request = PrivateSymbol.find("SLSRequestNotificationsForWindows", as: RequestEvents.self) else { return }
        let connection = connectionID()
        let handler: EventHandler = { event, data, length, _, _ in
            guard let data, length >= MemoryLayout<CGWindowID>.size else { return }
            let window = data.loadUnaligned(as: CGWindowID.self)
            DispatchQueue.main.async {
                SystemDockWatcher.shared.window(window, isVisible: event == WindowEvent.becameVisible)
            }
        }
        for event in [WindowEvent.becameVisible, WindowEvent.becameInvisible] {
            guard register(connection, handler, event, nil) == 0 else { return }
        }
        requestEvents = { windows in
            _ = request(connection, Array(windows), Int32(windows.count))
        }
        // The Dock may make itself a new window for another arrangement of displays.
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.attach() }
        attach()
    }

    private func window(_ window: CGWindowID, isVisible: Bool) {
        guard dockWindows.contains(window) else { return }
        if isVisible { visibleWindows.insert(window) } else { visibleWindows.remove(window) }
        update()
    }

    private func update() {
        let onScreen = !visibleWindows.isEmpty
        guard onScreen != isDockOnScreen else { return }
        isDockOnScreen = onScreen
        onChange?(onScreen)
    }

    /// Finds the Dock's window and asks to be told about it. A Dock that has only just started
    /// doesn't have one yet.
    private func attach(retries: Int = attachRetries) {
        guard let requestEvents else { return }
        let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first
        let windows = dock.map { Self.dockWindows(of: $0.processIdentifier) } ?? [:]
        guard let dock, !windows.isEmpty else {
            guard retries > 0 else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.attachRetryDelay) { [weak self] in
                self?.attach(retries: retries - 1)
            }
            return
        }
        dockWindows = Set(windows.keys)
        visibleWindows = Set(windows.filter(\.value).keys)
        requestEvents(dockWindows)
        followRestart(of: dock.processIdentifier)
        update()
    }

    /// The Dock restarts now and then, with a new window.
    private func followRestart(of dock: pid_t) {
        guard dockExit?.handle != UInt(dock) else { return }
        dockExit?.cancel()
        let exit = DispatchSource.makeProcessSource(identifier: dock, eventMask: .exit, queue: .main)
        exit.setEventHandler { [weak self] in
            guard let self else { return }
            self.dockExit?.cancel()
            self.dockExit = nil
            self.dockWindows = []
            self.visibleWindows = []
            self.update()
            self.attach()
        }
        exit.resume()
        dockExit = exit
    }

    /// The Dock's windows at the Dock's own level, and whether each is on screen.
    private static func dockWindows(of dock: pid_t) -> [CGWindowID: Bool] {
        let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[CFString: Any]] ?? []
        var windows: [CGWindowID: Bool] = [:]
        for info in list where info[kCGWindowOwnerPID] as? pid_t == dock
            && info[kCGWindowLayer] as? Int == NSWindow.Level.orbDock.rawValue {
            guard let id = info[kCGWindowNumber] as? CGWindowID else { continue }
            windows[id] = info[kCGWindowIsOnscreen] as? Bool ?? false
        }
        return windows
    }
}
