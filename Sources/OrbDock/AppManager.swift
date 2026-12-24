import AppKit
import Combine
import Foundation
import UniformTypeIdentifiers

struct PinnedAppRecord: Codable, Equatable {
    let bundleID: String?
    let path: String
}

/// Source of truth for every app the Dock shows: pinned apps, running apps (in launch order,
/// like the native Dock, until rearranged), and background / menu-bar apps for the tray.
final class AppManager: ObservableObject {
    static let shared = AppManager()

    @Published private(set) var pinnedItems: [DockItem] = []
    /// Running regular apps that are not pinned, in the order they were launched or dragged into.
    @Published private(set) var runningOnlyItems: [DockItem] = []
    /// Running menu-bar / background apps (not pinned, not hidden by the user).
    @Published private(set) var trayItems: [DockItem] = []
    /// Apps the user just launched from the Dock and that have not finished starting.
    @Published private(set) var launchingIDs: Set<String> = []
    /// While OrbDock's own window is open it appears in the Dock like any other app.
    @Published private(set) var showsSelf = false

    var selfItemID: String {
        Bundle.main.bundleIdentifier ?? Bundle.main.bundlePath
    }

    func isSelf(_ id: String) -> Bool {
        id == selfItemID
    }

    func setShowsSelf(_ shows: Bool) {
        guard shows != showsSelf else { return }
        showsSelf = shows
        refresh()
    }

    private let settings = OrbDockSettings.shared
    private let accessibility = AccessibilityService.shared

    private let pinnedStorageKey = "orbdock.pinnedApps.v1"
    private var pinnedRecords: [PinnedAppRecord] = []
    private var iconCache: [String: NSImage] = [:]
    private var missingBundleLookupCache = Set<String>()
    /// Order in which running apps first appeared; drives the running section's stable order.
    private var appearanceOrder: [String: Int] = [:]
    private var nextAppearanceIndex = 0
    private var launchTimeouts: [String: DispatchWorkItem] = [:]
    private var observers: [NSObjectProtocol] = []
    private var runningAppsObservation: NSKeyValueObservation?
    private var coalescedRefreshWorkItem: DispatchWorkItem?
    private var backgroundPollTimer: Timer?
    private var cancellables = Set<AnyCancellable>()

    var allItems: [DockItem] {
        pinnedItems + runningOnlyItems + trayItems
    }

    func item(withID id: String) -> DockItem? {
        pinnedItems.first { $0.id == id }
            ?? runningOnlyItems.first { $0.id == id }
            ?? trayItems.first { $0.id == id }
    }

