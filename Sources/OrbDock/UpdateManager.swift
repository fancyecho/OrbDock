import AppKit
import Combine
import CryptoKit
import Foundation

struct GitHubRelease: Decodable {
    struct Asset: Decodable {
        let name: String
        let browserDownloadURL: String
        let size: Int

        enum CodingKeys: String, CodingKey {
            case name
            case browserDownloadURL = "browser_download_url"
            case size
        }
    }

    let tagName: String
    let name: String?
    let body: String?
    let publishedAt: String?
    let htmlURL: String
    let assets: [Asset]

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case name
        case body
        case publishedAt = "published_at"
        case htmlURL = "html_url"
        case assets
    }
}

/// A published version of OrbDock: what it brings, and where to get it.
struct AppRelease: Equatable {
    let version: String
    /// Markdown, as written on GitHub (see `ReleaseNotes`).
    let notes: String
    let publishedAt: Date?
    let pageURL: URL
    let downloadURL: URL?
    let assetName: String?
    /// Size of the download in bytes; 0 when GitHub doesn't say.
    let size: Int
    var checksumURL: URL?

    /// Anything that isn't plainly a ZIP is opened as a disk image.
    var isDiskImage: Bool { !(assetName ?? downloadURL?.lastPathComponent ?? "").lowercased().hasSuffix(".zip") }
}

extension AppRelease {
    init(_ release: GitHubRelease) {
        let asset = release.assets.first { $0.name.lowercased().hasSuffix(".dmg") }
            ?? release.assets.first { $0.name.lowercased().hasSuffix(".zip") }
        let checksum = asset.flatMap { asset in
            release.assets.first { $0.name.lowercased() == (asset.name + ".sha256").lowercased() }
                ?? release.assets.first { $0.name.lowercased().hasSuffix(".sha256") }
        }
        self.init(
            version: AppVersion.normalized(release.tagName),
            notes: (release.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
            publishedAt: release.publishedAt.flatMap { ISO8601DateFormatter().date(from: $0) },
            pageURL: URL(string: release.htmlURL) ?? UpdateManager.releasesPageURL,
            downloadURL: asset.flatMap { URL(string: $0.browserDownloadURL) },
            assetName: asset?.name,
            size: asset?.size ?? 0,
            checksumURL: checksum.flatMap { URL(string: $0.browserDownloadURL) }
        )
    }
}

enum AppVersion {
    static func normalized(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.lowercased().hasPrefix("v") ? String(trimmed.dropFirst()) : trimmed
    }

    static func isVersion(_ lhs: String, newerThan rhs: String) -> Bool {
        func parts(_ version: String) -> [Int] { version.split(separator: ".").map { Int($0.prefix(while: \.isNumber)) ?? 0 } }
        let (l, r) = (parts(lhs), parts(rhs))
        for index in 0..<max(l.count, r.count) {
            let (left, right) = (index < l.count ? l[index] : 0, index < r.count ? r[index] : 0)
            if left != right { return left > right }
        }
        return false
    }
}

enum UpdateState: Equatable {
    case idle
    case checking
    /// Nothing newer. `latest` is the version in use, unless this one is ahead of what is published.
    case upToDate(latest: AppRelease?)
    case available(AppRelease)
    case downloading(AppRelease, progress: Double)
    case installing(AppRelease)
    /// `release` is the update that couldn't be installed; nil when the check itself failed.
    case failed(message: String, release: AppRelease?)

    /// The version this state is about, if it knows one.
    var release: AppRelease? {
        switch self {
        case .idle, .checking: return nil
        case .upToDate(let release), .failed(_, let release): return release
        case .available(let release), .downloading(let release, _), .installing(let release): return release
        }
    }

    var isBusy: Bool {
        switch self {
        case .checking, .downloading, .installing: return true
        case .idle, .upToDate, .available, .failed: return false
        }
    }
}

/// Native GitHub Releases self-updater for OrbDock (`fancyecho/OrbDock`).
/// Checks latest GitHub Release, verifies downloaded archives (HTTP status, file size,
/// optional SHA-256 checksum, bundle ID, version, code signature, and signer) BEFORE terminating,
/// then safely swaps & relaunches using a parameterized script with rollback protection.
final class UpdateManager: NSObject, ObservableObject, URLSessionDownloadDelegate {
    static let shared = UpdateManager()

