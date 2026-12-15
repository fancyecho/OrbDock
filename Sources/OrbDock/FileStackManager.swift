import AppKit
import Combine
import Foundation
import QuickLookThumbnailing

struct FileEntry: Identifiable, Equatable {
    let url: URL
    let name: String
    let addedDate: Date
    let isDirectory: Bool

    var id: URL { url }
}

/// Backs the Downloads stack and the Trash tile.
///
/// Folder access is deferred until the Dock is first shown, so the macOS privacy prompt for the
/// Downloads folder appears in context rather than at login. Changes are picked up through a
/// file-system event source on the folder, not by polling.
final class FileStackManager: ObservableObject {
    static let shared = FileStackManager()

    static let stackLimit = 24

    @Published private(set) var downloads: [FileEntry] = []
    @Published private(set) var isTrashFull: Bool = false
    @Published private(set) var thumbnails: [URL: NSImage] = [:]

    let downloadsURL: URL? = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
    let trashURL: URL? = FileManager.default.urls(for: .trashDirectory, in: .userDomainMask).first

    private let ioQueue = DispatchQueue(label: "com.orbdock.files", qos: .utility)
    private var directorySource: DispatchSourceFileSystemObject?
    private var isActive = false
    private var pendingRefresh: DispatchWorkItem?
    private var iconCache: [URL: NSImage] = [:]
    private var requestedThumbnails = Set<URL>()
    private var trashKnownFull = false

    private init() {}

    deinit {
        directorySource?.cancel()
    }

    /// Starts watching Downloads (idempotent). Safe to call on every Dock reveal.
    func activate() {
        refreshTrash()
        guard !isActive else { return }
        isActive = true
        refreshDownloads()
        startWatchingDownloads()
    }

    // MARK: - Downloads

    func refreshDownloads() {
        guard let folder = downloadsURL else { return }
        ioQueue.async { [weak self] in
            let entries = Self.recentEntries(in: folder, limit: Self.stackLimit)
            DispatchQueue.main.async {
                guard let self else { return }
                if self.downloads != entries {
                    self.downloads = entries
                }
            }
        }
    }

    static func recentEntries(in folder: URL, limit: Int) -> [FileEntry] {
        let keys: [URLResourceKey] = [.addedToDirectoryDateKey, .creationDateKey, .isDirectoryKey, .isPackageKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else { return [] }

        let entries: [FileEntry] = urls.compactMap { url in
            let values = try? url.resourceValues(forKeys: Set(keys))
            let added = values?.addedToDirectoryDate ?? values?.creationDate ?? .distantPast
            let isFolder = (values?.isDirectory ?? false) && !(values?.isPackage ?? false)
            return FileEntry(
                url: url,
                name: FileManager.default.displayName(atPath: url.path),
                addedDate: added,
                isDirectory: isFolder
            )
        }
        return Array(entries.sorted { $0.addedDate > $1.addedDate }.prefix(limit))
    }

    /// Opening a privacy-protected folder blocks the calling thread until the user answers the
    /// macOS consent prompt, so it must never happen on the main thread.
    private func startWatchingDownloads() {
        guard let folder = downloadsURL else { return }
        ioQueue.async { [weak self] in
            let descriptor = Darwin.open(folder.path, O_EVTONLY)
            guard descriptor >= 0 else { return }
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: descriptor,
                eventMask: [.write, .rename, .delete],
                queue: .main
            )
            source.setEventHandler { [weak self] in
                self?.scheduleRefresh()
            }
            source.setCancelHandler {
                Darwin.close(descriptor)
            }
            source.resume()
            DispatchQueue.main.async {
                self?.directorySource = source
            }
        }
    }

    private func scheduleRefresh() {
        pendingRefresh?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.refreshDownloads() }
        pendingRefresh = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    // MARK: - Icons & Thumbnails

    func icon(for entry: FileEntry) -> NSImage {
        if let cached = iconCache[entry.url] { return cached }
        let image = NSWorkspace.shared.icon(forFile: entry.url.path)
        iconCache[entry.url] = image
        return image
    }

    /// Best available preview: a Quick Look thumbnail once generated, the file icon until then.
    func preview(for entry: FileEntry, pointSize: CGFloat) -> NSImage {
        if let thumbnail = thumbnails[entry.url] { return thumbnail }
        requestThumbnail(for: entry, pointSize: pointSize)
        return icon(for: entry)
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

    /// ~/.Trash is privacy-protected; when it cannot be read the tile simply shows the
    /// state OrbDock itself last produced.
    func refreshTrash() {
        guard let trash = trashURL else { return }
        ioQueue.async { [weak self] in
            let contents = try? FileManager.default.contentsOfDirectory(atPath: trash.path)
            DispatchQueue.main.async {
                guard let self else { return }
                let full = contents.map { !$0.filter { $0 != ".DS_Store" }.isEmpty } ?? self.trashKnownFull
                if self.isTrashFull != full {
                    self.isTrashFull = full
                }
            }
        }
    }

    // MARK: - Actions

    func open(_ entry: FileEntry) {
        NSWorkspace.shared.open(entry.url)
    }

    func reveal(_ entry: FileEntry) {
        NSWorkspace.shared.activateFileViewerSelecting([entry.url])
    }

    func openDownloadsFolder() {
        guard let folder = downloadsURL else { return }
        NSWorkspace.shared.open(folder)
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
                self.refreshDownloads()
                completion?(error == nil)
            }
        }
    }
}
