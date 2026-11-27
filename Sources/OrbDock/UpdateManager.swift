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
    let htmlURL: String
    let assets: [Asset]

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case name
        case body
        case htmlURL = "html_url"
        case assets
    }
}

enum UpdateState: Equatable {
    case idle
    case checking
    case upToDate(latestVersion: String)
    case available(version: String, notes: String, releaseURL: URL, downloadURL: URL?, assetName: String?)
    case downloading(version: String, progress: Double)
    case installing(version: String)
    case failed(message: String)
}

/// Native GitHub Releases self-updater for OrbDock (`fancyecho/OrbDock`).
/// Checks latest GitHub Release, verifies downloaded archives (HTTP status, file size,
/// optional SHA-256 checksum, bundle ID, version, and code signature) BEFORE terminating,
/// then safely swaps & relaunches using a parameterized script with rollback protection.
final class UpdateManager: NSObject, ObservableObject, URLSessionDownloadDelegate {
    static let shared = UpdateManager()

    static let repoOwner = "fancyecho"
    static let repoName = "OrbDock"

    static var latestReleaseAPIURL: URL {
        URL(string: "https://api.github.com/repos/\(repoOwner)/\(repoName)/releases/latest")!
    }

    static var releasesPageURL: URL {
        URL(string: "https://github.com/\(repoOwner)/\(repoName)/releases")!
    }

