import AppKit

/// What VoiceOver says about a Dock tile beyond its name — everything sighted users read from the
/// running light, the badge and the icon's motion.
enum DockTileDescription {
    static func value(
        for item: DockItem,
        badge: String?,
        isLaunching: Bool,
        isRequestingAttention: Bool
    ) -> String {
        var parts: [String] = []
        if isLaunching {
            parts.append("正在启动")
        } else if !item.isRunning {
            parts.append("未打开")
        } else if item.isActive {
            parts.append("正在使用")
        } else if item.isHidden {
            parts.append("已隐藏")
        } else {
            parts.append("运行中")
        }
        if isRequestingAttention { parts.append("请求注意") }
        if let badge, !badge.isEmpty { parts.append("角标 \(badge)") }
        return parts.joined(separator: "，")
    }
}

/// A tile as assistive technologies see it: a button that can be pressed or asked for its menu.
///
/// The Dock draws in SwiftUI but handles clicks in one AppKit view, so neither side has real
/// buttons to offer; these stand in for them. Everything is read live, since tiles move and change
/// state. Whoever hands these out must keep them: assistive technologies only hold a reference.
final class DockAccessibilityElement: NSAccessibilityElement {
    struct Source {
        var label: () -> String?
        var value: () -> String? = { nil }
        var frame: () -> CGRect
        var press: () -> Void
        var showMenu: (() -> Void)?
    }

    private let source: Source

    init(parent: Any, source: Source) {
        self.source = source
        super.init()
        setAccessibilityParent(parent)
        setAccessibilityRole(.button)
        setAccessibilityEnabled(true)
    }

    override func accessibilityLabel() -> String? { source.label() }
    override func accessibilityValue() -> Any? { source.value() }
    override func accessibilityFrame() -> NSRect { source.frame() }

    override func accessibilityPerformPress() -> Bool {
        source.press()
        return true
    }

    override func accessibilityPerformShowMenu() -> Bool {
        guard let showMenu = source.showMenu else { return false }
        showMenu()
        return true
    }

    override func isAccessibilitySelectorAllowed(_ selector: Selector) -> Bool {
        if selector == #selector(accessibilityPerformShowMenu) { return source.showMenu != nil }
        return super.isAccessibilitySelectorAllowed(selector)
    }
}