    static let repoOwner = "fancyecho"
    static let repoName = "OrbDock"

    static var latestReleaseAPIURL: URL {
        URL(string: "https://api.github.com/repos/\(repoOwner)/\(repoName)/releases/latest")!
    }

    static var repositoryURL: URL {
        URL(string: "https://github.com/\(repoOwner)/\(repoName)")!
    }

    static var releasesPageURL: URL {
        URL(string: "https://github.com/\(repoOwner)/\(repoName)/releases")!
    }

    @Published private(set) var state: UpdateState
    /// Preferences shows the release `state` is about, with its notes.
    @Published var isShowingRelease = false
    @Published var autoCheckEnabled: Bool {
        didSet {
            UserDefaults.standard.set(autoCheckEnabled, forKey: "orbdock.autoCheckUpdates")
            if autoCheckEnabled {
                schedulePeriodicChecks()
            } else {
                backgroundScheduler?.invalidate()
                backgroundScheduler = nil
            }
        }
    }

    /// True right before `NSApp.terminate(nil)` is called to swap in a verified update.
    /// Allows `AppDelegate` to avoid restoring the hidden system Dock across a self-update restart.
    private(set) var isTerminatingForUpdate: Bool = false

    var currentVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0.0.0-dev"
    }

    var availableVersion: String? {
        if case .available(let release) = state { return release.version }
        return nil
    }

    private let lastCheckKey = "orbdock.lastUpdateCheckTimestamp"
    private let checkIntervalSeconds: TimeInterval = 86_400
    private var backgroundScheduler: NSBackgroundActivityScheduler?

    private var downloadSession: URLSession?

    /// The app has one, `shared`. Others only stand in for it at a given state, in tests.
    init(state: UpdateState = .idle) {
        self.state = state
        self.autoCheckEnabled = UserDefaults.standard.object(forKey: "orbdock.autoCheckUpdates") as? Bool ?? true
        super.init()
    }

    // MARK: - Check for Updates (Launch + Periodic 24h Background Scheduler)

    func checkOnLaunchIfNeeded() {
        if autoCheckEnabled {
            schedulePeriodicChecks()
        }
        guard autoCheckEnabled else { return }
        let lastTs = UserDefaults.standard.double(forKey: lastCheckKey)
        let elapsed = Date().timeIntervalSince1970 - lastTs
        guard elapsed >= checkIntervalSeconds else { return }
        checkForUpdates(userInitiated: false)
    }

    private func schedulePeriodicChecks() {
        backgroundScheduler?.invalidate()
        let scheduler = NSBackgroundActivityScheduler(identifier: "com.orbdock.app.periodicUpdateCheck")
        scheduler.repeats = true
        scheduler.interval = checkIntervalSeconds
        scheduler.tolerance = 3_600
        scheduler.schedule { [weak self] completion in
            DispatchQueue.main.async {
                guard let self, self.autoCheckEnabled else {
                    completion(.finished)
                    return
                }
                let lastTs = UserDefaults.standard.double(forKey: self.lastCheckKey)
                if Date().timeIntervalSince1970 - lastTs >= self.checkIntervalSeconds {
                    self.checkForUpdates(userInitiated: false)
                }
                completion(.finished)
            }
        }
        backgroundScheduler = scheduler
    }

    /// The user hears back whatever the outcome; a check in the background only speaks up when
    /// there is something new.
    func checkForUpdates(userInitiated: Bool) {
        guard !state.isBusy else { return }
        if userInitiated { state = .checking }

        var request = URLRequest(url: Self.latestReleaseAPIURL)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("OrbDock/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 15

        URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            let result = Self.interpret(data: data, response: response, error: error)
            DispatchQueue.main.async { self?.finishCheck(result, userInitiated: userInitiated) }
        }.resume()
    }

    enum CheckResult: Equatable {
        case release(AppRelease)
        case noneYet
        case failed(String)
    }

    static func interpret(data: Data?, response: URLResponse?, error: Error?) -> CheckResult {
        if let error { return .failed(error.localizedDescription) }
        if let status = (response as? HTTPURLResponse)?.statusCode {
            switch status {
            case 200...299: break
            case 404: return .noneYet
            case 403, 429: return .failed("查询太频繁了，请过一会儿再试。")
            default: return .failed("GitHub 暂时没有正常响应（\(status)）。")
            }
        }
        guard let data, let release = try? JSONDecoder().decode(GitHubRelease.self, from: data) else {
            return .failed("没有读懂 GitHub 返回的版本信息。")
        }
        return .release(AppRelease(release))
    }

