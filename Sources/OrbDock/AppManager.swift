import AppKit
import Combine
import Foundation
import UniformTypeIdentifiers

struct PinnedAppRecord: Codable, Equatable {
    let bundleID: String?
    let path: String
}

final class AppManager: ObservableObject {
    static let shared = AppManager()

    @Published private(set) var pinnedItems: [DockItem] = []
    @Published private(set) var runningOnlyItems: [DockItem] = []
    @Published private(set) var userBackgroundItems: [DockItem] = []
    @Published private(set) var activeAppName: String = ""

    private let settings = OrbDockSettings.shared

    var visibleRunningOnlyItems: [DockItem] {
        let cap = max(1, settings.maxVisibleTransient)
        return Array(runningOnlyItems.prefix(cap))
    }

    var overflowRunningOnlyItems: [DockItem] {
        let cap = max(1, settings.maxVisibleTransient)
        guard runningOnlyItems.count > cap else { return [] }
        return Array(runningOnlyItems.dropFirst(cap))
    }

    var displayedItems: [DockItem] {
        pinnedItems + visibleRunningOnlyItems
    }

    var totalRunningRegularCount: Int {
        pinnedItems.filter { $0.isRunning && !$0.isBackgroundOnly }.count + runningOnlyItems.count
    }

    var totalRunningBackgroundCount: Int {
        pinnedItems.filter { $0.isRunning && $0.isBackgroundOnly }.count + userBackgroundItems.count
    }

    var totalRunningCount: Int {
        pinnedItems.filter(\.isRunning).count + runningOnlyItems.count
    }

    private let pinnedStorageKey = "orbdock.pinnedApps.v1"
    private var pinnedRecords: [PinnedAppRecord] = []
    private var iconCache: [String: NSImage] = [:]
    private var missingBundleLookupCache = Set<String>()
    private var lastActivatedAt: [String: Date] = [:]
    private var observers: [NSObjectProtocol] = []
    private var runningAppsObservation: NSKeyValueObservation?
    private var coalescedRefreshWorkItem: DispatchWorkItem?
    private var backgroundPollTimer: Timer?

    private init() {
        loadPinnedRecords()
        refresh()
        observeWorkspaceNotifications()
        startPeriodicBackgroundSync()
    }

    deinit {
        let nc = NSWorkspace.shared.notificationCenter
        for observer in observers {
            nc.removeObserver(observer)
        }
        runningAppsObservation?.invalidate()
        coalescedRefreshWorkItem?.cancel()
        backgroundPollTimer?.invalidate()
    }

    // MARK: - Persistence & System Dock Import

    private func loadPinnedRecords() {
        if let data = UserDefaults.standard.data(forKey: pinnedStorageKey),
           let decoded = try? JSONDecoder().decode([PinnedAppRecord].self, from: data),
           !decoded.isEmpty {
            pinnedRecords = decoded
            return
        }
        importFromSystemDock()
    }

    private func savePinnedRecords() {
        if let data = try? JSONEncoder().encode(pinnedRecords) {
            UserDefaults.standard.set(data, forKey: pinnedStorageKey)
        }
    }

