import Combine
import Foundation

/// Hides the native macOS Dock while OrbDock stands in for it, and puts it back exactly as it was.
///
/// Three things keep it out of sight:
/// - Auto-hide with an endless delay, so pushing against the screen edge never brings it up.
/// - No attention bounces, which would have icons jump out of the edge (OrbDock hears of those
///   requests itself, see `DockAttentionService`).
/// - The smallest size there is, on OrbDock's own edge. Mission Control and App Exposé show the Dock
///   whatever its settings say, and no other app may forbid it; at 1 pt it is a sliver that
///   OrbDock covers completely (see `DockController.systemDockChanged`).
///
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
    private let controls = SystemDockControls.system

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
        /// What later versions of OrbDock came to change as well. Older backups don't have them
        /// (they decode as nil) and get them on the next takeover.
        var tileSize: StoredValue<Double>?
        var magnification: StoredValue<Bool>?
        var orientation: StoredValue<String>?
        var noBouncing: StoredValue<Bool>?
    }

    /// A `com.apple.dock` value as it was: set to `value`, or not set at all.
    struct StoredValue<Value: Codable>: Codable {
        let isSet: Bool
        let value: Value

        init(isSet: Bool, value: Value) {
            self.isSet = isSet
            self.value = value
        }

        init(_ live: Value?, unset: Value) {
            self.init(isSet: live != nil, value: live ?? unset)
        }

        var live: Value? { isSet ? value : nil }
    }

    /// The smallest icons the Dock draws.
    static let hiddenTileSize: Double = 1
    /// OrbDock up to 1.4 left the hidden Dock at this size.
    private static let formerHiddenTileSize: Double = 16
    private static let endlessDelay: Double = 1000

    private init() {
        syncStateFromSystem()
    }

    func syncStateFromSystem() {
        let hiddenNow = LiveDockValues.read().isHiddenByOrbDock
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
            // Also catches a Dock hidden by an older OrbDock, which did less to keep it out of sight.
            if !LiveDockValues.read().isFullyTakenOver(edge: OrbDockSettings.shared.dockEdge) {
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
        let edge = OrbDockSettings.shared.dockEdge

        workQueue.async { [weak self] in
            guard let self else { return }
            let errorText = hide ? self.takeOver(edge: edge) : self.restoreOriginalDock()

            DispatchQueue.main.async {
                self.syncStateFromSystem()
                self.lastErrorMessage = errorText
                self.isBusy = false
            }
        }
    }

    /// Keeps the hidden Dock on the edge OrbDock is on, where OrbDock can cover it.
    func follow(edge: DockEdge) {
        workQueue.async { [weak self] in
            guard let controls = self?.controls else { return }
            var values = LiveDockValues.read()
            guard values.isHiddenByOrbDock, values.orientation != edge.rawValue else { return }
            controls.setEdge(edge)
            values.orientation = edge.rawValue
            values.write()
        }
    }

    /// `⌘⌥D` and System Settings can turn auto-hide off behind OrbDock's back, which would leave the
    /// sliver of a Dock sitting on screen. For as long as OrbDock is to hide it, it goes away again.
    func reassertHidden() {
        guard wantsSystemDockHidden,
              !LiveDockValues.read().isFullyTakenOver(edge: OrbDockSettings.shared.dockEdge) else { return }
        setSystemDockHidden(true)
    }

    /// Closes Mission Control or App Exposé, as choosing something in the system Dock does. Only
    /// call this while one of them is open.
    func leaveMissionControl() {
        controls?.toggleMissionControl()
    }

    /// Where the native Dock is, hidden or not (origin at the top left of the primary display).
    var frameOnScreen: CGRect? { controls?.frame }

    /// Synchronous, serialized restore for app termination when `restoreSystemDockOnQuit` is enabled.
    /// Restores whenever either a backup exists or the system Dock is currently hidden (handles `⌘⌥D` edge case).
    /// Note: does NOT clear `wantsSystemDockHidden` so relaunching OrbDock re-applies the user's preference.
    func restoreSynchronouslyIfNeeded() {
        workQueue.sync {
            guard self.hasActiveBackup || LiveDockValues.read().isHiddenByOrbDock else { return }
            _ = self.restoreOriginalDock()
        }
        isSystemDockHidden = false
    }

    // MARK: - Values

    /// The `com.apple.dock` values OrbDock changes, as they are right now (nil when not set).
    struct LiveDockValues: Equatable {
        var autohide: Bool?
        var delay: Double?
        /// No longer changed, but OrbDock up to 1.4 did, and what it found has to be put back.
        var modifier: Double?
        var tileSize: Double?
        var magnification: Bool?
        var orientation: String?
        var noBouncing: Bool?

        /// Already hidden the way only OrbDock hides it.
        var isHiddenByOrbDock: Bool { autohide == true && (delay ?? 0) >= 100 }

        var isShrunkByOrbDock: Bool {
            guard let tileSize else { return false }
            return tileSize > 0 && tileSize <= SystemDockManager.formerHiddenTileSize + 0.5 && magnification != true
        }

        func isFullyTakenOver(edge: DockEdge) -> Bool {
            self == SystemDockManager.takenOver(edge: edge, modifier: modifier)
        }

        private static let domain = "com.apple.dock" as CFString

        private enum Key {
            static let autohide = "autohide"
            static let delay = "autohide-delay"
            static let modifier = "autohide-time-modifier"
            static let tileSize = "tilesize"
            static let magnification = "magnification"
            static let orientation = "orientation"
            static let noBouncing = "no-bouncing"
        }

        static func read() -> LiveDockValues {
            CFPreferencesAppSynchronize(domain)
            func value(_ key: String) -> Any? { CFPreferencesCopyAppValue(key as CFString, domain) }
            func number(_ key: String) -> NSNumber? { value(key) as? NSNumber }
            return LiveDockValues(
                autohide: number(Key.autohide)?.boolValue,
                delay: number(Key.delay)?.doubleValue,
                modifier: number(Key.modifier)?.doubleValue,
                tileSize: number(Key.tileSize)?.doubleValue,
                magnification: number(Key.magnification)?.boolValue,
                orientation: value(Key.orientation) as? String,
                noBouncing: number(Key.noBouncing)?.boolValue
            )
        }

        func write() {
            let values: [String: Any?] = [
                Key.autohide: autohide, Key.delay: delay, Key.modifier: modifier, Key.tileSize: tileSize,
                Key.magnification: magnification, Key.orientation: orientation, Key.noBouncing: noBouncing,
            ]
            for (key, value) in values {
                CFPreferencesSetAppValue(key as CFString, value as CFPropertyList?, Self.domain)
            }
            CFPreferencesAppSynchronize(Self.domain)
        }
    }

    /// The Dock as OrbDock keeps it while it is hidden.
    static func takenOver(edge: DockEdge, modifier: Double?) -> LiveDockValues {
        LiveDockValues(
            autohide: true, delay: endlessDelay, modifier: modifier, tileSize: hiddenTileSize,
            magnification: false, orientation: edge.rawValue, noBouncing: true
        )
    }

    /// The Dock as it was before OrbDock, going by what is in place now when there is no backup.
    static func original(from backup: DockBackup?, live: LiveDockValues) -> LiveDockValues {
        // What the backup says nothing of is as it is now, except for what OrbDock itself put there.
        let genuine = genuine(live)
        guard let backup else {
            var values = genuine
            // Whoever asks to have the Dock back wants to see it.
            values.autohide = false
            values.delay = nil
            values.modifier = nil
            return values
        }
        return LiveDockValues(
            autohide: backup.hadAutohide ? backup.autohideValue : nil,
            delay: backup.hadDelay ? backup.delayValue : nil,
            modifier: backup.hadModifier ? backup.modifierValue : nil,
            tileSize: backup.tileSize.map(\.live) ?? genuine.tileSize,
            magnification: backup.magnification.map(\.live) ?? genuine.magnification,
            orientation: backup.orientation.map(\.live) ?? genuine.orientation,
            noBouncing: backup.noBouncing.map(\.live) ?? genuine.noBouncing
        )
    }

    /// The live values without OrbDock's own among them, which count as not set.
    private static func genuine(_ live: LiveDockValues) -> LiveDockValues {
        guard live.isHiddenByOrbDock else { return live }
        var values = live
        values.autohide = nil
        values.delay = nil
        values.modifier = nil
        if live.isShrunkByOrbDock {
            values.tileSize = nil
            values.magnification = nil
        }
        if live.tileSize == hiddenTileSize {
            values.orientation = nil
            values.noBouncing = nil
        }
        return values
    }

    /// The user's genuine pre-OrbDock state. The autohide values are saved once; what an older
    /// backup lacks is added to it (the OrbDock that made it never touched those, so they are still
    /// the user's own).
    ///
    /// With no backup but a Dock that OrbDock already hid (its settings were deleted, say), the live
    /// values are OrbDock's own: they count as unset, so restoring gives a normal Dock again.
    static func backup(existing: DockBackup?, live: LiveDockValues) -> DockBackup {
        let genuine = existing == nil ? genuine(live) : live
        var backup = existing ?? DockBackup(
            hadAutohide: genuine.autohide != nil,
            autohideValue: genuine.autohide ?? false,
            hadDelay: genuine.delay != nil,
            delayValue: genuine.delay ?? 0,
            hadModifier: genuine.modifier != nil,
            modifierValue: genuine.modifier ?? 0.5
        )
        backup.tileSize = backup.tileSize ?? StoredValue(genuine.tileSize, unset: 0)
        backup.magnification = backup.magnification ?? StoredValue(genuine.magnification, unset: false)
        backup.orientation = backup.orientation ?? StoredValue(genuine.orientation, unset: DockEdge.bottom.rawValue)
        backup.noBouncing = backup.noBouncing ?? StoredValue(genuine.noBouncing, unset: false)
        return backup
    }

    private var storedBackup: DockBackup? {
        UserDefaults.standard.data(forKey: backupKey).flatMap { try? JSONDecoder().decode(DockBackup.self, from: $0) }
    }

    // MARK: - Changing The Dock

    private func takeOver(edge: DockEdge) -> String? {
        let live = LiveDockValues.read()
        let backup = Self.backup(existing: storedBackup, live: live)
        if let data = try? JSONEncoder().encode(backup) {
            UserDefaults.standard.set(data, forKey: backupKey)
        }
        let target = Self.takenOver(edge: edge, modifier: Self.original(from: backup, live: live).modifier)
        return change(live, to: target) ? nil : "修改原生 Dock 配置失败，请检查系统权限。"
    }

    private func restoreOriginalDock() -> String? {
        let live = LiveDockValues.read()
        let restored = change(live, to: Self.original(from: storedBackup, live: live))
        UserDefaults.standard.removeObject(forKey: backupKey)
        return restored ? nil : "恢复原生 Dock 时部分设置未能还原，可在终端运行 \(Self.manualRecoveryCommand)"
    }

    /// Changes the running Dock in place. Restarting it is the fallback, for a macOS where that
    /// doesn't work, and for the one value it only reads as it starts.
    private func change(_ live: LiveDockValues, to target: LiveDockValues) -> Bool {
        if let controls, live.modifier == target.modifier {
            Self.apply(target, to: live, with: controls)
            if Self.settle(on: target) { return true }
        }
        target.write()
        return runCommand("/usr/bin/killall", ["Dock"]) == 0
    }

    /// How long the Dock takes to slide off the screen.
    private static let slideDuration: TimeInterval = 0.5

    /// Resizes and moves the Dock only while it is off screen, so all there is to see is the Dock
    /// sliding away, or sliding back as it was.
    private static func apply(_ target: LiveDockValues, to live: LiveDockValues, with controls: SystemDockControls) {
        let hides = target.autohide == true
        controls.setAutohideDelay(target.delay ?? SystemDockControls.Default.autohideDelay)
        if hides, live.autohide != true {
            controls.setAutohide(true)
            Thread.sleep(forTimeInterval: slideDuration)
        }
        if target.orientation != live.orientation {
            controls.setEdge(target.orientation.flatMap(DockEdge.init) ?? .bottom)
        }
        if target.tileSize != live.tileSize {
            controls.setTileSize(target.tileSize ?? SystemDockControls.Default.tileSize)
        }
        if target.magnification != live.magnification {
            controls.setMagnification(target.magnification ?? false)
        }
        if !hides { controls.setAutohide(false) }
    }

    /// The Dock saves its settings as they change, in its own time. Writes the exact values over
    /// that (and removes those that weren't set) until they stay.
    private static func settle(on target: LiveDockValues) -> Bool {
        var unchanged = 0
        target.write()
        for _ in 0..<20 {
            Thread.sleep(forTimeInterval: 0.05)
            if LiveDockValues.read() == target {
                unchanged += 1
                if unchanged == 3 { return true }
            } else {
                unchanged = 0
                target.write()
            }
        }
        return false
    }

    /// Undoes everything OrbDock changes, by hand. The README lists the same command.
    static let manualRecoveryCommand = [
        "defaults delete com.apple.dock autohide-delay",
        "defaults delete com.apple.dock autohide-time-modifier",
        "defaults delete com.apple.dock tilesize",
        "defaults delete com.apple.dock magnification",
        "defaults delete com.apple.dock orientation",
        "defaults delete com.apple.dock no-bouncing",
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
