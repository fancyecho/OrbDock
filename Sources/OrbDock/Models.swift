import AppKit
import Carbon
import Combine
import Foundation

struct DockItem: Identifiable, Equatable {
    let id: String
    let bundleID: String?
    let name: String
    let appURL: URL
    let isPinned: Bool
    let isRunning: Bool
    let isActive: Bool
    let isHidden: Bool
    let isBackgroundOnly: Bool
    let pid: pid_t?
    let icon: NSImage

    static func == (lhs: DockItem, rhs: DockItem) -> Bool {
        lhs.id == rhs.id &&
        lhs.name == rhs.name &&
        lhs.isPinned == rhs.isPinned &&
        lhs.isRunning == rhs.isRunning &&
        lhs.isActive == rhs.isActive &&
        lhs.isHidden == rhs.isHidden &&
        lhs.isBackgroundOnly == rhs.isBackgroundOnly &&
        lhs.pid == rhs.pid
    }
}

// MARK: - Dock Placement & Behaviour

enum DockEdge: String, CaseIterable, Identifiable {
    case bottom
    case left
    case right

    var id: String { rawValue }

    var isVertical: Bool { self != .bottom }

    var displayName: String {
        switch self {
        case .bottom: return "底部"
        case .left: return "左侧"
        case .right: return "右侧"
        }
    }
}

enum VisibilityPolicy: String, CaseIterable, Identifiable {
    /// Hidden until the pointer pushes against the edge; hides once the user clearly moves on.
    case autoHide
    /// Stays visible while no window of the frontmost app overlaps it; otherwise behaves like auto-hide.
    case smartHide
    case alwaysShow

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .autoHide: return "自动隐藏"
        case .smartHide: return "智能隐藏"
        case .alwaysShow: return "始终显示"
        }
    }

    var detail: String {
        switch self {
        case .autoHide:
            return "平时藏起来，推一下屏幕边缘就出现；鼠标离开后停留片刻再收起，在别处点击时立即收起。"
        case .smartHide:
            return "平时一直在；当前窗口挨到 Dock 时它自动让开，推一下屏幕边缘可以随时唤出。"
        case .alwaysShow:
            return "一直停在屏幕边缘，不会收起。"
        }
    }
}

enum RevealSensitivity: String, CaseIterable, Identifiable {
    case touch
    case push
    case firmPush

    var id: String { rawValue }

    var shortName: String {
        switch self {
        case .touch: return "碰一下"
        case .push: return "轻推"
        case .firmPush: return "用力推"
        }
    }

    var detail: String {
        switch self {
        case .touch: return "鼠标碰到屏幕边缘就出现"
        case .push: return "鼠标到边缘后再轻推一下，不容易误触"
        case .firmPush: return "要明显推过去才出现，几乎不会误触"
        }
    }

    /// Accumulated pointer travel (pt) into the screen edge required to reveal the Dock.
    var pushDistance: CGFloat {
        switch self {
        case .touch: return 0
        case .push: return 16
        case .firmPush: return 44
        }
    }
}

enum LingerDuration: String, CaseIterable, Identifiable {
    case short
    case medium
    case long

    var id: String { rawValue }

    var seconds: TimeInterval {
        switch self {
        case .short: return 0.35
        case .medium: return 0.8
        case .long: return 1.6
        }
    }

    var shortName: String {
        switch self {
        case .short: return "短"
        case .medium: return "适中"
        case .long: return "长"
        }
    }

    var detail: String { "鼠标离开 \(seconds.formatted(.number.precision(.fractionLength(0...2)))) 秒后收起" }
}

/// How a folder stack's tile looks: its newest files fanned out, or the folder's own icon.
enum FolderDisplayMode: String, CaseIterable, Identifiable {
    case stack
    case folder

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .stack: return "堆叠"
        case .folder: return "文件夹"
        }
    }
}

enum FolderSortMode: String, CaseIterable, Identifiable {
    case dateAdded
    case dateModified
    case name

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .dateAdded: return "添加日期"
        case .dateModified: return "修改日期"
        case .name: return "名称"
        }
    }
}

enum AppearanceTheme: String, CaseIterable, Identifiable {
    case systemGlass = "systemGlass"
    case clearGlass = "clearGlass"
    case darkGlass = "darkGlass"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .systemGlass: return "标准"
        case .clearGlass: return "晶莹通透"
        case .darkGlass: return "深邃暗色"
        }
    }
}

