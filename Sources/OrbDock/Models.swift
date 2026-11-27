import AppKit
import Carbon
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

enum LayoutMode: String, CaseIterable, Identifiable {
    case autoAdaptive = "autoAdaptive"
    case radial = "radial"
    case compactPill = "compactPill"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .autoAdaptive: return "智能自适应（贴边胶囊 / 悬浮与呼出镂空环）"
        case .radial: return "始终镂空环形盘 (Radial)"
        case .compactPill: return "始终紧凑胶囊条 (Compact Pill)"
        }
    }

    var shortName: String {
        switch self {
        case .autoAdaptive: return "智能自适应"
        case .radial: return "始终环形"
        case .compactPill: return "始终胶囊"
        }
    }
}

enum ResolvedLayout {
    case radial
    case compactPill
}

enum AppearanceTheme: String, CaseIterable, Identifiable {
    case systemGlass = "systemGlass"
    case clearGlass = "clearGlass"
    case darkGlass = "darkGlass"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .systemGlass: return "标准液态玻璃"
        case .clearGlass: return "晶莹通透"
        case .darkGlass: return "深邃暗色"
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
        case .off: return "完全关闭触控板震动反馈"
        case .subtle: return "仅在贴边磁吸与点击打开时给予极轻反馈（悬停不连续震动，推荐）"
        case .balanced: return "悬停切换图标时附带节流轻震，手感细腻不吵手"
        case .crisp: return "悬停、磁吸与确认均给予较清晰的触感反馈"
        }
    }
}

enum TriggerMode: String, CaseIterable, Identifiable {
    case hoverAndClick = "hoverAndClick"
    case clickOnly = "clickOnly"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .hoverAndClick: return "悬停或点击展开"
        case .clickOnly: return "仅点击展开"
        }
    }
}

enum RestingMode: String, CaseIterable, Identifiable {
    case autoMagnetic = "autoMagnetic"
    case floatingOrbOnly = "floatingOrbOnly"
    case hotkeyOnly = "hotkeyOnly"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .autoMagnetic: return "自动（靠边磁吸胶囊 / 离边悬浮圆点）"
        case .floatingOrbOnly: return "始终悬浮圆点"
        case .hotkeyOnly: return "平时隐藏（仅快捷键呼出）"
        }
    }
}

enum SnapEdge: String {
    case none
    case left
    case right
    case bottom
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

enum HoverTarget: Equatable {
    case app(DockItem, index: Int)
    case backgroundMonitor
    case preferences
    case dragHandle
}

final class OrbDockSettings: ObservableObject {
    static let shared = OrbDockSettings()

    private let defaults = UserDefaults.standard

    @Published var layoutMode: LayoutMode {
        didSet { defaults.set(layoutMode.rawValue, forKey: "orbdock.layoutMode.v2") }
    }

    @Published var appearanceTheme: AppearanceTheme {
        didSet { defaults.set(appearanceTheme.rawValue, forKey: "orbdock.appearanceTheme.v2") }
    }

    @Published var hapticIntensity: HapticIntensity {
        didSet { defaults.set(hapticIntensity.rawValue, forKey: "orbdock.hapticIntensity") }
    }

    @Published var triggerMode: TriggerMode {
        didSet { defaults.set(triggerMode.rawValue, forKey: "orbdock.triggerMode") }
    }

    @Published var restingMode: RestingMode {
        didSet { defaults.set(restingMode.rawValue, forKey: "orbdock.restingMode") }
    }

    @Published var hoverDelayMs: Int {
        didSet { defaults.set(hoverDelayMs, forKey: "orbdock.hoverDelayMs") }
    }

    @Published var hotkeyOption: HotkeyOption {
        didSet { defaults.set(hotkeyOption.rawValue, forKey: "orbdock.hotkeyOption") }
    }

    @Published var snapEdge: SnapEdge {
        didSet { defaults.set(snapEdge.rawValue, forKey: "orbdock.snapEdge") }
    }

    @Published var savedAnchorX: Double {
        didSet { defaults.set(savedAnchorX, forKey: "orbdock.savedAnchorX") }
    }

    @Published var savedAnchorY: Double {
        didSet { defaults.set(savedAnchorY, forKey: "orbdock.savedAnchorY") }
    }

    @Published var hasSavedAnchor: Bool {
        didSet { defaults.set(hasSavedAnchor, forKey: "orbdock.hasSavedAnchor") }
    }

    @Published var idleOpacity: Double {
        didSet { defaults.set(idleOpacity, forKey: "orbdock.idleOpacity") }
    }

    @Published var maxVisibleTransient: Int {
        didSet { defaults.set(maxVisibleTransient, forKey: "orbdock.maxVisibleTransient") }
    }

    @Published var dimUnlaunchedApps: Bool {
        didSet { defaults.set(dimUnlaunchedApps, forKey: "orbdock.dimUnlaunchedApps") }
    }

    @Published var restoreSystemDockOnQuit: Bool {
        didSet { defaults.set(restoreSystemDockOnQuit, forKey: "orbdock.restoreSystemDockOnQuit") }
    }

    private init() {
        self.layoutMode = LayoutMode(rawValue: defaults.string(forKey: "orbdock.layoutMode.v2") ?? "") ?? .autoAdaptive
        self.appearanceTheme = AppearanceTheme(rawValue: defaults.string(forKey: "orbdock.appearanceTheme.v2") ?? "") ?? .systemGlass
        self.hapticIntensity = HapticIntensity(rawValue: defaults.string(forKey: "orbdock.hapticIntensity") ?? "") ?? .subtle
        self.triggerMode = TriggerMode(rawValue: defaults.string(forKey: "orbdock.triggerMode") ?? "") ?? .hoverAndClick
        self.restingMode = RestingMode(rawValue: defaults.string(forKey: "orbdock.restingMode") ?? "") ?? .autoMagnetic
        let storedDelay = defaults.object(forKey: "orbdock.hoverDelayMs") as? Int ?? 90
        let validDelays = [0, 90, 160, 260]
        self.hoverDelayMs = validDelays.contains(storedDelay) ? storedDelay : 90
        self.hotkeyOption = HotkeyOption(rawValue: defaults.string(forKey: "orbdock.hotkeyOption") ?? "") ?? .controlGrave
        self.snapEdge = SnapEdge(rawValue: defaults.string(forKey: "orbdock.snapEdge") ?? "") ?? .right
        self.savedAnchorX = defaults.double(forKey: "orbdock.savedAnchorX")
        self.savedAnchorY = defaults.double(forKey: "orbdock.savedAnchorY")
        self.hasSavedAnchor = defaults.bool(forKey: "orbdock.hasSavedAnchor")
        self.idleOpacity = defaults.object(forKey: "orbdock.idleOpacity") as? Double ?? 0.86
        let storedTransient = defaults.object(forKey: "orbdock.maxVisibleTransient") as? Int ?? 5
        let validTransientCounts = [3, 5, 8, 50]
        self.maxVisibleTransient = validTransientCounts.contains(storedTransient) ? storedTransient : 5
        self.dimUnlaunchedApps = defaults.object(forKey: "orbdock.dimUnlaunchedApps") as? Bool ?? true
        self.restoreSystemDockOnQuit = defaults.object(forKey: "orbdock.restoreSystemDockOnQuit") as? Bool ?? true
    }
}
