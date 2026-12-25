import SwiftUI

/// Where things stand with updates, in one row.
struct UpdateRow: View {
    @ObservedObject var updater: UpdateManager

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 11) {
                icon
                RowLabel(title: title, detail: detail)
                    .contentTransition(.opacity)
                Spacer(minLength: 12)
                action
            }
            if case .downloading(_, let progress) = updater.state {
                ProgressView(value: progress)
                    .accessibilityLabel("下载进度")
            }
        }
        .padding(.vertical, 2)
        .animation(.easeOut(duration: 0.2), value: title)
    }

    @ViewBuilder
    private var icon: some View {
        switch updater.state {
        case .checking, .installing:
            ProgressView()
                .controlSize(.small)
                .frame(width: RowIcon.size, height: RowIcon.size)
                .background(Color.primary.opacity(0.06), in: .rect(cornerRadius: 8, style: .continuous))
        case .idle: RowIcon(symbol: "arrow.triangle.2.circlepath")
        case .upToDate: RowIcon(symbol: "checkmark", tint: OrbAccents.liveEmerald)
        case .available, .downloading: RowIcon(symbol: "arrow.down", tint: .accentColor)
        case .failed: RowIcon(symbol: "exclamationmark", tint: OrbAccents.transientAmber)
        }
    }

    private var title: String {
        switch updater.state {
        case .idle: return "OrbDock \(updater.currentVersion)"
        case .checking: return "正在检查更新…"
        case .upToDate: return "已经是最新版本"
        case .available(let release): return "OrbDock \(release.version) 可以更新了"
        case .downloading(let release, _): return "正在下载 OrbDock \(release.version)"
        case .installing(let release): return "正在安装 OrbDock \(release.version)"
        case .failed(_, let release): return release == nil ? "没有检查成功" : "更新没有完成"
        }
    }

    private var detail: String? {
        switch updater.state {
        case .idle: return "当前版本"
        case .checking: return "看看有没有新版本"
        case .upToDate: return "OrbDock \(updater.currentVersion)"
        case .available: return "你正在使用 \(updater.currentVersion)"
        case .downloading(let release, let progress): return release.downloadProgress(progress)
        case .installing: return "完成后会自动重新打开"
        case .failed(let message, _): return message
        }
    }

    @ViewBuilder
    private var action: some View {
        switch updater.state {
        case .idle:
            Button("检查更新") { updater.checkForUpdates(userInitiated: true) }
        case .checking, .installing:
            EmptyView()
        case .upToDate(let latest):
            HStack(spacing: 10) {
                if let latest, !latest.notes.isEmpty {
                    Button("更新内容") { updater.isShowingRelease = true }
                }
                Button("再次检查") { updater.checkForUpdates(userInitiated: true) }
            }
        case .available:
            Button("查看并更新…") { updater.isShowingRelease = true }
                .buttonStyle(.borderedProminent)
        case .downloading:
            Button("取消", action: updater.cancelDownload)
        case .failed(_, let release):
            Button("重试") {
                if release == nil {
                    updater.checkForUpdates(userInitiated: true)
                } else {
                    updater.startDownloadAndInstall()
                }
            }
        }
    }
}

private extension AppRelease {
    func downloadProgress(_ progress: Double) -> String {
        guard size > 0 else { return "\(Int(progress * 100))%" }
        let done = Int64(Double(size) * progress)
        return "\(done.formatted(.byteCount(style: .file)))，共 \(Int64(size).formatted(.byteCount(style: .file)))"
    }
}

// MARK: - Release Sheet

/// A version and all that is new in it, with everything needed to get it.
struct ReleaseSheet: View {
    @ObservedObject var updater: UpdateManager
    @Environment(\.dismiss) private var dismiss
    /// Kept while the sheet closes, when `updater` may already have moved on.
    @State private var release: AppRelease?

    static let size = CGSize(width: 500, height: 580)

