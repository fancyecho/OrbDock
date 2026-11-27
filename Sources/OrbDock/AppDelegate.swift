import AppKit
import Combine
import Foundation
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var panelController: OrbPanelController!
    private var preferencesWindow: NSWindow?
    private var cancellables = Set<AnyCancellable>()
    private let settings = OrbDockSettings.shared
    private let appManager = AppManager.shared
    private let systemDock = SystemDockManager.shared

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        panelController = OrbPanelController(settings: settings, appManager: appManager)
        panelController.onOpenPreferences = { [weak self] in
            self?.openPreferencesWindow()
        }

        setupMenuBar()
        setupHotKey()
        UpdateManager.shared.checkOnLaunchIfNeeded()

        settings.$hotkeyOption
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.setupHotKey()
            }
            .store(in: &cancellables)
    }

    func applicationWillTerminate(_ notification: Notification) {
        if settings.restoreSystemDockOnQuit && systemDock.isSystemDockHidden {
            systemDock.restoreSynchronouslyIfHidden()
        }
    }

    private func setupHotKey() {
        HotKeyManager.shared.register(option: settings.hotkeyOption) { [weak self] in
            self?.panelController.summonAtCursor()
        }
    }

    private func setupMenuBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.image = makeCustomMenuBarIcon()
            button.toolTip = "OrbDock — 悬浮自适应启动器"
        }

        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
    }

    /// Custom Retina vector template icon: open orbital arc + floating core + orbiting satellite dot.
    private func makeCustomMenuBarIcon() -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: false) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.setAllowsAntialiasing(true)
            ctx.setShouldAntialias(true)

            let center = CGPoint(x: rect.midX, y: rect.midY)
            let ringRadius: CGFloat = 6.7

            // Open orbital arc (leaves an intentional crisp gap at upper-right for the satellite dot)
            ctx.setStrokeColor(NSColor.black.cgColor)
            ctx.setLineWidth(1.65)
            ctx.setLineCap(.round)
            ctx.addArc(
                center: center,
                radius: ringRadius,
                startAngle: .pi * 0.42,
                endAngle: .pi * 1.98,
                clockwise: false
            )
            ctx.strokePath()

            // Center floating orb core
            ctx.setFillColor(NSColor.black.cgColor)
            let coreR: CGFloat = 2.55
            ctx.fillEllipse(in: CGRect(
                x: center.x - coreR,
                y: center.y - coreR,
                width: coreR * 2,
                height: coreR * 2
            ))

            // Tiny orbiting satellite nestled right in the upper-right arc opening
            let satAngle: CGFloat = .pi * 0.21
            let satX = center.x + cos(satAngle) * ringRadius
            let satY = center.y + sin(satAngle) * ringRadius
            let satR: CGFloat = 1.65
            ctx.fillEllipse(in: CGRect(
                x: satX - satR,
                y: satY - satR,
                width: satR * 2,
                height: satR * 2
            ))

            return true
        }
        image.isTemplate = true
        return image
    }

    func openPreferencesWindow() {
        if let window = preferencesWindow {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }

        let hosting = NSHostingController(rootView: PreferencesView())
        let window = NSWindow(contentViewController: hosting)
        window.title = "OrbDock"
        window.styleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.center()

        preferencesWindow = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        appManager.refresh()
        systemDock.syncStateFromSystem()
        menu.removeAllItems()

        let header = NSMenuItem(title: "OrbDock 1.0", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)

        menu.addItem(ClosureMenuItem(title: "在光标处呼出环形盘 (\(settings.hotkeyOption.displayName))") { [weak self] in
            self?.panelController.summonAtCursor()
        })

        menu.addItem(.separator())

        // Live Background / Menu-Bar Apps Inspector
        let bgApps = appManager.userBackgroundItems
        let pinnedBgRunning = appManager.pinnedItems.filter { $0.isRunning && $0.isBackgroundOnly }
        let totalBg = bgApps.count + pinnedBgRunning.count
        let bgMenuItem = NSMenuItem(title: "后台 / 菜单栏运行中 (\(totalBg))", action: nil, keyEquivalent: "")
        let bgSubmenu = NSMenu()

        if totalBg == 0 {
            let empty = NSMenuItem(title: "未检测到用户后台应用", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            bgSubmenu.addItem(empty)
        } else {
            for item in pinnedBgRunning + bgApps {
                let title = item.isPinned ? "\(item.name) · 已固定监控" : item.name
                let entry = ClosureMenuItem(title: title) { [weak self] in
                    self?.appManager.activateOrLaunch(item)
                }
                let iconCopy = item.icon.copy() as? NSImage ?? item.icon
                iconCopy.size = NSSize(width: 16, height: 16)
                entry.image = iconCopy

                let itemActions = NSMenu()
                itemActions.addItem(ClosureMenuItem(title: "打开 / 唤起窗口") { [weak self] in
                    self?.appManager.activateOrLaunch(item)
                })
                itemActions.addItem(ClosureMenuItem(title: item.isPinned ? "取消固定" : "固定到 OrbDock 持续监控") { [weak self] in
                    self?.appManager.togglePin(item)
                })
                itemActions.addItem(.separator())
                itemActions.addItem(ClosureMenuItem(title: "退出 \(item.name)") { [weak self] in
                    self?.appManager.quitApp(item, force: false)
                })
                itemActions.addItem(ClosureMenuItem(title: "强制退出") { [weak self] in
                    self?.appManager.quitApp(item, force: true)
                })
                entry.submenu = itemActions
                bgSubmenu.addItem(entry)
            }
        }
        bgMenuItem.submenu = bgSubmenu
        menu.addItem(bgMenuItem)

        menu.addItem(.separator())

        // Quick Layout Mode Submenu
        let layoutMenuItem = NSMenuItem(title: "展开形态：\(settings.layoutMode.shortName)", action: nil, keyEquivalent: "")
        let layoutSubmenu = NSMenu()
        for mode in LayoutMode.allCases {
            let item = ClosureMenuItem(title: mode.displayName) { [weak self] in
                self?.settings.layoutMode = mode
            }
            item.state = settings.layoutMode == mode ? .on : .off
            layoutSubmenu.addItem(item)
        }
        layoutMenuItem.submenu = layoutSubmenu
        menu.addItem(layoutMenuItem)

        // Quick Appearance Theme Submenu
        let themeMenuItem = NSMenuItem(title: "液态玻璃风格：\(settings.appearanceTheme.displayName)", action: nil, keyEquivalent: "")
        let themeSubmenu = NSMenu()
        for theme in AppearanceTheme.allCases {
            let item = ClosureMenuItem(title: theme.displayName) { [weak self] in
                self?.settings.appearanceTheme = theme
            }
            item.state = settings.appearanceTheme == theme ? .on : .off
            themeSubmenu.addItem(item)
        }
        themeMenuItem.submenu = themeSubmenu
        menu.addItem(themeMenuItem)

        // Quick Haptic Intensity Submenu
        let hapticMenuItem = NSMenuItem(title: "触感反馈：\(settings.hapticIntensity.displayName)", action: nil, keyEquivalent: "")
        let hapticSubmenu = NSMenu()
        for level in HapticIntensity.allCases {
            let item = ClosureMenuItem(title: level.displayName) { [weak self] in
                self?.settings.hapticIntensity = level
                if level != .off {
                    HapticsManager.shared.confirm()
                }
            }
            item.state = settings.hapticIntensity == level ? .on : .off
            hapticSubmenu.addItem(item)
        }
        hapticMenuItem.submenu = hapticSubmenu
        menu.addItem(hapticMenuItem)

        // Direct toggle for completely hiding native macOS Dock
        let hideDockTitle = systemDock.isSystemDockHidden
            ? "恢复原生 macOS Dock"
            : "彻底隐藏原生 macOS Dock"
        let hideDockItem = ClosureMenuItem(title: hideDockTitle) { [weak self] in
            guard let self else { return }
            self.systemDock.setSystemDockHidden(!self.systemDock.isSystemDockHidden)
        }
        hideDockItem.state = systemDock.isSystemDockHidden ? .on : .off
        menu.addItem(hideDockItem)

        menu.addItem(.separator())

        menu.addItem(ClosureMenuItem(title: "添加固定监控应用…") { [weak self] in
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

        menu.addItem(ClosureMenuItem(title: "退出 OrbDock") {
            NSApp.terminate(nil)
        })
    }
}
