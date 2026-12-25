import AppKit

/// Quits whenever it is asked to, whatever it has open.
///
/// macOS doesn't let an app quit while it shows a sheet or an alert, in case that is about something
/// unsaved: not from its menu, nor when logging out. OrbDock never has anything unsaved, and the sheet
/// that installs an update is itself open when OrbDock has to quit for it.
final class OrbDockApplication: NSApplication {
    override func finishLaunching() {
        letQuitWithSheetsOpen()
        super.finishLaunching()
    }

    override func runModal(for window: NSWindow) -> NSApplication.ModalResponse {
        window.preventsApplicationTerminationWhenModal = false
        return super.runModal(for: window)
    }
}

extension NSApplication {
    func letQuitWithSheetsOpen() {
        NotificationCenter.default.addObserver(
            forName: NSWindow.willBeginSheetNotification, object: nil, queue: .main
        ) { notification in
            let window = notification.object as? NSWindow
            // The window only has the sheet once it has begun.
            DispatchQueue.main.async { window?.attachedSheet?.preventsApplicationTerminationWhenModal = false }
        }
    }
}

/// Restarts OrbDock (some privacy grants, like Screen Recording, apply on the next launch).
enum AppRelauncher {
    private(set) static var isRelaunching = false

    /// A shell function that returns once the process `$1` is gone. The next OrbDock may only be
    /// opened then: before, macOS would bring back the old one, or have two of them running. One
    /// still there after five seconds is stuck, and is stopped.
    static let waitForExit = """
    wait_for_exit() {
        for try in $(seq 1 100); do
            kill -0 "$1" 2>/dev/null || return 0
            [ "$try" -ne 50 ] || kill -9 "$1" 2>/dev/null || true
            sleep 0.1
        done
        return 1
    }
    """

    static func relaunch() {
        isRelaunching = true
        let script = """
        \(waitForExit)
        wait_for_exit "$1"
        /usr/bin/open "$0"
        """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        // Bundle path and PID are passed as $0 / $1 so they never need shell quoting.
        process.arguments = ["-c", script, Bundle.main.bundlePath, "\(ProcessInfo.processInfo.processIdentifier)"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            NSApp.terminate(nil)
        } catch {
            isRelaunching = false
        }
    }
}
