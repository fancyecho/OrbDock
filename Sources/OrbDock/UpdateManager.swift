import AppKit
import Combine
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
/// Checks latest GitHub Release, compares semantic versions, downloads `.dmg` / `.zip`,
/// and seamlessly replaces & relaunches the app bundle.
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
        didSet { UserDefaults.standard.set(autoCheckEnabled, forKey: "orbdock.autoCheckUpdates") }
    }

    var currentVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.0.0"
    }

    var availableVersion: String? {
        if case .available(let v, _, _, _, _) = state { return v }
        return nil
    }

    private let lastCheckKey = "orbdock.lastUpdateCheckTimestamp"
    private var downloadSession: URLSession?
    private var pendingDownloadVersion: String = ""
    private var pendingDownloadAssetName: String = ""

    private override init() {
        self.autoCheckEnabled = UserDefaults.standard.object(forKey: "orbdock.autoCheckUpdates") as? Bool ?? true
        super.init()
    }

    // MARK: - Check for Updates

    func checkOnLaunchIfNeeded() {
        guard autoCheckEnabled else { return }
        let lastTs = UserDefaults.standard.double(forKey: lastCheckKey)
        let elapsed = Date().timeIntervalSince1970 - lastTs
        // Check silently at most once every 24 hours
        guard elapsed >= 86_400 else { return }
        checkForUpdates(userInitiated: false)
    }

    func checkForUpdates(userInitiated: Bool) {
        if case .checking = state { return }
        if case .downloading = state { return }
        if case .installing = state { return }

        DispatchQueue.main.async {
            if userInitiated {
                self.state = .checking
            }
        }

        var request = URLRequest(url: Self.latestReleaseAPIURL)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("OrbDock/\(currentVersion)", forHTTPHeaderField: "User-Agent")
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

            if let http = response as? HTTPURLResponse, http.statusCode == 404 {
                DispatchQueue.main.async {
                    if userInitiated {
                        self.state = .upToDate(latestVersion: self.currentVersion)
                    }
                }
                return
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

            DispatchQueue.main.async {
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

    // MARK: - Download & Seamless Install

    func startDownloadAndInstall() {
        guard case .available(let version, _, let releaseURL, let downloadURL, let assetName) = state else { return }
        guard let downloadURL else {
            NSWorkspace.shared.open(releaseURL)
            return
        }

        pendingDownloadVersion = version
        pendingDownloadAssetName = assetName ?? downloadURL.lastPathComponent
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
        let fileName = pendingDownloadAssetName.isEmpty ? "OrbDock-Update.dmg" : pendingDownloadAssetName
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("OrbDockUpdate-\(UUID().uuidString)")

        do {
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
            let localFile = tempDir.appendingPathComponent(fileName)
            try FileManager.default.moveItem(at: location, to: localFile)

            state = .installing(version: version)
            installDownloadedArchive(at: localFile, workDir: tempDir)
        } catch {
            state = .failed(message: "保存安装包失败：\(error.localizedDescription)")
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            state = .failed(message: "下载更新失败：\(error.localizedDescription)")
        }
    }

    private func installDownloadedArchive(at archiveURL: URL, workDir: URL) {
        let currentAppURL = Bundle.main.bundleURL.standardizedFileURL
        guard currentAppURL.pathExtension == "app" else {
            // Running from raw swift build binary; just open the downloaded file
            NSWorkspace.shared.open(archiveURL)
            state = .idle
            return
        }

        let targetPath = currentAppURL.path
        let parentDir = currentAppURL.deletingLastPathComponent().path
        guard FileManager.default.isWritableFile(atPath: parentDir) else {
            // If app lives in a non-writable folder, open the DMG directly for manual drag-install
            NSWorkspace.shared.open(archiveURL)
            state = .failed(message: "当前目录无写入权限，已为你打开安装包，请手动拖入「应用程序」覆盖更新。")
            return
        }

        let currentPID = ProcessInfo.processInfo.processIdentifier
        let isDMG = archiveURL.pathExtension.lowercased() == "dmg"
        let scriptURL = workDir.appendingPathComponent("apply_update.sh")

        let script: String
        if isDMG {
            script = """
            #!/usr/bin/env bash
            set -euo pipefail
            MOUNT_DIR="\(workDir.path)/mount"
            mkdir -p "$MOUNT_DIR"
            hdiutil attach "\(archiveURL.path)" -nobrowse -quiet -mountpoint "$MOUNT_DIR"
            NEW_APP="$(find "$MOUNT_DIR" -maxdepth 2 -name '*.app' | head -n 1)"
            if [ -z "$NEW_APP" ]; then
                hdiutil detach "$MOUNT_DIR" -quiet || true
                exit 1
            fi
            while kill -0 \(currentPID) 2>/dev/null; do sleep 0.2; done
            rm -rf "\(targetPath).bak"
            mv "\(targetPath)" "\(targetPath).bak"
            if ditto "$NEW_APP" "\(targetPath)"; then
                rm -rf "\(targetPath).bak"
                xattr -dr com.apple.quarantine "\(targetPath)" 2>/dev/null || true
            else
                mv "\(targetPath).bak" "\(targetPath)"
            fi
            hdiutil detach "$MOUNT_DIR" -quiet || true
            open "\(targetPath)"
            rm -rf "\(workDir.path)"
            """
        } else {
            script = """
            #!/usr/bin/env bash
            set -euo pipefail
            UNZIP_DIR="\(workDir.path)/unzip"
            mkdir -p "$UNZIP_DIR"
            ditto -xk "\(archiveURL.path)" "$UNZIP_DIR"
            NEW_APP="$(find "$UNZIP_DIR" -maxdepth 2 -name '*.app' | head -n 1)"
            if [ -z "$NEW_APP" ]; then exit 1; fi
            while kill -0 \(currentPID) 2>/dev/null; do sleep 0.2; done
            rm -rf "\(targetPath).bak"
            mv "\(targetPath)" "\(targetPath).bak"
            if ditto "$NEW_APP" "\(targetPath)"; then
                rm -rf "\(targetPath).bak"
                xattr -dr com.apple.quarantine "\(targetPath)" 2>/dev/null || true
            else
                mv "\(targetPath).bak" "\(targetPath)"
            fi
            open "\(targetPath)"
            rm -rf "\(workDir.path)"
            """
        }

        do {
            try script.write(to: scriptURL, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/bash")
            process.arguments = [scriptURL.path]
            try process.run()

            // Terminate cleanly so the updater script swaps the bundle and relaunches OrbDock
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                NSApp.terminate(nil)
            }
        } catch {
            state = .failed(message: "启动更新安装器失败：\(error.localizedDescription)")
        }
    }

    // MARK: - Native Alerts

    private func presentUpdateAlert(version: String, notes: String, releaseURL: URL, canAutoInstall: Bool) {
        NSApp.activate(ignoringOtherApps: true)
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
        NSApp.activate(ignoringOtherApps: true)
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
