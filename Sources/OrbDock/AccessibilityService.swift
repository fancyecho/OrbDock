import AppKit
import ApplicationServices
import Combine

/// A window owned by another app, as reported by the Accessibility API.
struct AppWindowInfo {
    let element: AXUIElement
    let windowID: CGWindowID?
    let title: String
    let isMinimized: Bool
    let isMain: Bool
    /// Global frame with a top-left origin (Quartz coordinates), when the app reports one.
    let frame: CGRect?

    func isSame(as other: AppWindowInfo) -> Bool { CFEqual(element, other.element) }
}

/// Thin, defensive wrapper around the Accessibility API.
///
/// Used for what the public AppKit APIs cannot do for another process: listing and raising a
/// specific window, restoring minimized windows, and opening a menu-bar app's status menu.
/// Every call is bounded by a messaging timeout so a hung app can never stall the Dock.
final class AccessibilityService: ObservableObject {
    static let shared = AccessibilityService()

    @Published private(set) var isTrusted: Bool = AXIsProcessTrusted()

    static let messagingTimeout: Float = 0.3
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

    /// Explicit request (a button): registers OrbDock in the permission list and opens the
    /// System Settings page directly. The system's own prompt appears only once per app, so it
    /// cannot be relied on for a second attempt.
    func requestTrust() {
        promptOnce()
        PrivacySettingsPane.accessibility.open()
    }

    /// Implicit request (e.g. clicking a tray item): the gentle system prompt, at most once a launch.
    func requestTrustIfNeeded() {
        guard !refreshTrust(), !hasPromptedThisSession else { return }
        promptOnce()
    }

    private func promptOnce() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
        hasPromptedThisSession = true
    }

    // MARK: - Windows

    /// Standard windows of an app on the current Space, plus its minimized windows.
    func windows(of pid: pid_t) -> [AppWindowInfo] {
        guard refreshTrust() else { return [] }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, Self.messagingTimeout)
        guard let elements = AXAttribute.elements(app, kAXWindowsAttribute) else { return [] }

        return elements.compactMap { window in
            let subrole: String? = AXAttribute.value(window, kAXSubroleAttribute)
            let allowed = [kAXStandardWindowSubrole, kAXDialogSubrole]
            if let subrole, !allowed.contains(subrole) { return nil }
            return AppWindowInfo(
                element: window,
                windowID: AXAttribute.windowID(of: window),
                title: AXAttribute.value(window, kAXTitleAttribute) ?? "",
                isMinimized: AXAttribute.value(window, kAXMinimizedAttribute) ?? false,
                isMain: AXAttribute.value(window, kAXMainAttribute) ?? false,
                frame: AXAttribute.frame(of: window)
            )
        }
    }

    /// Brings one specific window to the front, restoring it first if it is minimized.
    func focus(_ window: AppWindowInfo, pid: pid_t) {
        guard refreshTrust() else { return }
        if window.isMinimized {
            AXUIElementSetAttributeValue(window.element, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        }
        activate(pid: pid)
        AXUIElementSetAttributeValue(window.element, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementPerformAction(window.element, kAXRaiseAction as CFString)
    }

    /// Makes an app frontmost without relying on cooperative activation.
    @discardableResult
    func activate(pid: pid_t) -> Bool {
        guard refreshTrust() else { return false }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, Self.messagingTimeout)
        return AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue) == .success
    }

    func setMinimized(_ window: AppWindowInfo, _ minimized: Bool) {
        guard refreshTrust() else { return }
        AXUIElementSetAttributeValue(
            window.element,
            kAXMinimizedAttribute as CFString,
            minimized ? kCFBooleanTrue : kCFBooleanFalse
        )
    }

    /// Presses the window's close button (the app may still ask to save).
    @discardableResult
    func close(_ window: AppWindowInfo) -> Bool {
        guard refreshTrust(),
              let button = AXAttribute.element(window.element, kAXCloseButtonAttribute) else { return false }
        return AXUIElementPerformAction(button, kAXPressAction as CFString) == .success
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
        guard let extras = AXAttribute.element(app, "AXExtrasMenuBar") else { return [] }
        return AXAttribute.elements(extras, kAXChildrenAttribute) ?? []
    }
}

// MARK: - System Settings

/// Deep links into Privacy & Security. On macOS 27 the Accessibility page is titled
/// "系统与 App 保护覆盖"; the legacy anchors still land on the right pages.
enum PrivacySettingsPane: String {
    case accessibility = "Privacy_Accessibility"
    case screenRecording = "Privacy_ScreenCapture"
    case automation = "Privacy_Automation"

    func open() {
        let candidates = [
            "x-apple.systempreferences:com.apple.preference.security?\(rawValue)",
            "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?\(rawValue)"
        ]
        for candidate in candidates {
            if let url = URL(string: candidate), NSWorkspace.shared.open(url) {
                return
            }
        }
    }
}

// MARK: - Attribute Helpers

enum AXAttribute {
    static func value<T>(_ element: AXUIElement, _ attribute: String) -> T? {
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &raw) == .success else { return nil }
        return raw as? T
    }

    static func element(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &raw) == .success,
              let raw, CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        return unsafeBitCast(raw, to: AXUIElement.self)
    }

    static func elements(_ element: AXUIElement, _ attribute: String) -> [AXUIElement]? {
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &raw) == .success,
              let array = raw as? [AnyObject] else { return nil }
        return array.compactMap { item in
            guard CFGetTypeID(item) == AXUIElementGetTypeID() else { return nil }
            return unsafeBitCast(item, to: AXUIElement.self)
        }
    }

    static func frame(of element: AXUIElement) -> CGRect? {
        guard let positionValue = axValue(element, kAXPositionAttribute),
              let sizeValue = axValue(element, kAXSizeAttribute) else { return nil }
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(positionValue, .cgPoint, &origin),
              AXValueGetValue(sizeValue, .cgSize, &size) else { return nil }
        return CGRect(origin: origin, size: size)
    }

    private static func axValue(_ element: AXUIElement, _ attribute: String) -> AXValue? {
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &raw) == .success,
              let raw, CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        return unsafeBitCast(raw, to: AXValue.self)
    }

    /// `_AXUIElementGetWindow` maps an AX window to its CGWindowID. It is private but long-stable
    /// API used across the window-management ecosystem; it is resolved at runtime so a missing
    /// symbol only disables ID matching (frame matching is the fallback).
    private typealias GetWindowFunction = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
    private static let getWindowFunction: GetWindowFunction? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_AXUIElementGetWindow") else { return nil }
        return unsafeBitCast(symbol, to: GetWindowFunction.self)
    }()

    static func windowID(of element: AXUIElement) -> CGWindowID? {
        guard let getWindowFunction else { return nil }
        var windowID: CGWindowID = 0
        guard getWindowFunction(element, &windowID) == .success, windowID != 0 else { return nil }
        return windowID
    }
}