/// What the band under the icons does: nothing, a still mirror, or a lake with ripples.
enum ReflectionStyle: String, CaseIterable, Identifiable {
    case off = "off"
    case mirror = "mirror"
    case lake = "lake"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .off: return "无"
        case .mirror: return "镜面"
        case .lake: return "湖面"
        }
    }
}

enum HapticIntensity: String, CaseIterable, Identifiable {
    case off = "off"
    case subtle = "subtle"
    case balanced = "balanced"
    case crisp = "crisp"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .off: return "关闭"
        case .subtle: return "轻柔"
        case .balanced: return "适中"
        case .crisp: return "清脆"
        }
    }

    var descriptionText: String {
        switch self {
        case .off: return "没有任何震动。"
        case .subtle: return "只在打开应用、拖动图标时轻轻一下。"
        case .balanced: return "滑过图标时也有细微的触感。"
        case .crisp: return "滑过、出现、拖动和打开都有清晰的触感。"
        }
    }
}

enum HotkeyOption: String, CaseIterable, Identifiable {
    case optionGrave = "optionGrave"
    case optionSpace = "optionSpace"
    case controlGrave = "controlGrave"
    case optionD = "optionD"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .optionGrave: return "⌥ Option + `"
        case .optionSpace: return "⌥ Option + Space"
        case .controlGrave: return "⌃ Control + `"
        case .optionD: return "⌥ Option + D"
        }
    }

    var keyCaps: [String] {
        switch self {
        case .optionGrave: return ["⌥", "`"]
        case .optionSpace: return ["⌥", "空格"]
        case .controlGrave: return ["⌃", "`"]
        case .optionD: return ["⌥", "D"]
        }
    }

    var keyCode: UInt32 {
        switch self {
        case .optionSpace: return UInt32(kVK_Space)
        case .optionGrave: return UInt32(kVK_ANSI_Grave)
        case .controlGrave: return UInt32(kVK_ANSI_Grave)
        case .optionD: return UInt32(kVK_ANSI_D)
        }
    }

    var modifiers: UInt32 {
        switch self {
        case .optionSpace, .optionGrave, .optionD:
            return UInt32(optionKey)
        case .controlGrave:
            return UInt32(controlKey)
        }
    }
}

// MARK: - Persisted Settings

final class OrbDockSettings: ObservableObject {
    static let shared = OrbDockSettings()

    private enum Key {
        static let dockEdge = "orbdock.dock.edge"
        static let legacySnapEdge = "orbdock.snapEdge"
        static let visibilityPolicy = "orbdock.dock.visibilityPolicy"
        static let revealSensitivity = "orbdock.dock.revealSensitivity"
        static let lingerDuration = "orbdock.dock.lingerDuration"
        static let showEdgeHint = "orbdock.dock.showEdgeHint"
        static let iconSize = "orbdock.dock.iconSize"
        static let magnifyOnHover = "orbdock.dock.magnifyOnHover"
        static let magnification = "orbdock.dock.magnification"
        static let appearanceTheme = "orbdock.appearanceTheme.v2"
        static let hapticIntensity = "orbdock.hapticIntensity"
        static let hotkeyOption = "orbdock.hotkeyOption"
        static let showRunningApps = "orbdock.dock.showRunningApps"
        static let showTray = "orbdock.dock.showTray"
        static let legacyShowDownloads = "orbdock.dock.showDownloads"
        static let folderStacks = "orbdock.dock.folderStacks"
        static let folderSortModes = "orbdock.dock.folderSortModes"
        static let folderDisplayModes = "orbdock.dock.folderDisplayModes"
        static let trayHintShows = "orbdock.dock.trayHintShows"
        static let showTrash = "orbdock.dock.showTrash"
        static let hideOnTyping = "orbdock.dock.hideOnTyping"
        static let showWindowPreviews = "orbdock.dock.showWindowPreviews"
        static let showBadges = "orbdock.dock.showBadges"
        static let showAttention = "orbdock.dock.showAttention"
        static let reflectionStyle = "orbdock.appearance.reflectionStyle"
        static let hiddenTrayIDs = "orbdock.dock.hiddenTrayIDs"
        static let restoreSystemDockOnQuit = "orbdock.restoreSystemDockOnQuit"
        static let hasCompletedOnboarding = "orbdock.dock.onboarded.v1"
    }

    static let iconSizeRange: ClosedRange<Double> = 36...72
    static let magnificationRange: ClosedRange<Double> = 0.1...1.0

    private let defaults: UserDefaults

    @Published var dockEdge: DockEdge {
        didSet { defaults.set(dockEdge.rawValue, forKey: Key.dockEdge) }
    }

