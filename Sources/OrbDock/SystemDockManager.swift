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
        LiveDockValues.read().isShrunkByOrbDock
    }

    /// The `com.apple.dock` values OrbDock changes, as they are right now (nil when not set).
    struct LiveDockValues: Equatable {
        var autohide: Bool?
        var delay: Double?
        var modifier: Double?
        var tileSize: Double?
        var magnification: Bool?

        /// Already hidden the way only OrbDock hides it.
        var isHiddenByOrbDock: Bool { autohide == true && (delay ?? 0) >= 100 }

        var isShrunkByOrbDock: Bool {
            guard let tileSize else { return false }
            return tileSize > 0 && tileSize <= SystemDockManager.shrunkTileSize + 0.5 && magnification != true
        }

        static func read() -> LiveDockValues {
            let dock = UserDefaults(suiteName: "com.apple.dock")
            return LiveDockValues(
                autohide: dock?.object(forKey: "autohide") as? Bool,
                delay: (dock?.object(forKey: "autohide-delay") as? NSNumber)?.doubleValue,
                modifier: (dock?.object(forKey: "autohide-time-modifier") as? NSNumber)?.doubleValue,
                tileSize: (dock?.object(forKey: "tilesize") as? NSNumber)?.doubleValue,
                magnification: (dock?.object(forKey: "magnification") as? NSNumber)?.boolValue
            )
        }
    }

    /// The user's genuine pre-OrbDock state. The autohide values are saved once; the icon size and
    /// magnification are added to an older backup that predates them (OrbDock never touched those,
    /// so they are still the user's own).
    ///
    /// With no backup but a Dock that OrbDock already hid (its settings were deleted, say), the live
    /// values are OrbDock's own: they count as unset, so restoring gives a normal Dock again.
    static func backup(existing: DockBackup?, live: LiveDockValues) -> DockBackup {
        var genuine = live
        if existing == nil, live.isHiddenByOrbDock {
            genuine.autohide = nil
            genuine.delay = nil
            genuine.modifier = nil
            if live.isShrunkByOrbDock {
                genuine.tileSize = nil
                genuine.magnification = nil
            }
        }
        var backup = existing ?? DockBackup(
            hadAutohide: genuine.autohide != nil,
            autohideValue: genuine.autohide ?? false,
            hadDelay: genuine.delay != nil,
            delayValue: genuine.delay ?? 0,
            hadModifier: genuine.modifier != nil,
            modifierValue: genuine.modifier ?? 0.5
        )
        if backup.tileSize == nil {
            backup.tileSize = StoredValue(isSet: genuine.tileSize != nil, value: genuine.tileSize ?? 0)
        }
        if backup.magnification == nil {
            backup.magnification = StoredValue(isSet: genuine.magnification != nil, value: genuine.magnification ?? false)
        }
        return backup
    }

    private func applyCompleteHide() -> String? {
        let backup = Self.backup(existing: storedBackup, live: .read())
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

    /// One `defaults` call that puts a `com.apple.dock` value back.
    struct RestoreStep: Equatable {
        let arguments: [String]
        /// Deleting a key that is already gone fails harmlessly; a write must succeed.
        let mustSucceed: Bool

        static func write(_ key: String, _ type: String, _ value: String) -> RestoreStep {
            RestoreStep(arguments: ["write", "com.apple.dock", key, type, value], mustSucceed: true)
        }

        static func delete(_ key: String) -> RestoreStep {
            RestoreStep(arguments: ["delete", "com.apple.dock", key], mustSucceed: false)
        }
    }

    static func restoreSteps(from backup: DockBackup?, live: LiveDockValues) -> [RestoreStep] {
        guard let backup else {
            // Safe standard macOS defaults if no backup existed. The icon size and magnification
            // go back too, but only when they are OrbDock's: otherwise they are the user's own.
            return [.delete("autohide-delay"), .delete("autohide-time-modifier")]
                + (live.isShrunkByOrbDock ? [.delete("tilesize"), .delete("magnification")] : [])
                + [.write("autohide", "-bool", "false")]
        }
        var steps: [RestoreStep] = [
            backup.hadAutohide ? .write("autohide", "-bool", backup.autohideValue ? "true" : "false") : .delete("autohide"),
            backup.hadDelay ? .write("autohide-delay", "-float", "\(backup.delayValue)") : .delete("autohide-delay"),
            backup.hadModifier
                ? .write("autohide-time-modifier", "-float", "\(backup.modifierValue)")
                : .delete("autohide-time-modifier"),
        ]
        if let tileSize = backup.tileSize {
            steps.append(tileSize.isSet ? .write("tilesize", "-float", "\(tileSize.value)") : .delete("tilesize"))
        }
        if let magnification = backup.magnification {
            steps.append(magnification.isSet
                ? .write("magnification", "-bool", magnification.value ? "true" : "false")
                : .delete("magnification"))
        }
        return steps
    }

    private func restoreOriginalDock() -> String? {
        var failed = false
        for step in Self.restoreSteps(from: storedBackup, live: .read()) {
            let status = runCommand("/usr/bin/defaults", step.arguments)
            if step.mustSucceed, status != 0 { failed = true }
        }
        UserDefaults.standard.removeObject(forKey: backupKey)

        if runCommand("/usr/bin/killall", ["Dock"]) != 0 {
            failed = true
        }
        return failed ? "恢复原生 Dock 时部分命令执行失败，可在终端运行 \(Self.manualRecoveryCommand)" : nil
    }

    /// Undoes everything OrbDock changes, by hand. The README lists the same command.
    static let manualRecoveryCommand = [
        "defaults delete com.apple.dock autohide-delay",
        "defaults delete com.apple.dock autohide-time-modifier",
        "defaults delete com.apple.dock tilesize",
        "defaults delete com.apple.dock magnification",
        "defaults write com.apple.dock autohide -bool false",
        "killall Dock",
    ].joined(separator: "; ")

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
