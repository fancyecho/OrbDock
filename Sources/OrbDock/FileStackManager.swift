import AppKit
import Carbon
import Combine
import Foundation
import QuickLookThumbnailing

struct FileEntry: Identifiable, Equatable {
    let url: URL
    let name: String
    let addedDate: Date
    let modifiedDate: Date
    let isDirectory: Bool

    var id: URL { url }
}

/// A file that has just landed in a stacked folder — a finished download, or something moved in.
struct FileArrival: Equatable {
    let url: URL
    /// Increases with every arrival, so the same file arriving twice still animates twice.
    let serial: Int
    let date: Date

    /// Only a just-landed file drops in; one that merely reappears later (the stack switching
    /// back from folder view, say) just shows.
    func isLanding(_ url: URL, now: Date = Date()) -> Bool {
        url == self.url && now.timeIntervalSince(date) < 1.5
    }
}

/// Decides which new entries count as an arrival worth animating.
enum FileArrivalDetector {
    /// Downloads still in progress: they arrive when they are renamed to their final name.
    static let inProgressExtensions: Set<String> = ["download", "crdownload", "part", "partial", "opdownload"]
    /// Older than this and it is not news (a folder catching up after the Mac woke, say).
    static let freshness: TimeInterval = 120

    /// The newest entry that was not in the previous listing. Nothing arrives on a folder's first
    /// read, so opening a stack never replays what was already there.
    static func arrival(previous: [FileEntry]?, current: [FileEntry], now: Date) -> FileEntry? {
        guard let previous else { return nil }
        let known = Set(previous.map(\.url))
        return current
            .filter { entry in
                !known.contains(entry.url)
                    && !inProgressExtensions.contains(entry.url.pathExtension.lowercased())
                    && now.timeIntervalSince(entry.addedDate) < freshness
            }
            .max { $0.addedDate < $1.addedDate }
    }
}

/// A folder kept in the Dock as a stack (Downloads by default, like the native Dock).
struct FolderStack: Equatable {
    let path: String
    let sortMode: FolderSortMode

    var url: URL { URL(fileURLWithPath: path, isDirectory: true) }

    var displayName: String {
        FileManager.default.displayName(atPath: path)
    }
}

/// What happens to files dropped onto a folder stack. Mirrors Finder: moved within a volume, copied
/// across volumes or while ⌥ is held, and never over something already there.
enum FolderDrop {
    enum Action: Equatable {
        case move
        case copy
    }

    /// The files a folder can take: not those already in it, nor the folder itself or one around it.
    static func accepted(_ urls: [URL], into folder: URL) -> [URL] {
        let target = folder.resolvingSymlinksInPath().path
        return urls.filter { url in
            // Only the folder around it is resolved: a dropped alias moves itself, not its target.
            let parent = url.standardizedFileURL.deletingLastPathComponent().resolvingSymlinksInPath()
            let source = parent.appendingPathComponent(url.lastPathComponent).path
            return parent.path != target && source != target && !target.hasPrefix(source + "/")
        }
    }

    /// `allowed` is the drag's operation mask, which macOS already narrows to the keys held:
    /// ⌥ leaves only copy, ⌘ only generic (a move, wherever the files come from).
    static func action(allowed: NSDragOperation, isSameVolume: Bool) -> Action? {
        if allowed.contains(.move), isSameVolume || !allowed.contains(.copy) { return .move }
        if allowed.contains(.copy) { return .copy }
        return allowed.contains(.generic) ? .move : nil
    }

    /// A free name in Finder's style: "报告.pdf", then "报告 2.pdf", "报告 3.pdf"…
    static func freeName(for name: String, isTaken: (String) -> Bool) -> String {
        guard isTaken(name) else { return name }
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var number = 2
        while true {
            let candidate = ext.isEmpty ? "\(base) \(number)" : "\(base) \(number).\(ext)"
            if !isTaken(candidate) { return candidate }
            number += 1
        }
    }