    @Published var visibilityPolicy: VisibilityPolicy {
        didSet { defaults.set(visibilityPolicy.rawValue, forKey: Key.visibilityPolicy) }
    }

    @Published var revealSensitivity: RevealSensitivity {
        didSet { defaults.set(revealSensitivity.rawValue, forKey: Key.revealSensitivity) }
    }

    @Published var lingerDuration: LingerDuration {
        didSet { defaults.set(lingerDuration.rawValue, forKey: Key.lingerDuration) }
    }

    @Published var showEdgeHint: Bool {
        didSet { defaults.set(showEdgeHint, forKey: Key.showEdgeHint) }
    }

    @Published var iconSize: Double {
        didSet { defaults.set(iconSize, forKey: Key.iconSize) }
    }

    @Published var magnifyOnHover: Bool {
        didSet { defaults.set(magnifyOnHover, forKey: Key.magnifyOnHover) }
    }

    /// Extra scale of the icon under the pointer: 0.22 → 1.22×, up to 2× like the native Dock.
    @Published var magnification: Double {
        didSet { defaults.set(magnification, forKey: Key.magnification) }
    }

    /// The magnification actually applied (none when hover magnification is off).
    var effectiveMagnification: CGFloat {
        magnifyOnHover ? CGFloat(magnification) : 0
    }

    @Published var reflectionStyle: ReflectionStyle {
        didSet { defaults.set(reflectionStyle.rawValue, forKey: Key.reflectionStyle) }
    }

    @Published var appearanceTheme: AppearanceTheme {
        didSet { defaults.set(appearanceTheme.rawValue, forKey: Key.appearanceTheme) }
    }

    @Published var hapticIntensity: HapticIntensity {
        didSet { defaults.set(hapticIntensity.rawValue, forKey: Key.hapticIntensity) }
    }

    @Published var hotkeyOption: HotkeyOption {
        didSet { defaults.set(hotkeyOption.rawValue, forKey: Key.hotkeyOption) }
    }

    @Published var showRunningApps: Bool {
        didSet { defaults.set(showRunningApps, forKey: Key.showRunningApps) }
    }

    @Published var showTray: Bool {
        didSet { defaults.set(showTray, forKey: Key.showTray) }
    }

    /// Folder stacks shown beside the Trash, in order (absolute paths). Defaults to Downloads.
    @Published var folderStacks: [String] {
        didSet { defaults.set(folderStacks, forKey: Key.folderStacks) }
    }

    @Published var folderSortModes: [String: String] {
        didSet { defaults.set(folderSortModes, forKey: Key.folderSortModes) }
    }

    func sortMode(forFolder path: String) -> FolderSortMode {
        FolderSortMode(rawValue: folderSortModes[path] ?? "") ?? .dateAdded
    }

    @Published var folderDisplayModes: [String: String] {
        didSet { defaults.set(folderDisplayModes, forKey: Key.folderDisplayModes) }
    }

    func displayMode(forFolder path: String) -> FolderDisplayMode {
        FolderDisplayMode(rawValue: folderDisplayModes[path] ?? "") ?? .stack
    }

    /// Moves a stack to a position among the `visible` ones, leaving the rest (folders on a disk
    /// that is not mounted right now) where they are.
    func moveFolderStack(_ path: String, toVisibleIndex index: Int, among visible: [String]) {
        let moved = Self.reordered(folderStacks, moving: path, toVisibleIndex: index, among: visible)
        if moved != folderStacks { folderStacks = moved }
    }

    static func reordered(_ stacks: [String], moving path: String, toVisibleIndex index: Int, among visible: [String]) -> [String] {
        guard visible.contains(path) else { return stacks }
        var order = visible.filter { $0 != path }
        order.insert(path, at: min(max(index, 0), order.count))
        var next = order.makeIterator()
        return stacks.map { visible.contains($0) ? next.next() ?? $0 : $0 }
    }

    /// Stops tracking a folder that is no longer stacked.
    func removeFolderStack(_ path: String) {
        folderStacks.removeAll { $0 == path }
        folderSortModes[path] = nil
        folderDisplayModes[path] = nil
    }

    /// How many times the tray panel has shown its usage hint (it retires after a few).
    var trayHintShows: Int {
        get { defaults.integer(forKey: Key.trayHintShows) }
        set { defaults.set(newValue, forKey: Key.trayHintShows) }
    }

    static var defaultDownloadsPath: String? {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first?.path
    }

    @Published var showTrash: Bool {
        didSet { defaults.set(showTrash, forKey: Key.showTrash) }
    }