    var body: some View {
        VStack(spacing: 0) {
            if let release = updater.state.release ?? release {
                header(release)
                Divider()
                ScrollView {
                    ReleaseNotesView(notes: ReleaseNotes(markdown: release.notes))
                        .padding(.horizontal, 28)
                        .padding(.vertical, 22)
                }
                Divider()
                footer(release)
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .onAppear { release = updater.state.release }
    }

    private var isCurrent: Bool {
        if case .upToDate = updater.state { return true }
        return false
    }

    private func header(_ release: AppRelease) -> some View {
        HStack(spacing: 14) {
            IconImage(image: NSApp.applicationIconImage ?? NSImage(), size: 60)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("OrbDock \(release.version)")
                    .font(.dock(.title, .bold))
                    .accessibilityAddTraits(.isHeader)
                Text(facts(about: release))
                    .font(.dock(.body))
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 18)
    }

    private func facts(about release: AppRelease) -> String {
        var facts = [isCurrent ? "你正在使用的版本" : "你正在使用 \(updater.currentVersion)"]
        if let date = release.publishedAt {
            facts.append(date.formatted(.dateTime.year().month().day().locale(Locale(identifier: "zh_CN"))) + "发布")
        }
        if !isCurrent, release.size > 0 { facts.append(Int64(release.size).formatted(.byteCount(style: .file))) }
        return facts.joined(separator: " · ")
    }

    private func footer(_ release: AppRelease) -> some View {
        HStack(spacing: 12) {
            switch updater.state {
            case .downloading(_, let progress):
                VStack(alignment: .leading, spacing: 5) {
                    ProgressView(value: progress)
                        .accessibilityLabel("下载进度")
                    Text("正在下载 · \(release.downloadProgress(progress))")
                        .font(.dock(.caption).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Button("取消", action: updater.cancelDownload)
                    .keyboardShortcut(.cancelAction)
            case .installing:
                ProgressView().controlSize(.small)
                Text("正在核对并安装，完成后会自动重新打开…")
                    .foregroundStyle(.secondary)
                Spacer()
            case .failed(let message, _):
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(OrbAccents.transientAmber)
                    .accessibilityHidden(true)
                Text(message)
                    .font(.dock(.caption))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("关闭") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("重试", action: updater.startDownloadAndInstall)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            default:
                Link("在 GitHub 上查看", destination: release.pageURL)
                    .font(.dock(.body))
                Spacer()
                if isCurrent {
                    Button("完成") { dismiss() }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button("以后再说") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                    Button(release.downloadURL == nil ? "前往下载" : "更新并重新打开", action: updater.startDownloadAndInstall)
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .controlSize(.large)
        .padding(.horizontal, 24)
        .frame(height: 64)
        .animation(.easeOut(duration: 0.2), value: updater.state.isBusy)
    }
}

// MARK: - Release Notes

struct ReleaseNotesView: View {
    let notes: ReleaseNotes

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            if notes.isEmpty {
                Text("这个版本没有附上说明。")
                    .foregroundStyle(.secondary)
            }
            ForEach(Array(notes.sections.enumerated()), id: \.offset) { _, section in
                VStack(alignment: .leading, spacing: 11) {
                    if let title = section.title { heading(title, emoji: section.emoji) }
                    ForEach(Array(section.blocks.enumerated()), id: \.offset) { _, block in
                        view(for: block)
                            // Under the heading's words, beside its icon.
                            .padding(.leading, section.emoji == nil ? 0 : RowIcon.size + 11)
                    }
                }
            }
        }
        .font(.dock(.body))
        .lineSpacing(3.5)
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func heading(_ title: String, emoji: String?) -> some View {
        HStack(spacing: 11) {
            if let emoji {
                Text(emoji)
                    .font(.system(size: 15))
                    .frame(width: RowIcon.size, height: RowIcon.size)
                    .background(Color.primary.opacity(0.06), in: .rect(cornerRadius: 8, style: .continuous))
                    .accessibilityHidden(true)
            }
            Text(ReleaseNotes.inline(title))
                .font(.dock(.body, .semibold))
                .accessibilityAddTraits(.isHeader)
        }
    }

    @ViewBuilder
    private func view(for block: ReleaseNotes.Block) -> some View {
        switch block {
        case .paragraph(let text):
            wrapped(text)
        case .item(let text, let marker, let level):
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                if let marker {
                    Text("\(marker).").monospacedDigit().foregroundStyle(.secondary)
                } else {
                    Circle()
                        .fill(.tertiary)
                        .frame(width: 4.5, height: 4.5)
                        .alignmentGuide(.firstTextBaseline) { $0[.bottom] + 2.5 }
                }
                wrapped(text)
            }
            .padding(.leading, CGFloat(level) * 16)
            .accessibilityElement(children: .combine)
        case .remark(let text):
            wrapped(text)
                .font(.dock(.caption))
                .foregroundStyle(.secondary)
        case .code(let text):
            Text(text)
                .font(.system(size: DockTextSize.caption.rawValue, design: .monospaced))
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.05), in: .rect(cornerRadius: 8, style: .continuous))
        }
    }

    private func wrapped(_ text: String) -> some View {
        Text(ReleaseNotes.inline(text))
            .fixedSize(horizontal: false, vertical: true)
    }
}