    static func isSameVolume(_ urls: [URL], as folder: URL) -> Bool {
        func volume(_ url: URL) -> NSObject? {
            (try? url.resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier as? NSObject
        }
        guard let target = volume(folder) else { return false }
        return urls.allSatisfy { volume($0)?.isEqual(target) == true }
    }

    /// Moves or copies the files in, returning those that could not be, with the reason.
    static func perform(_ action: Action, _ urls: [URL], into folder: URL) -> [(url: URL, error: Error)] {
        let files = FileManager.default
        return accepted(urls, into: folder).compactMap { url in
            let name = freeName(for: url.lastPathComponent) {
                files.fileExists(atPath: folder.appendingPathComponent($0).path)
            }
            let destination = folder.appendingPathComponent(name)
            do {
                switch action {
                case .move: try files.moveItem(at: url, to: destination)
                case .copy: try files.copyItem(at: url, to: destination)
                }
                return nil
            } catch {
                return (url, error)
            }
        }
    }
}

/// Backs the folder stacks and the Trash tile.
///
/// Folder access is deferred until the Dock is first shown, so macOS privacy prompts (Downloads,
/// Documents, Desktop) appear in context rather than at login. Every folder is watched with a
/// file-system event source instead of polling, and all file I/O stays off the main thread —
/// opening a protected folder blocks until the user answers the consent prompt.
final class FileStackManager: ObservableObject {
    static let shared = FileStackManager()

    static let stackLimit = 40

    /// Most recent entries per folder path, already sorted for display.
    @Published private(set) var contents: [String: [FileEntry]] = [:]
    @Published private(set) var isTrashFull: Bool = false
    @Published private(set) var thumbnails: [URL: NSImage] = [:]
    /// The latest arrival in each folder, for the stack tile's drop-in animation.
    @Published private(set) var arrivals: [String: FileArrival] = [:]

    let trashURL: URL? = FileManager.default.urls(for: .trashDirectory, in: .userDomainMask).first

    private let ioQueue = DispatchQueue(label: "com.orbdock.files", qos: .utility)
    /// Apart from `ioQueue`, so a long copy never holds up the stacks.
    private let transferQueue = DispatchQueue(label: "com.orbdock.transfers", qos: .userInitiated)
    private var folders: [FolderStack] = []
    private var watchers: [String: DispatchSourceFileSystemObject] = [:]
    private var pendingRefreshes: [String: DispatchWorkItem] = [:]
    private var isActive = false
    private var iconCache: [URL: NSImage] = [:]
    private var requestedThumbnails = Set<URL>()
    private var arrivalSerial = 0
    private var trashKnownFull = false
    private var lastTrashProbe: Date = .distantPast
    private static let trashProbeInterval: TimeInterval = 3

    private init() {}

    deinit {
        watchers.values.forEach { $0.cancel() }
    }

    /// Starts reading and watching the configured folders (idempotent; called on Dock reveal).
    func activate() {
        refreshTrash()
        guard !isActive else { return }
        isActive = true
        syncWatchers()
    }

    /// Updates which folders are stacked and how each is sorted.
    func setFolders(_ newFolders: [FolderStack]) {
        guard newFolders != folders else { return }
        let sortChanged = Set(newFolders.filter { new in
            folders.contains { $0.path == new.path && $0.sortMode != new.sortMode }
        }.map(\.path))
        folders = newFolders
        guard isActive else { return }
        syncWatchers()
        sortChanged.forEach(refresh(folderAt:))
    }

    func entries(for path: String) -> [FileEntry] {
        contents[path] ?? []
    }

    func arrival(for path: String) -> FileArrival? {
        arrivals[path]
    }

    // MARK: - Reading Folders

    func refresh(folderAt path: String) {
        guard let folder = folders.first(where: { $0.path == path }) else { return }
        ioQueue.async { [weak self] in
            let entries = Self.recentEntries(in: folder.url, sortedBy: folder.sortMode, limit: Self.stackLimit)
            DispatchQueue.main.async {
                guard let self, self.folders.contains(where: { $0.path == path }) else { return }
                let previous = self.contents[path]
                guard previous != entries else { return }
                self.contents[path] = entries
                if let arrived = FileArrivalDetector.arrival(previous: previous, current: entries, now: Date()) {
                    self.arrivalSerial += 1
                    self.arrivals[path] = FileArrival(url: arrived.url, serial: self.arrivalSerial, date: Date())
                }
            }
        }
    }