    func importFromSystemDock() {
        missingBundleLookupCache.removeAll()
        var imported: [PinnedAppRecord] = []
        var seenKeys = Set<String>()

        func appendIfValid(url: URL) {
            let standardized = url.standardizedFileURL
            guard FileManager.default.fileExists(atPath: standardized.path) else { return }
            let bundle = Bundle(url: standardized)
            let bundleID = bundle?.bundleIdentifier
            let key = bundleID ?? standardized.path
            guard !seenKeys.contains(key) else { return }
            seenKeys.insert(key)
            imported.append(PinnedAppRecord(bundleID: bundleID, path: standardized.path))
        }

        appendIfValid(url: URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app"))

        if let dockDefaults = UserDefaults(suiteName: "com.apple.dock"),
           let persistentApps = dockDefaults.array(forKey: "persistent-apps") as? [[String: Any]] {
            for entry in persistentApps {
                guard let tileData = entry["tile-data"] as? [String: Any],
                      let fileData = tileData["file-data"] as? [String: Any],
                      let urlString = fileData["_CFURLString"] as? String else {
                    continue
                }
                if let url = URL(string: urlString), url.isFileURL {
                    appendIfValid(url: url)
                } else {
                    let cleaned = urlString
                        .replacingOccurrences(of: "file://", with: "")
                        .removingPercentEncoding ?? urlString
                    appendIfValid(url: URL(fileURLWithPath: cleaned))
                }
            }
        }

        if imported.count <= 1 {
            let fallbacks = [
                "/Applications/Safari.app",
                "/System/Applications/Notes.app",
                "/System/Applications/System Settings.app",
                "/System/Applications/Utilities/Terminal.app",
                "/System/Applications/Messages.app"
            ]
            for path in fallbacks {
                appendIfValid(url: URL(fileURLWithPath: path))
            }
        }

        if imported.count > 12 {
            imported = Array(imported.prefix(12))
        }

        pinnedRecords = imported
        savePinnedRecords()
        refresh()
    }

    // MARK: - Workspace Observation

    private func observeWorkspaceNotifications() {
        let nc = NSWorkspace.shared.notificationCenter
        let names: [NSNotification.Name] = [
            NSWorkspace.didLaunchApplicationNotification,
            NSWorkspace.didTerminateApplicationNotification,
            NSWorkspace.didActivateApplicationNotification,
            NSWorkspace.didHideApplicationNotification,
            NSWorkspace.didUnhideApplicationNotification
        ]

        for name in names {
            let token = nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                guard let self else { return }
                if name == NSWorkspace.didLaunchApplicationNotification {
                    self.missingBundleLookupCache.removeAll()
                }
                if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
                    let key = app.bundleIdentifier ?? app.bundleURL?.standardizedFileURL.path
                    if let key,
                       name == NSWorkspace.didActivateApplicationNotification ||
                       name == NSWorkspace.didLaunchApplicationNotification {
                        self.lastActivatedAt[key] = Date()
                    }
                }
                self.refresh()
            }
            observers.append(token)
        }

