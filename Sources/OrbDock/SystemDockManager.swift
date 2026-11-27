import Combine
import Foundation

/// Safely hides and restores the native macOS Dock using sanctioned `com.apple.dock` preferences.
/// Persists user intent (`wantsSystemDockHidden`) and serializes all Dock mutations to prevent
/// races across toggles, crashes, `⌘⌥D` changes, and self-updates.
final class SystemDockManager: ObservableObject {
    static let shared = SystemDockManager()

    @Published private(set) var isSystemDockHidden: Bool = false
    @Published private(set) var isBusy: Bool = false
    @Published private(set) var lastErrorMessage: String? = nil

    private let backupKey = "orbdock.systemDockBackup.v1"
    private let wantsHiddenKey = "orbdock.wantsSystemDockHidden.v1"
    private let workQueue = DispatchQueue(label: "com.orbdock.systemDockQueue", qos: .userInitiated)

    var wantsSystemDockHidden: Bool {
        get { UserDefaults.standard.bool(forKey: wantsHiddenKey) }
        set { UserDefaults.standard.set(newValue, forKey: wantsHiddenKey) }
    }

    var hasActiveBackup: Bool {
        UserDefaults.standard.data(forKey: backupKey) != nil
    }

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
        let hiddenNow = autohide && delay >= 100.0
        if isSystemDockHidden != hiddenNow {
            isSystemDockHidden = hiddenNow
        }
    }

    /// Reconciles persisted user intent on launch:
    /// - If the user wants the system Dock hidden, re-applies hide (e.g. after a quit-restore cycle).
    /// - If the user does NOT want it hidden, but a backup still exists (e.g. after a crash/SIGKILL), restores it cleanly.
    func reconcileOnLaunch() {
        syncStateFromSystem()
        if wantsSystemDockHidden {
            if !isSystemDockHidden {
                setSystemDockHidden(true)
            }
        } else if hasActiveBackup {
            setSystemDockHidden(false)
        }
    }

    func setSystemDockHidden(_ hide: Bool) {
        guard !isBusy else { return }
        wantsSystemDockHidden = hide
        isBusy = true
        lastErrorMessage = nil

        workQueue.async { [weak self] in
            guard let self else { return }
            let errorText: String?
            if hide {
                errorText = self.applyCompleteHide()
            } else {
                errorText = self.restoreOriginalDock()
            }

            DispatchQueue.main.async {
                self.syncStateFromSystem()
                self.lastErrorMessage = errorText
                self.isBusy = false
            }
        }
    }

    /// Synchronous, serialized restore for app termination when `restoreSystemDockOnQuit` is enabled.
    /// Restores whenever either a backup exists or the system Dock is currently hidden (handles `⌘⌥D` edge case).
    /// Note: does NOT clear `wantsSystemDockHidden` so relaunching OrbDock re-applies the user's preference.
    func restoreSynchronouslyIfNeeded() {
        workQueue.sync {
            let dockDefaults = UserDefaults(suiteName: "com.apple.dock")
            let autohide = dockDefaults?.bool(forKey: "autohide") ?? false
            let delay = dockDefaults?.double(forKey: "autohide-delay") ?? 0
            let shouldRestore = self.hasActiveBackup || (autohide && delay >= 100.0)
            guard shouldRestore else { return }
            _ = self.restoreOriginalDock()
        }
        isSystemDockHidden = false
    }

    private func applyCompleteHide() -> String? {
        // Save backup only once (before we overwrite) so we preserve the user's genuine pre-OrbDock state
        if !hasActiveBackup {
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
        let s1 = runCommand("/usr/bin/defaults", ["write", "com.apple.dock", "autohide", "-bool", "true"])
        let s2 = runCommand("/usr/bin/defaults", ["write", "com.apple.dock", "autohide-delay", "-float", "1000"])
        let s3 = runCommand("/usr/bin/defaults", ["write", "com.apple.dock", "autohide-time-modifier", "-float", "0"])
        let s4 = runCommand("/usr/bin/killall", ["Dock"])
        if s1 != 0 || s2 != 0 || s3 != 0 || s4 != 0 {
            return "修改原生 Dock 配置失败（defaults/killall 返回非零状态），请检查系统权限。"
        }
        return nil
    }

    private func restoreOriginalDock() -> String? {
        var failed = false
        if let data = UserDefaults.standard.data(forKey: backupKey),
           let backup = try? JSONDecoder().decode(DockBackup.self, from: data) {
            if backup.hadAutohide {
                failed = failed || runCommand("/usr/bin/defaults", ["write", "com.apple.dock", "autohide", "-bool", backup.autohideValue ? "true" : "false"]) != 0
            } else {
                _ = runCommand("/usr/bin/defaults", ["delete", "com.apple.dock", "autohide"])
            }

            if backup.hadDelay {
                failed = failed || runCommand("/usr/bin/defaults", ["write", "com.apple.dock", "autohide-delay", "-float", "\(backup.delayValue)"]) != 0
            } else {
                _ = runCommand("/usr/bin/defaults", ["delete", "com.apple.dock", "autohide-delay"])
            }

            if backup.hadModifier {
                failed = failed || runCommand("/usr/bin/defaults", ["write", "com.apple.dock", "autohide-time-modifier", "-float", "\(backup.modifierValue)"]) != 0
            } else {
                _ = runCommand("/usr/bin/defaults", ["delete", "com.apple.dock", "autohide-time-modifier"])
            }

            UserDefaults.standard.removeObject(forKey: backupKey)
        } else {
            // Safe standard macOS defaults if no backup existed
            _ = runCommand("/usr/bin/defaults", ["delete", "com.apple.dock", "autohide-delay"])
            _ = runCommand("/usr/bin/defaults", ["delete", "com.apple.dock", "autohide-time-modifier"])
            failed = failed || runCommand("/usr/bin/defaults", ["write", "com.apple.dock", "autohide", "-bool", "false"]) != 0
        }

        if runCommand("/usr/bin/killall", ["Dock"]) != 0 {
            failed = true
        }
        return failed ? "恢复原生 Dock 时部分命令执行失败，可在终端运行 defaults delete com.apple.dock autohide-delay && killall Dock。" : nil
    }

    @discardableResult
    private func runCommand(_ launchPath: String, _ arguments: [String]) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: launchPath)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus
        } catch {
            return -1
        }
    }
}