    static func recentEntries(in folder: URL, sortedBy sortMode: FolderSortMode, limit: Int) -> [FileEntry] {
        let keys: [URLResourceKey] = [
            .addedToDirectoryDateKey, .contentModificationDateKey, .creationDateKey, .isDirectoryKey, .isPackageKey
        ]
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else { return [] }

        let entries: [FileEntry] = urls.map { url in
            let values = try? url.resourceValues(forKeys: Set(keys))
            let created = values?.creationDate ?? .distantPast
            return FileEntry(
                url: url,
                name: FileManager.default.displayName(atPath: url.path),
                addedDate: values?.addedToDirectoryDate ?? created,
                modifiedDate: values?.contentModificationDate ?? created,
                isDirectory: (values?.isDirectory ?? false) && !(values?.isPackage ?? false)
            )
        }
        return Array(sorted(entries, by: sortMode).prefix(limit))
    }

    static func sorted(_ entries: [FileEntry], by sortMode: FolderSortMode) -> [FileEntry] {
        switch sortMode {
        case .dateAdded:
            return entries.sorted { $0.addedDate > $1.addedDate }
        case .dateModified:
            return entries.sorted { $0.modifiedDate > $1.modifiedDate }
        case .name:
            return entries.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
    }

    private func syncWatchers() {
        let wanted = Set(folders.map(\.path))
        for (path, source) in watchers where !wanted.contains(path) {
            source.cancel()
            watchers[path] = nil
            contents[path] = nil
            arrivals[path] = nil
        }
        for folder in folders where watchers[folder.path] == nil {
            startWatching(folder.path)
            refresh(folderAt: folder.path)
        }
    }

    private func startWatching(_ path: String) {
        ioQueue.async { [weak self] in
            let descriptor = Darwin.open(path, O_EVTONLY)
            guard descriptor >= 0 else { return }
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: descriptor,
                eventMask: [.write, .rename, .delete],
                queue: .main
            )
            source.setEventHandler { [weak self] in
                self?.scheduleRefresh(path)
            }
            source.setCancelHandler {
                Darwin.close(descriptor)
            }
            DispatchQueue.main.async {
                guard let self, self.folders.contains(where: { $0.path == path }), self.watchers[path] == nil else {
                    source.cancel()
                    return
                }
                source.resume()
                self.watchers[path] = source
            }
        }
    }

    private func scheduleRefresh(_ path: String) {
        pendingRefreshes[path]?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.pendingRefreshes[path] = nil
            self?.refresh(folderAt: path)
        }
        pendingRefreshes[path] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    // MARK: - Icons & Thumbnails

    func icon(for entry: FileEntry) -> NSImage {
        if let cached = iconCache[entry.url] { return cached }
        let image = NSWorkspace.shared.icon(forFile: entry.url.path)
        iconCache[entry.url] = image
        return image
    }

    func folderIcon(for path: String) -> NSImage {
        NSWorkspace.shared.icon(forFile: path)
    }

    /// Best available preview: a Quick Look thumbnail once generated, the file icon until then.
    func preview(for entry: FileEntry, pointSize: CGFloat) -> NSImage {
        if let thumbnail = thumbnails[entry.url] { return thumbnail }
        requestThumbnail(for: entry, pointSize: pointSize)
        return icon(for: entry)
    }

    func hasThumbnail(for entry: FileEntry) -> Bool {
        thumbnails[entry.url] != nil
    }