    private func finishCheck(_ result: CheckResult, userInitiated: Bool) {
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: lastCheckKey)
        // Something else may have begun while a background check was out.
        guard userInitiated || !state.isBusy else { return }
        switch result {
        case .release(let release) where AppVersion.isVersion(release.version, newerThan: AppVersion.normalized(currentVersion)):
            state = .available(release)
            if userInitiated { isShowingRelease = true }
        case .release(let release):
            guard userInitiated else { return }
            state = .upToDate(latest: release.version == AppVersion.normalized(currentVersion) ? release : nil)
        case .noneYet:
            if userInitiated { state = .upToDate(latest: nil) }
        case .failed(let message):
            if userInitiated { state = .failed(message: message, release: nil) }
        }
    }

    // MARK: - Download, Pre-Verification & Safe Parameterized Install

    func startDownloadAndInstall() {
        let release: AppRelease
        switch state {
        case .available(let found), .failed(_, let found?): release = found
        default: return
        }
        guard let downloadURL = release.downloadURL else {
            NSWorkspace.shared.open(release.pageURL)
            return
        }

        downloadSession?.invalidateAndCancel()
        state = .downloading(release, progress: 0)
        let session = URLSession(configuration: .default, delegate: self, delegateQueue: .main)
        downloadSession = session
        session.downloadTask(with: downloadURL).resume()
    }

    func cancelDownload() {
        guard case .downloading(let release, _) = state else { return }
        let session = downloadSession
        downloadSession = nil
        session?.invalidateAndCancel()
        state = .available(release)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard session === downloadSession, totalBytesExpectedToWrite > 0,
              case .downloading(let release, _) = state else { return }
        let ratio = min(max(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite), 0), 1)
        state = .downloading(release, progress: ratio)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard session === downloadSession, case .downloading(let release, _) = state else { return }
        let isDMG = release.isDiskImage

        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            state = .failed(message: "下载失败：服务器返回 HTTP \(http.statusCode)", release: release)
            return
        }

        // Always use a fixed safe archive filename to eliminate any path traversal risk
        let safeArchiveName = isDMG ? "update.dmg" : "update.zip"
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("OrbDockUpdate-\(UUID().uuidString)")
        let localFile = tempDir.appendingPathComponent(safeArchiveName)

        do {
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: location, to: localFile)

            // Verify downloaded file size if GitHub provided one
            if release.size > 0 {
                let attrs = try FileManager.default.attributesOfItem(atPath: localFile.path)
                let actualSize = (attrs[.size] as? NSNumber)?.intValue ?? 0
                guard actualSize == release.size else {
                    try? FileManager.default.removeItem(at: tempDir)
                    state = .failed(message: "安装包不完整（应为 \(release.size) 字节，实际 \(actualSize) 字节）。", release: release)
                    return
                }
            }

            state = .installing(release)
            verifyAndInstall(release, from: localFile, workDir: tempDir)
        } catch {
            try? FileManager.default.removeItem(at: tempDir)
            state = .failed(message: "保存安装包失败：\(error.localizedDescription)", release: release)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        session.finishTasksAndInvalidate()
        // One that was cancelled is no longer the current session, and is nobody's failure.
        guard downloadSession === session else { return }
        downloadSession = nil
        if let error, case .downloading(let release, _) = state {
            state = .failed(message: "下载没有完成：\(error.localizedDescription)", release: release)
        }
    }

    private func verifyAndInstall(_ release: AppRelease, from archiveURL: URL, workDir: URL) {
        let currentAppURL = Bundle.main.bundleURL.standardizedFileURL
        guard currentAppURL.pathExtension == "app" else {
            NSWorkspace.shared.open(archiveURL)
            state = .idle
            return
        }

        let parentDir = currentAppURL.deletingLastPathComponent().path
        guard FileManager.default.isWritableFile(atPath: parentDir) else {
            NSWorkspace.shared.open(archiveURL)
            state = .failed(message: "OrbDock 所在的文件夹无法写入。已打开安装包，请把它拖入“应用程序”完成更新。", release: release)
            return
        }

        let currentBundleID = Bundle.main.bundleIdentifier

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }

            func fail(_ message: String, mountPoint: URL? = nil) {
                if let mountPoint { self.detach(mountPoint) }
                try? FileManager.default.removeItem(at: workDir)
                DispatchQueue.main.async {
                    self.state = .failed(message: message, release: release)
                }
            }

            // 1) Optional SHA-256 verification when a .sha256 sidecar asset is published
            if let checksumURL = release.checksumURL {
                if let expectedHash = self.fetchExpectedSHA256(from: checksumURL) {
                    guard let actualHash = self.computeFileSHA256(at: archiveURL),
                          actualHash == expectedHash else {
                        fail("安装包 SHA-256 校验失败，已中止更新以保护系统安全。")
                        return
                    }
                } else {
                    fail("无法下载或解析安装包 SHA-256 校验文件，已中止更新。")
                    return
                }
            }

            // 2) Stage & extract/mount in Swift BEFORE terminating so errors never kill the app
            let stageDir = workDir.appendingPathComponent("stage")
            let stagedAppURL = stageDir.appendingPathComponent("OrbDock.app")
            var mountedDir: URL?

            do {
                try FileManager.default.createDirectory(at: stageDir, withIntermediateDirectories: true)
            } catch {
                fail("创建更新临时目录失败：\(error.localizedDescription)")
                return
            }

            let sourceAppURL: URL?
            if release.isDiskImage {
                let mountPoint = workDir.appendingPathComponent("mount")
                try? FileManager.default.createDirectory(at: mountPoint, withIntermediateDirectories: true)
                let attachStatus = self.runTool(
                    "/usr/bin/hdiutil",
                    ["attach", archiveURL.path, "-nobrowse", "-quiet", "-readonly", "-mountpoint", mountPoint.path]
                )
                guard attachStatus == 0 else {
                    fail("挂载更新镜像（DMG）失败，文件可能已损坏。")
                    return
                }
                mountedDir = mountPoint
                // The enumerator holds the image until it is released, and the image can't be detached before.
                sourceAppURL = autoreleasepool { self.findAppBundle(in: mountPoint) }
            } else {
                let unzipDir = workDir.appendingPathComponent("unzip")
                try? FileManager.default.createDirectory(at: unzipDir, withIntermediateDirectories: true)
                let unzipStatus = self.runTool("/usr/bin/ditto", ["-xk", archiveURL.path, unzipDir.path])
                guard unzipStatus == 0 else {
                    fail("解压更新包（ZIP）失败，文件可能已损坏。")
                    return
                }
                sourceAppURL = self.findAppBundle(in: unzipDir)
            }

            guard let foundApp = sourceAppURL else {
                fail("安装包中未找到有效的 OrbDock.app。", mountPoint: mountedDir)
                return
            }

            // Copy to local stageDir so we can detach the DMG cleanly before swapping
            let copyStatus = self.runTool("/usr/bin/ditto", [foundApp.path, stagedAppURL.path])
            if let mountPoint = mountedDir {
                self.detach(mountPoint)
                mountedDir = nil
            }
            guard copyStatus == 0 else {
                fail("准备更新文件失败。")
                return
            }

            // 3) Verify Bundle Identifier
            guard let candidateBundle = Bundle(url: stagedAppURL) else {
                fail("无法读取新版本应用的 Bundle 信息。")
                return
            }
            if let currentBundleID, candidateBundle.bundleIdentifier != currentBundleID {
                fail("更新包 Bundle ID 不匹配（\(candidateBundle.bundleIdentifier ?? "未知")），已拒绝安装。")
                return
            }

            // 4) Verify Version matches release tag
            let candidateVersion = AppVersion.normalized(
                (candidateBundle.infoDictionary?["CFBundleShortVersionString"] as? String) ?? ""
            )
            if !candidateVersion.isEmpty && candidateVersion != release.version {
                fail("更新包版本号不匹配（预期 v\(release.version)，实际 v\(candidateVersion)）。")
                return
            }

            // 5) Verify Code Signature Integrity
            let signStatus = self.runTool("/usr/bin/codesign", ["--verify", "--deep", "--strict", stagedAppURL.path])
            guard signStatus == 0 else {
                fail("更新包代码签名校验未通过，已中止安装。")
                return
            }

            // 6) Verify it is signed by whoever signed this app
            guard UpdateSignature.isUpdate(at: stagedAppURL, signedLikeAppAt: currentAppURL) else {
                fail("更新包和当前版本不是用同一张证书签名的，已中止安装。请到 GitHub 确认后手动下载。")
                return
            }

            // 7) Launch the swap script
            let scriptURL = workDir.appendingPathComponent("apply_update.sh")
            do {
                try Self.swapScript.write(to: scriptURL, atomically: true, encoding: .utf8)
                try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)

                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/bin/bash")
                process.arguments = [
                    scriptURL.path,
                    stagedAppURL.path,
                    currentAppURL.path,
                    "\(ProcessInfo.processInfo.processIdentifier)",
                    workDir.path
                ]
                process.standardOutput = FileHandle.nullDevice
                process.standardError = FileHandle.nullDevice
                try process.run()

                DispatchQueue.main.async {
                    self.isTerminatingForUpdate = true
                    NSApp.terminate(nil)
                }
            } catch {
                fail("启动更新安装器失败：\(error.localizedDescription)")
            }
        }
    }

    /// Puts the new app (`$1`) in the place of the old one (`$2`) once the old one's process (`$3`) is
    /// gone, opens whichever is there in the end, and clears away the download (`$4`). Everything comes
    /// as an argument, so nothing needs quoting.
    static let swapScript = """
    #!/usr/bin/env bash
    set -euo pipefail
    STAGED_APP="$1"
    TARGET_APP="$2"
    PARENT_PID="$3"
    WORK_DIR="$4"
    BACKUP_APP="${TARGET_APP}.bak"

    \(AppRelauncher.waitForExit)

    cleanup_and_relaunch() {
        if [ ! -d "$TARGET_APP" ] && [ -d "$BACKUP_APP" ]; then
            mv "$BACKUP_APP" "$TARGET_APP" || true
        fi
        open "$TARGET_APP" || true
        rm -rf "$WORK_DIR" || true
    }
    trap cleanup_and_relaunch EXIT

    wait_for_exit "$PARENT_PID"

    rm -rf "$BACKUP_APP"
    mv "$TARGET_APP" "$BACKUP_APP"
    if ditto "$STAGED_APP" "$TARGET_APP"; then
        rm -rf "$BACKUP_APP"
    else
        rm -rf "$TARGET_APP"
        mv "$BACKUP_APP" "$TARGET_APP"
        exit 1
    fi
    """

    private func findAppBundle(in directory: URL) -> URL? {
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return nil }

        for case let url as URL in enumerator {
            let depth = url.pathComponents.count - directory.pathComponents.count
            if depth > 2 {
                enumerator.skipDescendants()
                continue
            }
            if url.pathExtension.lowercased() == "app" {
                return url
            }
        }
        return nil
    }

    private func fetchExpectedSHA256(from url: URL) -> String? {
        let semaphore = DispatchSemaphore(value: 0)
        var result: String?
        var request = URLRequest(url: url)
        request.timeoutInterval = 15

        URLSession.shared.dataTask(with: request) { data, response, _ in
            defer { semaphore.signal() }
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let data, let text = String(data: data, encoding: .utf8) else { return }
            let token = text
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .split(whereSeparator: { $0.isWhitespace })
                .first
                .map(String.init)?
                .lowercased()
            if let token, token.count == 64, token.allSatisfy({ $0.isHexDigit }) {
                result = token
            }
        }.resume()

        _ = semaphore.wait(timeout: .now() + 20)
        return result
    }

    private func computeFileSHA256(at url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        while autoreleasepool(invoking: {
            let chunk = handle.readData(ofLength: 1024 * 1024)
            if chunk.isEmpty { return false }
            hasher.update(data: chunk)
            return true
        }) {}
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// By force if something else is still reading it: it is a read-only copy, done with by now.
    private func detach(_ mountPoint: URL) {
        if runTool("/usr/bin/hdiutil", ["detach", mountPoint.path, "-quiet"]) != 0 {
            runTool("/usr/bin/hdiutil", ["detach", mountPoint.path, "-force", "-quiet"])
        }
    }

    @discardableResult
    private func runTool(_ path: String, _ arguments: [String]) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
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