    private init() {
        loadPinnedRecords()
        refresh()
        observeWorkspaceNotifications()
        startPeriodicBackgroundSync()

        settings.$hiddenTrayIDs
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &cancellables)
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
            let bundleID = Bundle(url: standardized)?.bundleIdentifier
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
                    if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
                        self.finishLaunching(app)
                    }
                }
                self.refresh()
            }
            observers.append(token)
        }

        // KVO detects accessory/background process changes immediately without fast polling.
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
        backgroundPollTimer?.tolerance = 2.0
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

    // swiftlint:disable:next function_body_length
    private func refreshOnMain() {
        let selfBundleID = Bundle.main.bundleIdentifier
        let selfPID = ProcessInfo.processInfo.processIdentifier

        let allRunning = NSWorkspace.shared.runningApplications.filter { app in
            if app.processIdentifier == selfPID { return false }
            if let selfBundleID, let bid = app.bundleIdentifier, bid == selfBundleID { return false }
            return !app.isTerminated
        }
        let frontmost = NSWorkspace.shared.frontmostApplication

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

            newPinned.append(makeItem(
                id: id,
                bundleID: record.bundleID ?? runningApp?.bundleIdentifier,
                url: url,
                runningApp: runningApp,
                frontmost: frontmost,
                isPinned: true
            ))
        }

        var regularRunning: [(id: String, app: NSRunningApplication, url: URL)] = []
        var seenRunningIDs = Set<String>()
        for app in allRunning where app.activationPolicy == .regular {
            guard !matchedRunningPIDs.contains(app.processIdentifier),
                  let url = app.bundleURL?.standardizedFileURL else { continue }
            let id = app.bundleIdentifier ?? url.path
            guard !matchedKeys.contains(id), !seenRunningIDs.contains(id) else { continue }
            seenRunningIDs.insert(id)
            regularRunning.append((id, app, url))
        }

        let orderedIDs = assignAppearanceOrder(
            running: regularRunning.map { ($0.id, $0.app.launchDate) },
            alsoRunning: Set(newPinned.filter(\.isRunning).map(\.id))
        )
        let runningByID = Dictionary(uniqueKeysWithValues: regularRunning.map { ($0.id, $0) })
        var newRunningOnly: [DockItem] = orderedIDs.compactMap { id in
            guard let entry = runningByID[id] else { return nil }
            return makeItem(
                id: id,
                bundleID: entry.app.bundleIdentifier,
                url: entry.url,
                runningApp: entry.app,
                frontmost: frontmost,
                isPinned: false
            )
        }
        if showsSelf {
            newRunningOnly.append(makeItem(
                id: selfItemID,
                bundleID: Bundle.main.bundleIdentifier,
                url: Bundle.main.bundleURL,
                runningApp: NSRunningApplication.current,
                frontmost: frontmost,
                isPinned: false
            ))
        }

        let homeAppsPrefix = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications").standardizedFileURL.path + "/"
        let hiddenTray = Set(settings.hiddenTrayIDs)
        var newTray: [DockItem] = []
        var seenTrayIDs = Set<String>()

        for app in allRunning where app.activationPolicy == .accessory {
            guard !matchedRunningPIDs.contains(app.processIdentifier),
                  let url = app.bundleURL?.standardizedFileURL else { continue }
            let path = url.path
            let inUserApps = path.hasPrefix("/Applications/") || path.hasPrefix(homeAppsPrefix)
            guard inUserApps, !path.contains(".app/Contents/") else { continue }

            let id = app.bundleIdentifier ?? path
            guard !matchedKeys.contains(id), !seenRunningIDs.contains(id),
                  !seenTrayIDs.contains(id), !hiddenTray.contains(id) else { continue }
            seenTrayIDs.insert(id)

            newTray.append(makeItem(
                id: id,
                bundleID: app.bundleIdentifier,
                url: url,
                runningApp: app,
                frontmost: frontmost,
                isPinned: false
            ))
        }
        newTray.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

        if pinnedItems != newPinned { pinnedItems = newPinned }
        if runningOnlyItems != newRunningOnly { runningOnlyItems = newRunningOnly }
        if trayItems != newTray { trayItems = newTray }

        let runningIDs = Set(newPinned.filter(\.isRunning).map(\.id))
            .union(newRunningOnly.map(\.id))
            .union(newTray.map(\.id))
        let finished = launchingIDs.intersection(runningIDs)
        if !finished.isEmpty {
            finished.forEach(clearLaunching)
        }
    }

    private func makeItem(
        id: String,
        bundleID: String?,
        url: URL,
        runningApp: NSRunningApplication?,
        frontmost: NSRunningApplication?,
        isPinned: Bool
    ) -> DockItem {
        DockItem(
            id: id,
            bundleID: bundleID,
            name: runningApp?.localizedName ?? displayName(for: url),
            appURL: url,
            isPinned: isPinned,
            isRunning: runningApp != nil,
            isActive: runningApp != nil && runningApp?.processIdentifier == frontmost?.processIdentifier,
            isHidden: runningApp?.isHidden ?? false,
            isBackgroundOnly: runningApp != nil && runningApp?.activationPolicy != .regular,
            pid: runningApp?.processIdentifier,
            icon: cachedIcon(for: url, fallback: runningApp?.icon)
        )
    }

    /// Keeps the running section in a stable, launch-ordered sequence. Newly seen apps are
    /// appended (ties broken by launch date); apps that quit lose their slot, so a relaunch
    /// lands at the end — exactly like the native Dock.
    private func assignAppearanceOrder(
        running: [(id: String, launchDate: Date?)],
        alsoRunning: Set<String>
    ) -> [String] {
        let alive = Set(running.map(\.id)).union(alsoRunning)
        appearanceOrder = appearanceOrder.filter { alive.contains($0.key) }

        let newcomers = running
            .filter { appearanceOrder[$0.id] == nil }
            .sorted { ($0.launchDate ?? .distantFuture) < ($1.launchDate ?? .distantFuture) }
        for newcomer in newcomers {
            appearanceOrder[newcomer.id] = nextAppearanceIndex
            nextAppearanceIndex += 1
        }
        return running
            .map(\.id)
            .sorted { (appearanceOrder[$0] ?? .max) < (appearanceOrder[$1] ?? .max) }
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
        let img = NSWorkspace.shared.icon(forFile: key)
        if img.representations.isEmpty, let fallback {
            iconCache[key] = fallback
            return fallback
        }
        iconCache[key] = img
        return img
    }

    // MARK: - Launch Tracking

    private func markLaunching(_ item: DockItem) {
        guard !item.isRunning else { return }
        launchingIDs.insert(item.id)
        launchTimeouts[item.id]?.cancel()
        let timeout = DispatchWorkItem { [weak self] in self?.clearLaunching(item.id) }
        launchTimeouts[item.id] = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 12, execute: timeout)
    }

    private func finishLaunching(_ app: NSRunningApplication) {
        let candidates = [app.bundleIdentifier, app.bundleURL?.standardizedFileURL.path].compactMap { $0 }
        for id in candidates where launchingIDs.contains(id) {
            clearLaunching(id)
        }
    }

    private func clearLaunching(_ id: String) {
        launchTimeouts[id]?.cancel()
        launchTimeouts[id] = nil
        launchingIDs.remove(id)
    }

    // MARK: - App Actions

    /// Click on an app tile. Mirrors the native Dock: ⌘ reveals in Finder, ⌥ hides a running app,
    /// otherwise the app is activated (sending a reopen event so closed windows come back).
    func activateOrLaunch(_ item: DockItem, modifiers: NSEvent.ModifierFlags = []) {
        if modifiers.contains(.command) {
            revealInFinder(item)
            return
        }
        if modifiers.contains(.option), item.isRunning, !item.isBackgroundOnly {
            hideApp(item)
            return
        }

        if item.isRunning, item.isBackgroundOnly, let pid = item.pid {
            openMenuBarApp(item, pid: pid)
            return
        }

        markLaunching(item)

        if let pid = item.pid,
           let app = NSRunningApplication(processIdentifier: pid),
           !app.isTerminated {
            if app.isHidden {
                app.unhide()
            }
            // NSWorkspace.openApplication works under macOS 14+ cooperative activation from a
            // non-activating panel, and sends the reopen event that brings back closed windows.
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.openApplication(at: item.appURL, configuration: config) { [weak self] _, error in
                DispatchQueue.main.async {
                    if error != nil {
                        app.activate(options: [.activateAllWindows])
                    }
                    self?.refresh()
                }
            }
        } else {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.openApplication(at: item.appURL, configuration: config) { [weak self] _, error in
                DispatchQueue.main.async {
                    if error != nil {
                        self?.clearLaunching(item.id)
                    }
                    self?.refresh()
                }
            }
        }
    }

    /// Opens a menu-bar app's status menu; falls back to a reopen event if that is not possible.
    func openMenuBarApp(_ item: DockItem, pid: pid_t) {
        guard accessibility.refreshTrust() else {
            accessibility.requestTrustIfNeeded()
            reopen(item)
            return
        }
        accessibility.pressMenuBarExtra(of: pid) { [weak self] opened in
            if !opened {
                self?.reopen(item)
            }
        }
    }

    /// Activates the app itself (e.g. a menu-bar app's settings window) instead of its menu.
    func reopenApp(_ item: DockItem) {
        reopen(item)
    }

    private func reopen(_ item: DockItem) {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: item.appURL, configuration: config) { _, _ in }
    }

    /// Opens files dropped onto an app tile with that app.
    func open(_ urls: [URL], with item: DockItem) {
        guard !urls.isEmpty else { return }
        markLaunching(item)
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.open(urls, withApplicationAt: item.appURL, configuration: config) { [weak self] _, _ in
            DispatchQueue.main.async { self?.refresh() }
        }
    }

    func hideApp(_ item: DockItem) {
        guard let pid = item.pid, let app = NSRunningApplication(processIdentifier: pid) else { return }
        app.hide()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            self?.refresh()
        }
    }

    func unhideApp(_ item: DockItem) {
        guard let pid = item.pid, let app = NSRunningApplication(processIdentifier: pid) else { return }
        app.unhide()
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

    // MARK: - Pinning

    func togglePin(_ item: DockItem) {
        if item.isPinned {
            unpin(item)
        } else {
            pin(item, at: nil)
        }
    }

    /// Pins an app; `index` is a position among the currently visible pinned items.
    func pin(_ item: DockItem, at index: Int?) {
        let record = PinnedAppRecord(bundleID: item.bundleID, path: item.appURL.standardizedFileURL.path)
        insertPinnedRecord(record, atVisibleIndex: index)
    }

    /// Pins an app bundle dropped from Finder.
    func pinApplication(at url: URL, index: Int?) {
        let standardized = url.standardizedFileURL
        let bundleID = Bundle(url: standardized)?.bundleIdentifier
        let record = PinnedAppRecord(bundleID: bundleID, path: standardized.path)
        insertPinnedRecord(record, atVisibleIndex: index)
    }

    func unpin(_ item: DockItem) {
        pinnedRecords.removeAll { matchesRecord($0, item: item) }
        savePinnedRecords()
        refresh()
    }

    /// Puts a running app among the ones that are only on the Dock while they run, unpinning it if
    /// need be. The order lasts as long as the apps do.
    func moveToRunning(_ item: DockItem, at index: Int) {
        var ids = runningOnlyItems.map(\.id).filter { $0 != item.id && !isSelf($0) }
        ids.insert(item.id, at: min(max(index, 0), ids.count))
        if appearanceOrder[item.id] == nil {
            appearanceOrder[item.id] = nextAppearanceIndex
            nextAppearanceIndex += 1
        }
        appearanceOrder.merge(Self.arranging(ids, in: appearanceOrder)) { $1 }
        item.isPinned ? unpin(item) : refresh()
    }

    /// Hands the positions these apps hold among all others out again, in the order given.
    static func arranging(_ ids: [String], in order: [String: Int]) -> [String: Int] {
        let known = ids.filter { order[$0] != nil }
        return Dictionary(uniqueKeysWithValues: zip(known, known.compactMap { order[$0] }.sorted()))
    }

    /// Moves a pinned item to a position among the visible pinned items, keeping any
    /// temporarily unavailable (e.g. unmounted) records in place.
    func movePinned(_ item: DockItem, toVisibleIndex index: Int) {
        guard let from = pinnedItems.firstIndex(where: { $0.id == item.id }) else { return }
        var ids = pinnedItems.map(\.id)
        ids.remove(at: from)
        ids.insert(item.id, at: min(max(index, 0), ids.count))
        reorderVisiblePinned(to: ids)
    }

    /// Reorders visible pinned items (used by the Preferences list).
    func movePinned(fromOffsets source: IndexSet, toOffset destination: Int) {
        var ids = pinnedItems.map(\.id)
        ids.move(fromOffsets: source, toOffset: destination)
        reorderVisiblePinned(to: ids)
    }

    private func reorderVisiblePinned(to orderedIDs: [String]) {
        let visibleRecordIndices: [Int] = pinnedItems.compactMap { item in
            pinnedRecords.firstIndex { matchesRecord($0, item: item) }
        }
        guard visibleRecordIndices.count == pinnedItems.count else { return }

        let recordByID: [String: PinnedAppRecord] = Dictionary(
            uniqueKeysWithValues: zip(pinnedItems.map(\.id), visibleRecordIndices.map { pinnedRecords[$0] })
        )
        let reordered = orderedIDs.compactMap { recordByID[$0] }
        guard reordered.count == visibleRecordIndices.count else { return }

        for (slot, recordIndex) in visibleRecordIndices.enumerated() {
            pinnedRecords[recordIndex] = reordered[slot]
        }
        savePinnedRecords()
        refresh()
    }

    private func insertPinnedRecord(_ record: PinnedAppRecord, atVisibleIndex index: Int?) {
        let exists = pinnedRecords.contains { existing in
            if let bid = record.bundleID, let rBid = existing.bundleID { return bid == rBid }
            return existing.path == record.path
        }
        guard !exists else { return }

        if let index, index < pinnedItems.count,
           let anchor = pinnedRecords.firstIndex(where: { matchesRecord($0, item: pinnedItems[max(index, 0)]) }) {
            pinnedRecords.insert(record, at: anchor)
        } else {
            pinnedRecords.append(record)
        }
        missingBundleLookupCache.removeAll()
        savePinnedRecords()
        refresh()
    }

    private func matchesRecord(_ record: PinnedAppRecord, item: DockItem) -> Bool {
        if let bid = item.bundleID, let rBid = record.bundleID {
            return bid == rBid
        }
        return URL(fileURLWithPath: record.path).standardizedFileURL == item.appURL.standardizedFileURL
    }

    func hideFromTray(_ item: DockItem) {
        guard !settings.hiddenTrayIDs.contains(item.id) else { return }
        settings.hiddenTrayIDs.append(item.id)
    }

    func promptAndPinApp() {
        NSApp.activate()
        let panel = NSOpenPanel()
        panel.title = "选择要固定到 Dock 的应用"
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true

        if panel.runModal() == .OK {
            for url in panel.urls {
                pinApplication(at: url, index: nil)
            }
        }
    }
}