        // KVO detects accessory/background process changes immediately without fast polling
        runningAppsObservation = NSWorkspace.shared.observe(\.runningApplications, options: [.new]) { [weak self] _, _ in
            self?.scheduleCoalescedRefresh()
        }
    }

    private func scheduleCoalescedRefresh() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.coalescedRefreshWorkItem?.cancel()
            let work = DispatchWorkItem { [weak self] in
                self?.refresh()
            }
            self.coalescedRefreshWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
        }
    }

    private func startPeriodicBackgroundSync() {
        // Light safety net for external volume mounts / activationPolicy changes;
        // refresh() diffs before publishing so unchanged ticks trigger zero UI updates.
        backgroundPollTimer = Timer.scheduledTimer(withTimeInterval: 10.0, repeats: true) { [weak self] _ in
            self?.missingBundleLookupCache.removeAll()
            self?.refresh()
        }
    }

    func refresh() {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in
                self?.refreshOnMain()
            }
            return
        }
        refreshOnMain()
    }

    private func refreshOnMain() {
        let selfBundleID = Bundle.main.bundleIdentifier
        let selfPID = ProcessInfo.processInfo.processIdentifier

        let allRunning = NSWorkspace.shared.runningApplications.filter { app in
            if app.processIdentifier == selfPID { return false }
            if let selfBundleID, let bid = app.bundleIdentifier, bid == selfBundleID { return false }
            return !app.isTerminated
        }

        let frontmost = NSWorkspace.shared.frontmostApplication
        if let frontName = frontmost?.localizedName, frontmost?.processIdentifier != selfPID {
            if activeAppName != frontName {
                activeAppName = frontName
            }
            if let frontKey = frontmost?.bundleIdentifier ?? frontmost?.bundleURL?.standardizedFileURL.path {
                lastActivatedAt[frontKey] = lastActivatedAt[frontKey] ?? Date()
            }
        }

        var runningByBundleID: [String: NSRunningApplication] = [:]
        var runningByPath: [String: NSRunningApplication] = [:]
        var runningByAppBundleFromExec: [String: NSRunningApplication] = [:]

        for app in allRunning {
            if let bid = app.bundleIdentifier {
                if let existing = runningByBundleID[bid] {
                    if existing.activationPolicy != .regular && app.activationPolicy == .regular {
                        runningByBundleID[bid] = app
                    }
                } else {
                    runningByBundleID[bid] = app
                }
            }
            if let path = app.bundleURL?.standardizedFileURL.path {
                if let existing = runningByPath[path] {
                    if existing.activationPolicy != .regular && app.activationPolicy == .regular {
                        runningByPath[path] = app
                    }
                } else {
                    runningByPath[path] = app
                }
            }
            if let execPath = app.executableURL?.standardizedFileURL.path,
               let range = execPath.range(of: ".app/") {
                let appRoot = String(execPath[..<range.upperBound].dropLast())
                if runningByAppBundleFromExec[appRoot] == nil {
                    runningByAppBundleFromExec[appRoot] = app
                }
            }
        }

        var matchedRunningPIDs = Set<pid_t>()
        var matchedKeys = Set<String>()
        var newPinned: [DockItem] = []

        for record in pinnedRecords {
            let url = resolveURL(for: record)
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            let stdPath = url.standardizedFileURL.path

            let runningApp: NSRunningApplication? = {
                if let bid = record.bundleID, let match = runningByBundleID[bid] {
                    return match
                }
                if let match = runningByPath[stdPath] {
                    return match
                }
                return runningByAppBundleFromExec[stdPath]
            }()

            if let r = runningApp {
                matchedRunningPIDs.insert(r.processIdentifier)
                if let bid = r.bundleIdentifier { matchedKeys.insert(bid) }
                if let bp = r.bundleURL?.standardizedFileURL.path { matchedKeys.insert(bp) }
            }

            let id = record.bundleID ?? stdPath
            matchedKeys.insert(id)
            matchedKeys.insert(stdPath)

            let name = runningApp?.localizedName ?? displayName(for: url)
            let icon = cachedIcon(for: url, fallback: runningApp?.icon)
            let isBackgroundOnly = runningApp != nil && runningApp?.activationPolicy != .regular

            newPinned.append(
                DockItem(
                    id: id,
                    bundleID: record.bundleID ?? runningApp?.bundleIdentifier,
                    name: name,
                    appURL: url,
                    isPinned: true,
                    isRunning: runningApp != nil,
                    isActive: runningApp != nil && runningApp?.processIdentifier == frontmost?.processIdentifier,
                    isHidden: runningApp?.isHidden ?? false,
                    isBackgroundOnly: isBackgroundOnly,
                    pid: runningApp?.processIdentifier,
                    icon: icon
                )
            )
        }

        var newRunningOnly: [DockItem] = []
        var seenRunningIDs = Set<String>()

        for app in allRunning where app.activationPolicy == .regular {
            guard !matchedRunningPIDs.contains(app.processIdentifier),
                  let url = app.bundleURL?.standardizedFileURL else { continue }
            let id = app.bundleIdentifier ?? url.path
            guard !matchedKeys.contains(id), !seenRunningIDs.contains(id) else { continue }
            seenRunningIDs.insert(id)

            let name = app.localizedName ?? displayName(for: url)
            let icon = cachedIcon(for: url, fallback: app.icon)

            newRunningOnly.append(
                DockItem(
                    id: id,
                    bundleID: app.bundleIdentifier,
                    name: name,
                    appURL: url,
                    isPinned: false,
                    isRunning: true,
                    isActive: app.processIdentifier == frontmost?.processIdentifier,
                    isHidden: app.isHidden,
                    isBackgroundOnly: false,
                    pid: app.processIdentifier,
                    icon: icon
                )
            )
        }

        newRunningOnly.sort { lhs, rhs in
            if lhs.isActive != rhs.isActive { return lhs.isActive }
            let lDate = lastActivatedAt[lhs.id] ?? .distantPast
            let rDate = lastActivatedAt[rhs.id] ?? .distantPast
            if lDate != rDate { return lDate > rDate }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }

        let homeAppsPrefix = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications").standardizedFileURL.path + "/"
        var newUserBackground: [DockItem] = []
        var seenBgIDs = Set<String>()

        for app in allRunning where app.activationPolicy == .accessory {
            guard !matchedRunningPIDs.contains(app.processIdentifier),
                  let url = app.bundleURL?.standardizedFileURL else { continue }
            let path = url.path

            let inUserApps = path.hasPrefix("/Applications/") || path.hasPrefix(homeAppsPrefix)
            guard inUserApps else { continue }
            guard !path.contains(".app/Contents/") else { continue }

            let id = app.bundleIdentifier ?? path
            guard !matchedKeys.contains(id), !seenRunningIDs.contains(id), !seenBgIDs.contains(id) else { continue }
            seenBgIDs.insert(id)

            let name = app.localizedName ?? displayName(for: url)
            let icon = cachedIcon(for: url, fallback: app.icon)

            newUserBackground.append(
                DockItem(
                    id: id,
                    bundleID: app.bundleIdentifier,
                    name: name,
                    appURL: url,
                    isPinned: false,
                    isRunning: true,
                    isActive: false,
                    isHidden: app.isHidden,
                    isBackgroundOnly: true,
                    pid: app.processIdentifier,
                    icon: icon
                )
            )
        }

        newUserBackground.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

        // Assign synchronously and only publish when arrays actually changed
        if pinnedItems != newPinned {
            pinnedItems = newPinned
        }
        if runningOnlyItems != newRunningOnly {
            runningOnlyItems = newRunningOnly
        }
        if userBackgroundItems != newUserBackground {
            userBackgroundItems = newUserBackground
        }
    }

    private func resolveURL(for record: PinnedAppRecord) -> URL {
        let directURL = URL(fileURLWithPath: record.path)
        if FileManager.default.fileExists(atPath: directURL.path) {
            return directURL
        }
        if let bid = record.bundleID, !missingBundleLookupCache.contains(bid) {
            if let located = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bid) {
                return located
            }
            missingBundleLookupCache.insert(bid)
        }
        return directURL
    }

    private func displayName(for url: URL) -> String {
        let name = FileManager.default.displayName(atPath: url.path)
        if name.hasSuffix(".app") {
            return String(name.dropLast(4))
        }
        return name
    }

    private func cachedIcon(for url: URL, fallback: NSImage?) -> NSImage {
        let key = url.standardizedFileURL.path
        if let cached = iconCache[key] {
            return cached
        }
        let img = (fallback?.copy() as? NSImage) ?? NSWorkspace.shared.icon(forFile: key)
        img.size = NSSize(width: 64, height: 64)
        iconCache[key] = img
        return img
    }

    // MARK: - App Actions

    func activateOrLaunch(_ item: DockItem, modifiers: NSEvent.ModifierFlags = []) {
        // Native macOS Dock conventions:
        // Command+Click -> Reveal in Finder
        // Option+Click on running app -> Hide it
        if modifiers.contains(.command) {
            revealInFinder(item)
            return
        }
        if modifiers.contains(.option), item.isRunning, !item.isBackgroundOnly {
            hideApp(item)
            return
        }

        lastActivatedAt[item.id] = Date()

        if let pid = item.pid,
           let app = NSRunningApplication(processIdentifier: pid),
           !app.isTerminated {
            if app.isHidden {
                app.unhide()
            }
            // Using NSWorkspace.openApplication works reliably under macOS 14+ cooperative
            // activation from non-activating panels and also sends reopen (re-showing closed windows).
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.openApplication(at: item.appURL, configuration: config) { [weak self] _, error in
                if error != nil {
                    DispatchQueue.main.async {
                        app.activate(options: [.activateAllWindows])
                    }
                }
                DispatchQueue.main.async {
                    self?.refresh()
                }
            }
        } else {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.openApplication(at: item.appURL, configuration: config) { [weak self] _, _ in
                DispatchQueue.main.async {
                    self?.refresh()
                }
            }
        }
    }

    func togglePin(_ item: DockItem) {
        if item.isPinned {
            pinnedRecords.removeAll { record in
                matchesRecord(record, item: item)
            }
        } else {
            let record = PinnedAppRecord(
                bundleID: item.bundleID,
                path: item.appURL.standardizedFileURL.path
            )
            pinnedRecords.append(record)
        }
        savePinnedRecords()
        refresh()
    }

    func movePinnedItem(_ item: DockItem, offset: Int) {
        guard let index = pinnedRecords.firstIndex(where: { matchesRecord($0, item: item) }) else { return }

        let target = index + offset
        guard target >= 0 && target < pinnedRecords.count else { return }
        let element = pinnedRecords.remove(at: index)
        pinnedRecords.insert(element, at: target)
        savePinnedRecords()
        refresh()
    }

    /// Reorders visible pinned items directly inside `pinnedRecords`, preserving any
    /// temporarily offline/unmounted records and their original bundleID metadata intact.
    func movePinned(fromOffsets source: IndexSet, toOffset destination: Int) {
        let visibleRecordIndices: [Int] = pinnedItems.compactMap { item in
            pinnedRecords.firstIndex { matchesRecord($0, item: item) }
        }
        guard visibleRecordIndices.count == pinnedItems.count else { return }

        var reorderedVisible = visibleRecordIndices.map { pinnedRecords[$0] }
        reorderedVisible.move(fromOffsets: source, toOffset: destination)

        for (slot, originalRecordIndex) in visibleRecordIndices.enumerated() {
            pinnedRecords[originalRecordIndex] = reorderedVisible[slot]
        }
        savePinnedRecords()
        refresh()
    }

    private func matchesRecord(_ record: PinnedAppRecord, item: DockItem) -> Bool {
        if let bid = item.bundleID, let rBid = record.bundleID {
            return bid == rBid
        }
        return URL(fileURLWithPath: record.path).standardizedFileURL == item.appURL.standardizedFileURL
    }

    func hideApp(_ item: DockItem) {
        guard let pid = item.pid, let app = NSRunningApplication(processIdentifier: pid) else { return }
        app.hide()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            self?.refresh()
        }
    }

    func quitApp(_ item: DockItem, force: Bool = false) {
        guard let pid = item.pid, let app = NSRunningApplication(processIdentifier: pid) else { return }
        if force {
            app.forceTerminate()
        } else {
            app.terminate()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            self?.refresh()
        }
    }

    func revealInFinder(_ item: DockItem) {
        NSWorkspace.shared.activateFileViewerSelecting([item.appURL])
    }

    func promptAndPinApp() {
        NSApp.activate()
        let panel = NSOpenPanel()
        panel.title = "选择要固定并监控的应用（支持常规与菜单栏应用）"
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true

        if panel.runModal() == .OK {
            missingBundleLookupCache.removeAll()
            for url in panel.urls {
                let standardized = url.standardizedFileURL
                let bid = Bundle(url: standardized)?.bundleIdentifier
                let exists = pinnedRecords.contains { record in
                    if let bid, let rBid = record.bundleID {
                        return bid == rBid
                    }
                    return record.path == standardized.path
                }
                if !exists {
                    pinnedRecords.append(PinnedAppRecord(bundleID: bid, path: standardized.path))
                }
            }
            savePinnedRecords()
            refresh()
        }
    }
}
