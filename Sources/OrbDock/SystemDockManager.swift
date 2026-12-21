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
        /// The Dock's own icon size and magnification, shrunk while OrbDock takes over. Older
        /// backups don't have them (they decode as nil) and get them on the next takeover.
        var tileSize: StoredValue<Double>?
        var magnification: StoredValue<Bool>?
    }

    /// A `com.apple.dock` value as it was: set to `value`, or not set at all.
    struct StoredValue<Value: Codable>: Codable {
        let isSet: Bool
        let value: Value
    }

    /// While hidden, the system Dock still pops an app's icon out of the screen edge when the app
    /// asks for attention (OrbDock watches those hops to bounce its own icon). At the smallest
    /// icon size, with magnification off, that peek is a barely visible sliver.
    static let shrunkTileSize: Double = 16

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
            // Also catches a Dock hidden by an older OrbDock that never shrank its icons.
            if !isSystemDockHidden || !isSystemDockShrunk {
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

    var isSystemDockShrunk: Bool {
        let dockDefaults = UserDefaults(suiteName: "com.apple.dock")
        let tileSize = dockDefaults?.double(forKey: "tilesize") ?? 0
        let magnifies = dockDefaults?.bool(forKey: "magnification") ?? false
        return tileSize > 0 && tileSize <= Self.shrunkTileSize + 0.5 && !magnifies
    }

    private func applyCompleteHide() -> String? {
        // Back up the user's genuine pre-OrbDock state before overwriting anything. The autohide
        // values are saved once; the icon size and magnification are added to an older backup
        // that predates them (OrbDock never touched those, so they are still the user's own).
        let dockDefaults = UserDefaults(suiteName: "com.apple.dock")
        var backup = storedBackup ?? DockBackup(
            hadAutohide: dockDefaults?.object(forKey: "autohide") != nil,
            autohideValue: dockDefaults?.object(forKey: "autohide") as? Bool ?? false,
            hadDelay: dockDefaults?.object(forKey: "autohide-delay") != nil,
            delayValue: (dockDefaults?.object(forKey: "autohide-delay") as? NSNumber)?.doubleValue ?? 0,
            hadModifier: dockDefaults?.object(forKey: "autohide-time-modifier") != nil,
            modifierValue: (dockDefaults?.object(forKey: "autohide-time-modifier") as? NSNumber)?.doubleValue ?? 0.5
        )
        if backup.tileSize == nil {
            let tileSize = dockDefaults?.object(forKey: "tilesize") as? NSNumber
            backup.tileSize = StoredValue(isSet: tileSize != nil, value: tileSize?.doubleValue ?? 0)
        }
        if backup.magnification == nil {
            let magnification = dockDefaults?.object(forKey: "magnification") as? NSNumber
            backup.magnification = StoredValue(isSet: magnification != nil, value: magnification?.boolValue ?? false)
        }
        if let data = try? JSONEncoder().encode(backup) {
            UserDefaults.standard.set(data, forKey: backupKey)
        }

        // Set autohide = true and autohide-delay = 1000s so pointer hits at the bottom never pop up native Dock
        let statuses = [
            runCommand("/usr/bin/defaults", ["write", "com.apple.dock", "autohide", "-bool", "true"]),
            runCommand("/usr/bin/defaults", ["write", "com.apple.dock", "autohide-delay", "-float", "1000"]),
            runCommand("/usr/bin/defaults", ["write", "com.apple.dock", "autohide-time-modifier", "-float", "0"]),
            runCommand("/usr/bin/defaults", ["write", "com.apple.dock", "tilesize", "-float", "\(Self.shrunkTileSize)"]),
            runCommand("/usr/bin/defaults", ["write", "com.apple.dock", "magnification", "-bool", "false"]),
            runCommand("/usr/bin/killall", ["Dock"]),
        ]
        if statuses.contains(where: { $0 != 0 }) {
            return "修改原生 Dock 配置失败（defaults/killall 返回非零状态），请检查系统权限。"
        }
        return nil
    }

    private var storedBackup: DockBackup? {
        UserDefaults.standard.data(forKey: backupKey).flatMap { try? JSONDecoder().decode(DockBackup.self, from: $0) }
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

            if let tileSize = backup.tileSize {
                if tileSize.isSet {
                    failed = failed || runCommand("/usr/bin/defaults", ["write", "com.apple.dock", "tilesize", "-float", "\(tileSize.value)"]) != 0
                } else {
                    _ = runCommand("/usr/bin/defaults", ["delete", "com.apple.dock", "tilesize"])
                }
            }

            if let magnification = backup.magnification {
                if magnification.isSet {
                    failed = failed || runCommand("/usr/bin/defaults", ["write", "com.apple.dock", "magnification", "-bool", magnification.value ? "true" : "false"]) != 0
                } else {
                    _ = runCommand("/usr/bin/defaults", ["delete", "com.apple.dock", "magnification"])
                }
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