    private func requestThumbnail(for entry: FileEntry, pointSize: CGFloat) {
        guard !entry.isDirectory, !requestedThumbnails.contains(entry.url) else { return }
        requestedThumbnails.insert(entry.url)
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        let request = QLThumbnailGenerator.Request(
            fileAt: entry.url,
            size: CGSize(width: pointSize, height: pointSize),
            scale: scale,
            representationTypes: .thumbnail
        )
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak self] representation, _ in
            guard let image = representation?.nsImage else { return }
            DispatchQueue.main.async {
                self?.thumbnails[entry.url] = image
            }
        }
    }

    // MARK: - Trash

    /// Works out whether the Trash holds anything, without ever triggering a permission prompt:
    /// ~/.Trash is readable only with Full Disk Access; otherwise Finder is asked, but only if the
    /// user has already allowed OrbDock to control Finder (e.g. by emptying the Trash once).
    /// Failing both, the tile keeps the state OrbDock itself last produced.
    func refreshTrash() {
        guard let trash = trashURL, Date().timeIntervalSince(lastTrashProbe) >= Self.trashProbeInterval else { return }
        lastTrashProbe = Date()
        ioQueue.async { [weak self] in
            let full: Bool?
            if let contents = try? FileManager.default.contentsOfDirectory(atPath: trash.path) {
                full = !contents.filter { $0 != ".DS_Store" }.isEmpty
            } else if Self.isFinderAutomationAuthorized() {
                full = Self.finderTrashItemCount().map { $0 > 0 }
            } else {
                full = nil
            }
            DispatchQueue.main.async {
                guard let self else { return }
                if let full { self.trashKnownFull = full }
                let resolved = full ?? self.trashKnownFull
                if self.isTrashFull != resolved {
                    self.isTrashFull = resolved
                }
            }
        }
    }

    /// Checks the Automation grant for Finder without asking the user.
    private static func isFinderAutomationAuthorized() -> Bool {
        var target = AEAddressDesc()
        let bundleID = "com.apple.finder"
        let created = bundleID.withCString { pointer in
            AECreateDesc(DescType(typeApplicationBundleID), pointer, strlen(pointer), &target)
        }
        guard created == noErr else { return false }
        defer { AEDisposeDesc(&target) }
        let status = AEDeterminePermissionToAutomateTarget(&target, AEEventClass(typeWildCard), AEEventID(typeWildCard), false)
        return status == noErr
    }

    private static func finderTrashItemCount() -> Int? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", "tell application \"Finder\" to count items of trash"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        let text = String(data: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        return Int(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    // MARK: - Actions

    func open(_ entry: FileEntry) {
        NSWorkspace.shared.open(entry.url)
    }

    func reveal(_ entry: FileEntry) {
        NSWorkspace.shared.activateFileViewerSelecting([entry.url])
    }

    func openFolder(_ path: String) {
        NSWorkspace.shared.open(URL(fileURLWithPath: path, isDirectory: true))
    }

    /// Puts dropped files into a stacked folder; its watcher then shows them landing.
    func drop(_ urls: [URL], into path: String, action: FolderDrop.Action, onFailure: @escaping ([(url: URL, error: Error)]) -> Void) {
        transferQueue.async {
            let failures = FolderDrop.perform(action, urls, into: URL(fileURLWithPath: path, isDirectory: true))
            guard !failures.isEmpty else { return }
            DispatchQueue.main.async { onFailure(failures) }
        }
    }

    func openTrash() {
        guard let trash = trashURL else { return }
        NSWorkspace.shared.open(trash)
    }

    /// Asks Finder to empty the Trash (the only sanctioned way: ~/.Trash itself is protected).
    /// Callers must confirm with the user first — this cannot be undone.
    func emptyTrash(completion: @escaping (Bool) -> Void) {
        ioQueue.async { [weak self] in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = ["-e", "tell application \"Finder\" to empty trash"]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            var succeeded = false
            if (try? process.run()) != nil {
                process.waitUntilExit()
                succeeded = process.terminationStatus == 0
            }
            DispatchQueue.main.async {
                guard let self else { return }
                if succeeded {
                    self.trashKnownFull = false
                    self.isTrashFull = false
                }
                self.lastTrashProbe = .distantPast
                self.refreshTrash()
                completion(succeeded)
            }
        }
    }

    func moveToTrash(_ urls: [URL], completion: ((Bool) -> Void)? = nil) {
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.recycle(urls) { [weak self] _, error in
            DispatchQueue.main.async {
                guard let self else { return }
                if error == nil {
                    self.trashKnownFull = true
                    self.isTrashFull = true
                }
                self.folders.forEach { self.refresh(folderAt: $0.path) }
                completion?(error == nil)
            }
        }
    }
}
