import AppKit
import Combine
import Foundation
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var dockController: DockController!
    private var preferencesWindow: NSWindow?
    private let preferencesNavigation = PreferencesNavigation()
    private var cancellables = Set<AnyCancellable>()
    private var trustPollTimer: Timer?
    /// The app that was frontmost before Preferences opened; it gets focus back on close.
    private var appBeforePreferences: NSRunningApplication?
    private let settings = OrbDockSettings.shared
    private let appManager = AppManager.shared
    private let systemDock = SystemDockManager.shared
    private let accessibility = AccessibilityService.shared

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        dockController = DockController()
        dockController.onOpenPreferences = { [weak self] tab in
            self?.openPreferencesWindow(tab: tab)
        }
        dockController.onClosePreferences = { [weak self] in
            self?.preferencesWindow?.close()
        }
        NSApp.mainMenu = makeMainMenu()

        setupMenuBar()
        setupHotKey()
        systemDock.reconcileOnLaunch()
        UpdateManager.shared.checkOnLaunchIfNeeded()
        watchAccessibilityTrust()

        settings.$hotkeyOption
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.setupHotKey()
            }
            .store(in: &cancellables)

        if !settings.hasCompletedOnboarding {
            settings.hasCompletedOnboarding = true
            openPreferencesWindow(tab: .system)
        }
    }

    /// Opening OrbDock again (from Finder, Launchpad or Spotlight) while it runs shows its
    /// settings, as with any app that has no window of its own.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openPreferencesWindow()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        guard !UpdateManager.shared.isTerminatingForUpdate, !AppRelauncher.isRelaunching else { return }
        if settings.restoreSystemDockOnQuit {
            systemDock.restoreSynchronouslyIfNeeded()
        }
    }

    private func setupHotKey() {
        HotKeyManager.shared.register(option: settings.hotkeyOption) { [weak self] in
            self?.dockController.toggleSummon()
        }
    }

    /// Accessibility trust is granted in System Settings while OrbDock keeps running; poll
    /// lightly until it is granted so features light up without a relaunch.
    private func watchAccessibilityTrust() {
        guard !accessibility.refreshTrust() else { return }
        let timer = Timer(timeInterval: 2.0, repeats: true) { [weak self] timer in
            guard let self else {
                timer.invalidate()
                return
            }
            if self.accessibility.refreshTrust() {
                timer.invalidate()
                self.trustPollTimer = nil
            }
        }
        timer.tolerance = 0.5
        RunLoop.main.add(timer, forMode: .common)
        trustPollTimer = timer
    }

    // MARK: - Menu Bar

    private func setupMenuBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.image = makeCustomMenuBarIcon()
            button.toolTip = "OrbDock"
        }

        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
    }

    /// Custom Retina vector template icon matching the Orbit app icon: open ring + orb at 1:30.
    private func makeCustomMenuBarIcon() -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: false) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.setAllowsAntialiasing(true)
            ctx.setShouldAntialias(true)

            let center = CGPoint(x: rect.midX, y: rect.midY)
            let ringRadius: CGFloat = 5.8
            let orbAngle: CGFloat = .pi * 0.25
            let gapHalfAngle: CGFloat = 0.72

            ctx.setStrokeColor(NSColor.black.cgColor)
            ctx.setLineWidth(2.15)
            ctx.setLineCap(.round)
            ctx.addArc(
                center: center,
                radius: ringRadius,
                startAngle: orbAngle + gapHalfAngle,
                endAngle: orbAngle - gapHalfAngle + .pi * 2,
                clockwise: false
            )
            ctx.strokePath()

            ctx.setFillColor(NSColor.black.cgColor)
            let orbX = center.x + cos(orbAngle) * ringRadius
            let orbY = center.y + sin(orbAngle) * ringRadius
            let orbR: CGFloat = 2.15
            ctx.fillEllipse(in: CGRect(x: orbX - orbR, y: orbY - orbR, width: orbR * 2, height: orbR * 2))
            return true
        }
        image.isTemplate = true
        return image
    }

    func openPreferencesWindow(tab: PreferencesTab? = nil) {
        if let tab {
            preferencesNavigation.selectedTab = tab
        }
        showSelfWhilePreferencesAreOpen()
        if let window = preferencesWindow {
            bringToFront(window)
            return
        }

        let hosting = NSHostingController(rootView: PreferencesView(navigation: preferencesNavigation))
        let window = NSWindow(contentViewController: hosting)
        window.title = "OrbDock"
        window.styleMask = [.titled, .closable, .fullSizeContentView]
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.center()

        preferencesWindow = window
        NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            self?.preferencesDidClose()
        }
        bringToFront(window)
    }

    /// While Preferences is open OrbDock behaves like a normal app: it shows in the Dock and in
    /// ⌘Tab, with a menu bar. Afterwards it goes back to being a background utility.
    private func showSelfWhilePreferencesAreOpen() {
        guard NSApp.activationPolicy() != .regular else { return }
        let frontmost = NSWorkspace.shared.frontmostApplication
        if frontmost?.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            appBeforePreferences = frontmost
        }
        NSApp.setActivationPolicy(.regular)
        appManager.setShowsSelf(true)
    }

    private func preferencesDidClose() {
        appManager.setShowsSelf(false)
        NSApp.setActivationPolicy(.accessory)
        if let previous = appBeforePreferences, !previous.isTerminated {
            NSApp.yieldActivation(to: previous)
            previous.activate()
        }
        appBeforePreferences = nil
    }

    /// Only visible while Preferences is open. There is deliberately no ⌘Q: quitting OrbDock
    /// takes the Dock away, so it should never happen by reflex while closing a settings window.
    private func makeMainMenu() -> NSMenu {
        let main = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu(title: "OrbDock")
        appMenu.addItem(ClosureMenuItem(title: "关于 OrbDock") { [weak self] in
            self?.openPreferencesWindow(tab: .about)
        })
        appMenu.addItem(.separator())
        let preferences = ClosureMenuItem(title: "偏好设置…") { [weak self] in
            self?.openPreferencesWindow()
        }
        preferences.keyEquivalent = ","
        preferences.keyEquivalentModifierMask = [.command]
        appMenu.addItem(preferences)
        appMenu.addItem(.separator())
        let hide = NSMenuItem(title: "隐藏 OrbDock", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(hide)
        appMenu.addItem(.separator())
        appMenu.addItem(ClosureMenuItem(title: "重新启动 OrbDock") { AppRelauncher.relaunch() })
        appMenu.addItem(ClosureMenuItem(title: "退出 OrbDock") { NSApp.terminate(nil) })
        appItem.submenu = appMenu
        main.addItem(appItem)

        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: "窗口")
        windowMenu.addItem(NSMenuItem(title: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m"))
        windowMenu.addItem(NSMenuItem(title: "关闭", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
        windowItem.submenu = windowMenu
        main.addItem(windowItem)
        NSApp.windowsMenu = windowMenu
        return main
    }

    /// macOS 14+ may decline activation for an accessory app that was launched in the
    /// background, so also order the window front explicitly.
    private func bringToFront(_ window: NSWindow) {
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        systemDock.syncStateFromSystem()
        accessibility.refreshTrust()
        menu.removeAllItems()

        let header = NSMenuItem(title: "OrbDock \(UpdateManager.shared.currentVersion)", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)

        menu.addItem(ClosureMenuItem(title: "显示 / 收起 Dock（\(settings.hotkeyOption.displayName)）") { [weak self] in
            self?.dockController.toggleSummon()
        })
        menu.addItem(.separator())

        let position = NSMenuItem(title: "位置：\(settings.dockEdge.displayName)", action: nil, keyEquivalent: "")
        let positionMenu = NSMenu()
        for edge in DockEdge.allCases {
            let entry = ClosureMenuItem(title: edge.displayName) { [weak self] in
                self?.settings.dockEdge = edge
            }
            entry.state = settings.dockEdge == edge ? .on : .off
            positionMenu.addItem(entry)
        }
        position.submenu = positionMenu
        menu.addItem(position)

        let visibility = NSMenuItem(title: "显示方式：\(settings.visibilityPolicy.displayName)", action: nil, keyEquivalent: "")
        let visibilityMenu = NSMenu()
        for policy in VisibilityPolicy.allCases {
            let entry = ClosureMenuItem(title: policy.displayName) { [weak self] in
                self?.settings.visibilityPolicy = policy
            }
            entry.state = settings.visibilityPolicy == policy ? .on : .off
            visibilityMenu.addItem(entry)
        }
        visibility.submenu = visibilityMenu
        menu.addItem(visibility)

        let hideDockItem = ClosureMenuItem(title: "隐藏原生 macOS Dock") { [weak self] in
            guard let self else { return }
            self.systemDock.setSystemDockHidden(!self.systemDock.isSystemDockHidden)
        }
        hideDockItem.state = systemDock.isSystemDockHidden ? .on : .off
        menu.addItem(hideDockItem)

        menu.addItem(.separator())

        menu.addItem(ClosureMenuItem(title: "添加应用到 Dock…") { [weak self] in
            self?.appManager.promptAndPinApp()
        })

        menu.addItem(ClosureMenuItem(title: "偏好设置…") { [weak self] in
            self?.openPreferencesWindow()
        })

        let updateTitle: String
        if let available = UpdateManager.shared.availableVersion {
            updateTitle = "发现新版本 v\(available) · 立即更新…"
        } else {
            updateTitle = "检查更新…"
        }
        menu.addItem(ClosureMenuItem(title: updateTitle) {
            if UpdateManager.shared.availableVersion != nil {
                UpdateManager.shared.startDownloadAndInstall()
            } else {
                UpdateManager.shared.checkForUpdates(userInitiated: true)
            }
        })

        menu.addItem(.separator())

        menu.addItem(ClosureMenuItem(title: "重新启动 OrbDock") {
            AppRelauncher.relaunch()
        })
        menu.addItem(ClosureMenuItem(title: "退出 OrbDock") {
            NSApp.terminate(nil)
        })
    }
}

/// Restarts OrbDock (some privacy grants, like Screen Recording, apply on the next launch).
enum AppRelauncher {
    private(set) static var isRelaunching = false

    /// Reopens only after this process has fully exited: opening while the old instance is still
    /// shutting down would merely re-activate it, and the new launch would never happen.
    static func relaunch() {
        isRelaunching = true
        let script = """
        for _ in $(seq 1 100); do
            kill -0 "$1" 2>/dev/null || break
            sleep 0.1
        done
        /usr/bin/open "$0"
        """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        // Bundle path and PID are passed as $0 / $1 so they never need shell quoting.
        process.arguments = ["-c", script, Bundle.main.bundlePath, "\(ProcessInfo.processInfo.processIdentifier)"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            NSApp.terminate(nil)
        } catch {
            isRelaunching = false
        }
    }
}
