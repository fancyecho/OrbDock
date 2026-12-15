import AppKit

final class ClosureMenuItem: NSMenuItem {
    private let callback: () -> Void

    init(title: String, callback: @escaping () -> Void) {
        self.callback = callback
        super.init(title: title, action: #selector(runCallback), keyEquivalent: "")
        self.target = self
        self.keyEquivalentModifierMask = []
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func runCallback() {
        callback()
    }
}

/// Context menus for every kind of Dock tile, modelled on the native Dock's menus.
enum DockMenus {
    // MARK: App Tiles

    static func appMenu(for item: DockItem, controller: DockController) -> NSMenu {
        let menu = NSMenu(title: item.name)
        let apps = controller.appManager
        let ax = controller.accessibility

        if item.isRunning, let pid = item.pid, !item.isBackgroundOnly {
            if ax.refreshTrust() {
                let windows = ax.windows(of: pid)
                for window in windows {
                    var title = window.title.isEmpty ? "未命名窗口" : window.title
                    if window.isMinimized { title += "（已最小化）" }
                    let entry = ClosureMenuItem(title: title) {
                        ax.focus(window, pid: pid)
                    }
                    entry.state = window.isMain && !window.isMinimized ? .on : .off
                    menu.addItem(entry)
                }
                if !windows.isEmpty { menu.addItem(.separator()) }
            } else {
                menu.addItem(ClosureMenuItem(title: "显示窗口列表…（需要辅助功能权限）") {
                    ax.requestTrust()
                })
                menu.addItem(.separator())
            }
        }

        let options = NSMenuItem(title: "选项", action: nil, keyEquivalent: "")
        let optionsMenu = NSMenu()
        let keep = ClosureMenuItem(title: "在 Dock 中保留") { apps.togglePin(item) }
        keep.state = item.isPinned ? .on : .off
        optionsMenu.addItem(keep)
        optionsMenu.addItem(ClosureMenuItem(title: "在访达中显示") { apps.revealInFinder(item) })
        options.submenu = optionsMenu
        menu.addItem(options)
        menu.addItem(.separator())

        if item.isRunning {
            if !item.isBackgroundOnly {
                if item.isHidden {
                    menu.addItem(ClosureMenuItem(title: "显示") { apps.unhideApp(item) })
                } else {
                    menu.addItem(ClosureMenuItem(title: "隐藏") { apps.hideApp(item) })
                }
            }
            addQuitItems(to: menu, for: item, apps: apps)
        } else {
            menu.addItem(ClosureMenuItem(title: "打开") { apps.activateOrLaunch(item) })
        }
        return menu
    }

    // MARK: Tray Tiles

    static func trayMenu(for item: DockItem, controller: DockController) -> NSMenu {
        let menu = NSMenu(title: item.name)
        let apps = controller.appManager

        if let pid = item.pid {
            menu.addItem(ClosureMenuItem(title: "打开菜单栏菜单") { apps.openMenuBarApp(item, pid: pid) })
        }
        menu.addItem(ClosureMenuItem(title: "固定到 Dock") { apps.pin(item, at: nil) })
        menu.addItem(ClosureMenuItem(title: "在访达中显示") { apps.revealInFinder(item) })
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: "不在托盘中显示") { apps.hideFromTray(item) })
        menu.addItem(.separator())
        addQuitItems(to: menu, for: item, apps: apps)
        return menu
    }

    // MARK: Files

    static func downloadsMenu(controller: DockController) -> NSMenu {
        let menu = NSMenu(title: "下载")
        let files = controller.files
        menu.addItem(ClosureMenuItem(title: "打开“下载”文件夹") { files.openDownloadsFolder() })
        if let newest = files.downloads.first {
            menu.addItem(ClosureMenuItem(title: "在访达中显示最新文件") { files.reveal(newest) })
        }
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: "在 Dock 中隐藏“下载”") { controller.settings.showDownloads = false })
        return menu
    }

    static func trashMenu(controller: DockController) -> NSMenu {
        let menu = NSMenu(title: "废纸篓")
        menu.addItem(ClosureMenuItem(title: "打开废纸篓") { controller.files.openTrash() })
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: "在 Dock 中隐藏废纸篓") { controller.settings.showTrash = false })
        return menu
    }

    // MARK: Dock Background

    static func dockMenu(controller: DockController) -> NSMenu {
        let menu = NSMenu(title: "OrbDock")
        let settings = controller.settings

        let position = NSMenuItem(title: "位置", action: nil, keyEquivalent: "")
        let positionMenu = NSMenu()
        for edge in DockEdge.allCases {
            let entry = ClosureMenuItem(title: edge.displayName) { settings.dockEdge = edge }
            entry.state = settings.dockEdge == edge ? .on : .off
            positionMenu.addItem(entry)
        }
        position.submenu = positionMenu
        menu.addItem(position)

        let visibility = NSMenuItem(title: "显示方式", action: nil, keyEquivalent: "")
        let visibilityMenu = NSMenu()
        for policy in VisibilityPolicy.allCases {
            let entry = ClosureMenuItem(title: policy.displayName) { settings.visibilityPolicy = policy }
            entry.state = settings.visibilityPolicy == policy ? .on : .off
            visibilityMenu.addItem(entry)
        }
        visibility.submenu = visibilityMenu
        menu.addItem(visibility)

        let magnify = ClosureMenuItem(title: "悬停放大") { settings.magnifyOnHover.toggle() }
        magnify.state = settings.magnifyOnHover ? .on : .off
        menu.addItem(magnify)

        menu.addItem(.separator())
        let systemDock = controller.systemDock
        let nativeDock = ClosureMenuItem(title: "隐藏原生 macOS Dock") {
            systemDock.setSystemDockHidden(!systemDock.isSystemDockHidden)
        }
        nativeDock.state = systemDock.isSystemDockHidden ? .on : .off
        menu.addItem(nativeDock)

        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: "添加应用到 Dock…") { controller.appManager.promptAndPinApp() })
        menu.addItem(ClosureMenuItem(title: "OrbDock 偏好设置…") { controller.openPreferences() })
        return menu
    }

    // MARK: Helpers

    /// "退出", with "强制退出" revealed while ⌥ is held — like the native Dock.
    private static func addQuitItems(to menu: NSMenu, for item: DockItem, apps: AppManager) {
        let quit = ClosureMenuItem(title: "退出") { apps.quitApp(item, force: false) }
        let forceQuit = ClosureMenuItem(title: "强制退出") { apps.quitApp(item, force: true) }
        forceQuit.keyEquivalentModifierMask = [.option]
        forceQuit.isAlternate = true
        menu.addItem(quit)
        menu.addItem(forceQuit)
    }
}
