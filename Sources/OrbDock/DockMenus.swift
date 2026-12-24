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

    // MARK: OrbDock Itself

    /// OrbDock's own tile (shown while its window is open). Kept free of Accessibility calls,
    /// which would deadlock when aimed at our own process from the main thread.
    static func selfMenu(controller: DockController) -> NSMenu {
        let menu = NSMenu(title: "OrbDock")
        menu.addItem(ClosureMenuItem(title: "显示偏好设置") { controller.openPreferences() })
        menu.addItem(ClosureMenuItem(title: "关闭偏好设置") { controller.closePreferences() })
        return menu
    }

    // MARK: Tray Tile

    static func trayStackMenu(controller: DockController) -> NSMenu {
        let menu = NSMenu(title: "菜单栏应用")
        menu.addItem(ClosureMenuItem(title: "打开托盘") { controller.toggleStack(.trayStack) })
        menu.addItem(ClosureMenuItem(title: "管理托盘中隐藏的应用…") { controller.openPreferences(tab: .content) })
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: "在 Dock 中隐藏托盘") { controller.settings.showTray = false })
        return menu
    }

    // MARK: Files

    static func folderMenu(path: String, controller: DockController) -> NSMenu {
        let settings = controller.settings
        let files = controller.files
        let name = FileManager.default.displayName(atPath: path)
        let menu = NSMenu(title: name)

        menu.addItem(ClosureMenuItem(title: "打开“\(name)”") { files.openFolder(path) })
        menu.addItem(ClosureMenuItem(title: "在访达中显示") {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
        })
        menu.addItem(.separator())

        let sort = NSMenuItem(title: "排序方式", action: nil, keyEquivalent: "")
        let sortMenu = NSMenu()
        let current = settings.sortMode(forFolder: path)
        for mode in FolderSortMode.allCases {
            let entry = ClosureMenuItem(title: mode.displayName) {
                settings.folderSortModes[path] = mode.rawValue
            }
            entry.state = mode == current ? .on : .off
            sortMenu.addItem(entry)
        }
        sort.submenu = sortMenu
        menu.addItem(sort)

        let display = NSMenuItem(title: "显示为", action: nil, keyEquivalent: "")
        let displayMenu = NSMenu()
        let currentDisplay = settings.displayMode(forFolder: path)
        for mode in FolderDisplayMode.allCases {
            let entry = ClosureMenuItem(title: mode.displayName) {
                settings.folderDisplayModes[path] = mode.rawValue
            }
            entry.state = mode == currentDisplay ? .on : .off
            displayMenu.addItem(entry)
        }
        display.submenu = displayMenu
        menu.addItem(display)

        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: "从 Dock 中移除") {
            settings.removeFolderStack(path)
        })
        return menu
    }

    static func trashMenu(controller: DockController) -> NSMenu {
        let menu = NSMenu(title: "废纸篓")
        menu.addItem(ClosureMenuItem(title: "打开废纸篓") { controller.files.openTrash() })
        menu.addItem(ClosureMenuItem(title: "清倒废纸篓…") { controller.confirmEmptyTrash() })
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

    /// The size a menu opens at. `NSMenu.size` also makes room for alternates ("强制退出"), hidden or
    /// not, though they only ever stand in for another row; so this measures one without them.
    static func shownSize(of menu: NSMenu) -> CGSize {
        let shown = NSMenu()
        for item in menu.items where !item.isAlternate {
            guard !item.isSeparatorItem else {
                shown.addItem(.separator())
                continue
            }
            let row = NSMenuItem(title: item.title, action: nil, keyEquivalent: "")
            row.state = item.state
            row.submenu = item.hasSubmenu ? NSMenu() : nil
            shown.addItem(row)
        }
        return shown.size
    }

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