    @Published var hideOnTyping: Bool {
        didSet { defaults.set(hideOnTyping, forKey: Key.hideOnTyping) }
    }

    @Published var showWindowPreviews: Bool {
        didSet { defaults.set(showWindowPreviews, forKey: Key.showWindowPreviews) }
    }

    @Published var showBadges: Bool {
        didSet { defaults.set(showBadges, forKey: Key.showBadges) }
    }

    /// Bounce apps that ask for attention (a dialog waiting, a call coming in).
    @Published var showAttention: Bool {
        didSet { defaults.set(showAttention, forKey: Key.showAttention) }
    }

    @Published var hiddenTrayIDs: [String] {
        didSet { defaults.set(hiddenTrayIDs, forKey: Key.hiddenTrayIDs) }
    }

    @Published var restoreSystemDockOnQuit: Bool {
        didSet { defaults.set(restoreSystemDockOnQuit, forKey: Key.restoreSystemDockOnQuit) }
    }

    var hasCompletedOnboarding: Bool {
        get { defaults.bool(forKey: Key.hasCompletedOnboarding) }
        set { defaults.set(newValue, forKey: Key.hasCompletedOnboarding) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults

        func stored<T: RawRepresentable>(_ key: String, default fallback: T) -> T where T.RawValue == String {
            T(rawValue: defaults.string(forKey: key) ?? "") ?? fallback
        }
        func storedBool(_ key: String, default fallback: Bool) -> Bool {
            defaults.object(forKey: key) as? Bool ?? fallback
        }

        if let edge = DockEdge(rawValue: defaults.string(forKey: Key.dockEdge) ?? "") {
            self.dockEdge = edge
        } else {
            // Migrate the 1.0 magnetic edge (left / right / bottom / none) to the new single-form Dock.
            self.dockEdge = DockEdge(rawValue: defaults.string(forKey: Key.legacySnapEdge) ?? "") ?? .bottom
        }
        self.visibilityPolicy = stored(Key.visibilityPolicy, default: VisibilityPolicy.autoHide)
        self.revealSensitivity = stored(Key.revealSensitivity, default: RevealSensitivity.push)
        self.lingerDuration = stored(Key.lingerDuration, default: LingerDuration.medium)
        self.showEdgeHint = storedBool(Key.showEdgeHint, default: true)
        let storedIcon = defaults.object(forKey: Key.iconSize) as? Double ?? 50
        self.iconSize = min(max(storedIcon, Self.iconSizeRange.lowerBound), Self.iconSizeRange.upperBound)
        self.magnifyOnHover = storedBool(Key.magnifyOnHover, default: true)
        let storedMagnification = defaults.object(forKey: Key.magnification) as? Double ?? 0.22
        self.magnification = min(max(storedMagnification, Self.magnificationRange.lowerBound), Self.magnificationRange.upperBound)
        self.appearanceTheme = stored(Key.appearanceTheme, default: AppearanceTheme.systemGlass)
        self.reflectionStyle = stored(Key.reflectionStyle, default: ReflectionStyle.lake)
        self.hapticIntensity = stored(Key.hapticIntensity, default: HapticIntensity.subtle)
        self.hotkeyOption = stored(Key.hotkeyOption, default: HotkeyOption.controlGrave)
        self.showRunningApps = storedBool(Key.showRunningApps, default: true)
        self.showTray = storedBool(Key.showTray, default: true)
        if let folders = defaults.stringArray(forKey: Key.folderStacks) {
            self.folderStacks = folders
        } else {
            // Migrate the 1.1 Downloads toggle: Downloads stays the default stack.
            let showDownloads = storedBool(Key.legacyShowDownloads, default: true)
            self.folderStacks = showDownloads ? [Self.defaultDownloadsPath].compactMap { $0 } : []
        }
        self.folderSortModes = defaults.dictionary(forKey: Key.folderSortModes) as? [String: String] ?? [:]
        self.folderDisplayModes = defaults.dictionary(forKey: Key.folderDisplayModes) as? [String: String] ?? [:]
        self.showTrash = storedBool(Key.showTrash, default: true)
        self.hideOnTyping = storedBool(Key.hideOnTyping, default: true)
        self.showWindowPreviews = storedBool(Key.showWindowPreviews, default: true)
        self.showBadges = storedBool(Key.showBadges, default: true)
        self.showAttention = storedBool(Key.showAttention, default: true)
        self.hiddenTrayIDs = defaults.stringArray(forKey: Key.hiddenTrayIDs) ?? []
        self.restoreSystemDockOnQuit = storedBool(Key.restoreSystemDockOnQuit, default: true)
    }
}