    @Published private(set) var state: UpdateState = .idle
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
        if case .available(let v, _, _, _, _) = state { return v }
        return nil
    }

    private let lastCheckKey = "orbdock.lastUpdateCheckTimestamp"
    private let checkIntervalSeconds: TimeInterval = 86_400
    private var backgroundScheduler: NSBackgroundActivityScheduler?

    private var downloadSession: URLSession?
    private var pendingDownloadVersion: String = ""
    private var pendingDownloadIsDMG: Bool = true
    private var pendingExpectedSize: Int = 0
    private var pendingChecksumURL: URL?

    private override init() {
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

    func checkForUpdates(userInitiated: Bool) {
        let performCheck = { [weak self] in
            guard let self else { return }
            if case .checking = self.state { return }
            if case .downloading = self.state { return }
            if case .installing = self.state { return }

            if userInitiated {
                self.state = .checking
            }

            var request = URLRequest(url: Self.latestReleaseAPIURL)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.setValue("OrbDock/\(self.currentVersion)", forHTTPHeaderField: "User-Agent")
            request.timeoutInterval = 15

            URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
                guard let self else { return }
                UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: self.lastCheckKey)

                if let error {
                    DispatchQueue.main.async {
                        if userInitiated {
                            self.state = .failed(message: "检查更新失败：\(error.localizedDescription)")
                        }
                    }
                    return
                }

                if let http = response as? HTTPURLResponse {
                    if http.statusCode == 404 {
                        DispatchQueue.main.async {
                            if userInitiated {
                                self.state = .upToDate(latestVersion: self.currentVersion)
                                self.presentUpToDateAlert(version: self.normalizedVersion(self.currentVersion))
                            }
                        }
                        return
                    }
                    if http.statusCode == 403 || http.statusCode == 429 {
                        DispatchQueue.main.async {
                            if userInitiated {
                                self.state = .failed(message: "GitHub API 请求频率受限（HTTP \(http.statusCode)），请稍后再试。")
                            }
                        }
                        return
                    }
                    guard (200...299).contains(http.statusCode) else {
                        DispatchQueue.main.async {
                            if userInitiated {
                                self.state = .failed(message: "GitHub 服务返回异常状态码（HTTP \(http.statusCode)）。")
                            }
                        }
                        return
                    }
                }

                guard let data,
                      let release = try? JSONDecoder().decode(GitHubRelease.self, from: data) else {
                    DispatchQueue.main.async {
                        if userInitiated {
                            self.state = .failed(message: "无法解析 GitHub Release 信息")
                        }
                    }
                    return
                }

                let remoteVersion = self.normalizedVersion(release.tagName)
                let localVersion = self.normalizedVersion(self.currentVersion)
                let releaseURL = URL(string: release.htmlURL) ?? Self.releasesPageURL

                let preferredAsset = release.assets.first(where: { $0.name.lowercased().hasSuffix(".dmg") })
                    ?? release.assets.first(where: { $0.name.lowercased().hasSuffix(".zip") })
                let downloadURL = preferredAsset.flatMap { URL(string: $0.browserDownloadURL) }

                let checksumAsset: GitHubRelease.Asset? = preferredAsset.flatMap { asset in
                    let expectedName = (asset.name + ".sha256").lowercased()
                    return release.assets.first(where: { $0.name.lowercased() == expectedName })
                        ?? release.assets.first(where: { $0.name.lowercased().hasSuffix(".sha256") })
                }
                let checksumURL = checksumAsset.flatMap { URL(string: $0.browserDownloadURL) }

                DispatchQueue.main.async {
                    self.pendingExpectedSize = preferredAsset?.size ?? 0
                    self.pendingChecksumURL = checksumURL

                    if self.isVersion(remoteVersion, newerThan: localVersion) {
                        let notes = (release.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        self.state = .available(
                            version: remoteVersion,
                            notes: notes.isEmpty ? "包含新功能优化与体验改进。" : notes,
                            releaseURL: releaseURL,
                            downloadURL: downloadURL,
                            assetName: preferredAsset?.name
                        )
                        if userInitiated {
                            self.presentUpdateAlert(
                                version: remoteVersion,
                                notes: notes,
                                releaseURL: releaseURL,
                                canAutoInstall: downloadURL != nil
                            )
                        }
                    } else {
                        self.state = .upToDate(latestVersion: remoteVersion)
                        if userInitiated {
                            self.presentUpToDateAlert(version: localVersion)
                        }
                    }
                }
            }.resume()
        }

        if Thread.isMainThread {
            performCheck()
        } else {
            DispatchQueue.main.async(execute: performCheck)
        }
    }

    // MARK: - Download, Pre-Verification & Safe Parameterized Install

    func startDownloadAndInstall() {
        guard case .available(let version, _, let releaseURL, let downloadURL, let assetName) = state else { return }
        guard let downloadURL else {
            NSWorkspace.shared.open(releaseURL)
            return
        }

        downloadSession?.invalidateAndCancel()
        downloadSession = nil

        pendingDownloadVersion = version
        let lowerName = (assetName ?? downloadURL.lastPathComponent).lowercased()
        pendingDownloadIsDMG = lowerName.hasSuffix(".dmg") || !lowerName.hasSuffix(".zip")
        state = .downloading(version: version, progress: 0.0)

        let config = URLSessionConfiguration.default
        let session = URLSession(configuration: config, delegate: self, delegateQueue: .main)
        self.downloadSession = session
        session.downloadTask(with: downloadURL).resume()
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let ratio = min(max(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite), 0), 1)
        state = .downloading(version: pendingDownloadVersion, progress: ratio)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let version = pendingDownloadVersion
        let isDMG = pendingDownloadIsDMG
        let expectedSize = pendingExpectedSize
        let checksumURL = pendingChecksumURL

        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            state = .failed(message: "下载失败：服务器返回 HTTP \(http.statusCode)")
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
            if expectedSize > 0 {
                let attrs = try FileManager.default.attributesOfItem(atPath: localFile.path)
                let actualSize = (attrs[.size] as? NSNumber)?.intValue ?? 0
                guard actualSize == expectedSize else {
                    try? FileManager.default.removeItem(at: tempDir)
                    state = .failed(message: "安装包大小校验失败（预期 \(expectedSize) 字节，实际 \(actualSize) 字节）。")
                    return
                }
            }

            state = .installing(version: version)
            verifyAndInstallArchive(
                at: localFile,
                workDir: tempDir,
                isDMG: isDMG,
                expectedVersion: version,
                checksumURL: checksumURL
            )
        } catch {
            try? FileManager.default.removeItem(at: tempDir)
            state = .failed(message: "保存安装包失败：\(error.localizedDescription)")
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        session.finishTasksAndInvalidate()
        if downloadSession === session {
            downloadSession = nil
        }
        if let error {
            state = .failed(message: "下载更新失败：\(error.localizedDescription)")
        }
    }

    private func verifyAndInstallArchive(
        at archiveURL: URL,
        workDir: URL,
        isDMG: Bool,
        expectedVersion: String,
        checksumURL: URL?
    ) {
        let currentAppURL = Bundle.main.bundleURL.standardizedFileURL
        guard currentAppURL.pathExtension == "app" else {
            NSWorkspace.shared.open(archiveURL)
            state = .idle
            return
        }

        let parentDir = currentAppURL.deletingLastPathComponent().path
        guard FileManager.default.isWritableFile(atPath: parentDir) else {
            NSWorkspace.shared.open(archiveURL)
            state = .failed(message: "当前目录无写入权限，已为你打开安装包，请手动拖入「应用程序」覆盖更新。")
            return
        }

        let currentBundleID = Bundle.main.bundleIdentifier

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }

            func fail(_ message: String, mountPoint: URL? = nil) {
                if let mountPoint {
                    _ = self.runTool("/usr/bin/hdiutil", ["detach", mountPoint.path, "-quiet"])
                }
                try? FileManager.default.removeItem(at: workDir)
                DispatchQueue.main.async {
                    self.state = .failed(message: message)
                }
            }

            // 1) Optional SHA-256 verification when a .sha256 sidecar asset is published
            if let checksumURL {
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
            if isDMG {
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
                sourceAppURL = self.findAppBundle(in: mountPoint)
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
            if let mp = mountedDir {
                _ = self.runTool("/usr/bin/hdiutil", ["detach", mp.path, "-quiet"])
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
            let candidateVersion = self.normalizedVersion(
                (candidateBundle.infoDictionary?["CFBundleShortVersionString"] as? String) ?? ""
            )
            if !candidateVersion.isEmpty && candidateVersion != expectedVersion {
                fail("更新包版本号不匹配（预期 v\(expectedVersion)，实际 v\(candidateVersion)）。")
                return
            }

            // 5) Verify Code Signature Integrity
            let signStatus = self.runTool("/usr/bin/codesign", ["--verify", "--deep", "--strict", stagedAppURL.path])
            guard signStatus == 0 else {
                fail("更新包代码签名校验未通过，已中止安装。")
                return
            }

            // 6) Launch fixed, parameterized swap script (no string interpolation, guaranteed relaunch)
            let swapScript = """
            #!/usr/bin/env bash
            set -euo pipefail
            STAGED_APP="$1"
            TARGET_APP="$2"
            PARENT_PID="$3"
            WORK_DIR="$4"
            BACKUP_APP="${TARGET_APP}.bak"

            cleanup_and_relaunch() {
                if [ ! -d "$TARGET_APP" ] && [ -d "$BACKUP_APP" ]; then
                    mv "$BACKUP_APP" "$TARGET_APP" || true
                fi
                open "$TARGET_APP" || true
                rm -rf "$WORK_DIR" || true
            }
            trap cleanup_and_relaunch EXIT

            for _ in $(seq 1 100); do
                if ! kill -0 "$PARENT_PID" 2>/dev/null; then
                    break
                fi
                sleep 0.1
            done

            rm -rf "$BACKUP_APP"
            mv "$TARGET_APP" "$BACKUP_APP"
            if ditto "$STAGED_APP" "$TARGET_APP"; then
                rm -rf "$BACKUP_APP"
            else
                mv "$BACKUP_APP" "$TARGET_APP"
                exit 1
            fi
            """

            let scriptURL = workDir.appendingPathComponent("apply_update.sh")
            do {
                try swapScript.write(to: scriptURL, atomically: true, encoding: .utf8)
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

    // MARK: - Native Alerts

    private func presentUpdateAlert(version: String, notes: String, releaseURL: URL, canAutoInstall: Bool) {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "发现 OrbDock 新版本 v\(version)"
        alert.informativeText = notes.isEmpty
            ? "当前版本为 v\(currentVersion)，建议升级以获得最新功能与体验优化。"
            : "当前版本：v\(currentVersion)\n\n更新内容：\n\(notes)"
        alert.alertStyle = .informational
        if canAutoInstall {
            alert.addButton(withTitle: "立即下载并自动更新")
        }
        alert.addButton(withTitle: "前往 GitHub 查看")
        alert.addButton(withTitle: "稍后提醒")

        let response = alert.runModal()
        if canAutoInstall {
            if response == .alertFirstButtonReturn {
                startDownloadAndInstall()
            } else if response == .alertSecondButtonReturn {
                NSWorkspace.shared.open(releaseURL)
            }
        } else if response == .alertFirstButtonReturn {
            NSWorkspace.shared.open(releaseURL)
        }
    }

    private func presentUpToDateAlert(version: String) {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "OrbDock 已是最新版本"
        alert.informativeText = "当前运行的是 v\(version)，暂无可用更新。"
        alert.alertStyle = .informational
        alert.addButton(withTitle: "好")
        alert.runModal()
    }

    // MARK: - SemVer Comparison

    private func normalizedVersion(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.lowercased().hasPrefix("v") {
            return String(trimmed.dropFirst())
        }
        return trimmed
    }

    private func isVersion(_ lhs: String, newerThan rhs: String) -> Bool {
        let lParts = lhs.split(separator: ".").map { Int($0.prefix(while: \.isNumber)) ?? 0 }
        let rParts = rhs.split(separator: ".").map { Int($0.prefix(while: \.isNumber)) ?? 0 }
        let count = max(lParts.count, rParts.count)
        for i in 0..<count {
            let l = i < lParts.count ? lParts[i] : 0
            let r = i < rParts.count ? rParts[i] : 0
            if l != r { return l > r }
        }
        return false
    }
}
