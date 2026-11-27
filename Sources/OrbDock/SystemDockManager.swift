import Combine
import Foundation

/// Safely hides and restores the native macOS Dock using sanctioned `com.apple.dock` preferences.
/// Always backs up the user's original Dock preferences before modifying them.
final class SystemDockManager: ObservableObject {
    static let shared = SystemDockManager()

    @Published private(set) var isSystemDockHidden: Bool = false
    @Published private(set) var isBusy: Bool = false

    private let backupKey = "orbdock.systemDockBackup.v1"

    struct DockBackup: Codable {
        let hadAutohide: Bool
        let autohideValue: Bool
        let hadDelay: Bool
        let delayValue: Double
        let hadModifier: Bool
        let modifierValue: Double
    }

    private init() {
        syncStateFromSystem()
    }

    func syncStateFromSystem() {
        let dockDefaults = UserDefaults(suiteName: "com.apple.dock")
        let autohide = dockDefaults?.bool(forKey: "autohide") ?? false
        let delay = dockDefaults?.double(forKey: "autohide-delay") ?? 0
        isSystemDockHidden = autohide && delay >= 100.0
    }

    func setSystemDockHidden(_ hide: Bool) {
        guard !isBusy else { return }
        isBusy = true

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            if hide {
                self.applyCompleteHide()
            } else {
                self.restoreOriginalDock()
            }

            DispatchQueue.main.async {
                self.syncStateFromSystem()
                self.isBusy = false
            }
        }
    }

    /// Synchronous restore for app termination when `restoreSystemDockOnQuit` is enabled.
    func restoreSynchronouslyIfHidden() {
        syncStateFromSystem()
        guard isSystemDockHidden else { return }
        restoreOriginalDock()
        isSystemDockHidden = false
    }

    private func applyCompleteHide() {
        // Save backup only once (before we overwrite) so we preserve the user's genuine pre-OrbDock state
        if UserDefaults.standard.data(forKey: backupKey) == nil {
            let dockDefaults = UserDefaults(suiteName: "com.apple.dock")
            let autohideObj = dockDefaults?.object(forKey: "autohide")
            let delayObj = dockDefaults?.object(forKey: "autohide-delay")
            let modObj = dockDefaults?.object(forKey: "autohide-time-modifier")

            let backup = DockBackup(
                hadAutohide: autohideObj != nil,
                autohideValue: (autohideObj as? Bool) ?? false,
                hadDelay: delayObj != nil,
                delayValue: (delayObj as? Double) ?? 0.0,
                hadModifier: modObj != nil,
                modifierValue: (modObj as? Double) ?? 0.5
            )
            if let data = try? JSONEncoder().encode(backup) {
                UserDefaults.standard.set(data, forKey: backupKey)
            }
        }

        // Set autohide = true and autohide-delay = 1000s so pointer hits at the bottom never pop up native Dock
        runCommand("/usr/bin/defaults", ["write", "com.apple.dock", "autohide", "-bool", "true"])
        runCommand("/usr/bin/defaults", ["write", "com.apple.dock", "autohide-delay", "-float", "1000"])
        runCommand("/usr/bin/defaults", ["write", "com.apple.dock", "autohide-time-modifier", "-float", "0"])
        runCommand("/usr/bin/killall", ["Dock"])
    }

    private func restoreOriginalDock() {
        if let data = UserDefaults.standard.data(forKey: backupKey),
           let backup = try? JSONDecoder().decode(DockBackup.self, from: data) {
            if backup.hadAutohide {
                runCommand("/usr/bin/defaults", ["write", "com.apple.dock", "autohide", "-bool", backup.autohideValue ? "true" : "false"])
            } else {
                runCommand("/usr/bin/defaults", ["delete", "com.apple.dock", "autohide"])
            }

            if backup.hadDelay {
                runCommand("/usr/bin/defaults", ["write", "com.apple.dock", "autohide-delay", "-float", "\(backup.delayValue)"])
            } else {
                runCommand("/usr/bin/defaults", ["delete", "com.apple.dock", "autohide-delay"])
            }

            if backup.hadModifier {
                runCommand("/usr/bin/defaults", ["write", "com.apple.dock", "autohide-time-modifier", "-float", "\(backup.modifierValue)"])
            } else {
                runCommand("/usr/bin/defaults", ["delete", "com.apple.dock", "autohide-time-modifier"])
            }

            UserDefaults.standard.removeObject(forKey: backupKey)
        } else {
            // Safe standard macOS defaults if no backup existed
            runCommand("/usr/bin/defaults", ["delete", "com.apple.dock", "autohide-delay"])
            runCommand("/usr/bin/defaults", ["delete", "com.apple.dock", "autohide-time-modifier"])
            runCommand("/usr/bin/defaults", ["write", "com.apple.dock", "autohide", "-bool", "false"])
        }

        runCommand("/usr/bin/killall", ["Dock"])
    }

    @discardableResult
    private func runCommand(_ launchPath: String, _ arguments: [String]) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: launchPath)
        process.arguments = arguments
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus
        } catch {
            return -1
        }
    }
}
