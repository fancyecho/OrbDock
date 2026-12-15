import AppKit
import ApplicationServices
import Combine

/// A window owned by another app, as reported by the Accessibility API.
struct AppWindowInfo {
    let element: AXUIElement
    let title: String
    let isMinimized: Bool
    let isMain: Bool
}

/// Thin, defensive wrapper around the Accessibility API.
///
/// Used for what the public AppKit APIs cannot do for another process: listing and raising a
/// specific window, restoring minimized windows, and opening a menu-bar app's status menu.
/// Every call is bounded by a messaging timeout so a hung app can never stall the Dock.
final class AccessibilityService: ObservableObject {
    static let shared = AccessibilityService()

    @Published private(set) var isTrusted: Bool = AXIsProcessTrusted()

    private static let messagingTimeout: Float = 0.3
    private let pressQueue = DispatchQueue(label: "com.orbdock.ax.press", qos: .userInitiated)
    private var hasPromptedThisSession = false

    private init() {}

    /// Re-reads the trust state (the user may have toggled it in System Settings).
    @discardableResult
    func refreshTrust() -> Bool {
        let trusted = AXIsProcessTrusted()
        if trusted != isTrusted {
            isTrusted = trusted
        }
        return trusted
    }

    /// Shows the system prompt that links to Privacy & Security → Accessibility.
    func requestTrust() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
        hasPromptedThisSession = true
    }

    /// Prompts at most once per launch, for implicit requests (e.g. clicking a tray item).
    func requestTrustIfNeeded() {
        guard !refreshTrust(), !hasPromptedThisSession else { return }
        requestTrust()
    }

    func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Windows

    func windows(of pid: pid_t) -> [AppWindowInfo] {
        guard refreshTrust() else { return [] }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, Self.messagingTimeout)
        guard let elements = Self.elements(app, kAXWindowsAttribute) else { return [] }

        return elements.compactMap { window in
            let subrole: String? = Self.value(window, kAXSubroleAttribute)
            let allowed = [kAXStandardWindowSubrole, kAXDialogSubrole]
            if let subrole, !allowed.contains(subrole) { return nil }
            let title: String = Self.value(window, kAXTitleAttribute) ?? ""
            let minimized: Bool = Self.value(window, kAXMinimizedAttribute) ?? false
            let main: Bool = Self.value(window, kAXMainAttribute) ?? false
            return AppWindowInfo(element: window, title: title, isMinimized: minimized, isMain: main)
        }
    }

    /// Brings one specific window to the front, restoring it first if it is minimized.
    func focus(_ window: AppWindowInfo, pid: pid_t) {
        guard refreshTrust() else { return }
        if window.isMinimized {
            AXUIElementSetAttributeValue(window.element, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, Self.messagingTimeout)
        AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(window.element, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementPerformAction(window.element, kAXRaiseAction as CFString)
    }

    /// Restores every minimized window of the app. Returns how many were restored.
    @discardableResult
    func restoreMinimizedWindows(of pid: pid_t) -> Int {
        let minimized = windows(of: pid).filter(\.isMinimized)
        for window in minimized {
            AXUIElementSetAttributeValue(window.element, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        }
        return minimized.count
    }

    // MARK: - Menu Bar Extras

    func hasMenuBarExtra(pid: pid_t) -> Bool {
        guard isTrusted else { return false }
        return !menuBarExtraItems(of: pid).isEmpty
    }

    /// Opens the app's status-bar menu, as if its menu-bar icon had been clicked.
    /// The press runs off the main thread because AXPress on a menu blocks until the menu closes.
    func pressMenuBarExtra(of pid: pid_t, completion: @escaping (Bool) -> Void) {
        guard refreshTrust() else {
            completion(false)
            return
        }
        pressQueue.async {
            let items = self.menuBarExtraItems(of: pid)
            guard let item = items.first else {
                DispatchQueue.main.async { completion(false) }
                return
            }
            // Report success as soon as the press is dispatched; the call itself may only
            // return once the user dismisses the menu.
            DispatchQueue.main.async { completion(true) }
            AXUIElementSetMessagingTimeout(item, 6)
            AXUIElementPerformAction(item, kAXPressAction as CFString)
        }
    }

    private func menuBarExtraItems(of pid: pid_t) -> [AXUIElement] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, Self.messagingTimeout)
        guard let extras = Self.element(app, "AXExtrasMenuBar") else { return [] }
        return Self.elements(extras, kAXChildrenAttribute) ?? []
    }

    // MARK: - Attribute Helpers

    private static func value<T>(_ element: AXUIElement, _ attribute: String) -> T? {
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &raw) == .success else { return nil }
        return raw as? T
    }

    private static func element(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &raw) == .success,
              let raw, CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        return unsafeBitCast(raw, to: AXUIElement.self)
    }

    private static func elements(_ element: AXUIElement, _ attribute: String) -> [AXUIElement]? {
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &raw) == .success,
              let array = raw as? [AnyObject] else { return nil }
        return array.compactMap { item in
            guard CFGetTypeID(item) == AXUIElementGetTypeID() else { return nil }
            return unsafeBitCast(item, to: AXUIElement.self)
        }
    }
}
