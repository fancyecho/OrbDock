# OrbDock

一款专为 MacBook 触控板打造的 macOS **液态玻璃自适应悬浮启动器**，旨在成为原生 Dock 更轻盈、顺手、可随时呼出的现代替代品。

## 核心特性

- **智能自适应双形态**
  - **贴边磁吸胶囊 → 紧凑胶囊条**：靠近屏幕左 / 右 / 底部边缘自动磁吸收窄为极简微光玻璃条，触控板轻划即平滑展开，配合跟手液态玻璃提示气泡。
  - **自由悬浮圆点 / 随光标呼出 (`⌃ Control + \``) → 镂空液态玻璃星环**：在屏幕中间或当前光标位置以真正中空镂空的液态玻璃卫星环展开，所有常用应用等距触达。
  - 全面支持 **macOS 26 / 27 原生 Liquid Glass**（`标准液态玻璃` / `晶莹通透` / `深邃暗色`），兼容 macOS 14+。
- **后台与菜单栏应用存活监控**
  - 未启动的固定应用自动轻微降饱和淡化，正在运行的应用 100% 饱满清晰，展开瞬间即可识别运行状态。
  - 支持固定监控菜单栏 / 后台常驻应用（即便菜单栏图标异常消失，也能通过翠绿呼吸状态点实时确认进程存活，并一键唤起或退出）。
  - 临时运行应用按最近使用（MRU）排序，超出上限自动收纳进后台应用栈抽屉。
- **触控板手感精调**
  - 四档可调 Force Touch 触感反馈（`关闭` / `轻柔` / `适中` / `清脆`）。
  - 展开状态下可直接按住胶囊顶部抓手或星环中心拖动，随时更换停靠边缘或悬浮位置。
  - 原生快捷手势：`⌘ + 点击` 在访达中显示、`⌥ + 点击` 快速隐藏、双指轻点 / 右键打开完整管理菜单。
- **安全可无损还原的「彻底隐藏原生 macOS Dock」**
  - 开启前自动备份原有系统 Dock 配置，关闭开关或退出 OrbDock（默认自动恢复）时精准无损还原，启动时自动按偏好恢复并支持异常退出自动修复。
  - 若在卸载前未关闭该选项，可随时在终端执行以下命令手动恢复原生 Dock：
    ```bash
    defaults delete com.apple.dock autohide-delay; defaults delete com.apple.dock autohide-time-modifier; defaults write com.apple.dock autohide -bool false; killall Dock
    ```
- **内置 GitHub Releases 自动更新器**
  - 支持启动静默检查与 24 小时后台定时检查、菜单栏与「偏好设置 → 关于」一键检查，下载后在替换前校验文件大小、SHA-256（如发布）、Bundle ID、版本号与代码签名，并在失败时自动回滚重启。

## 安装

1. 前往 [Releases](https://github.com/fancyecho/OrbDock/releases) 下载最新的 `OrbDock-x.x.x.dmg`。
2. 打开 DMG，将 `OrbDock.app` 拖入 `Applications`（应用程序）文件夹即可启动。
3. 如首次打开提示来自身份不明开发者，可在「系统设置 → 隐私与安全性」中允许打开，或执行：
   ```bash
   xattr -dr com.apple.quarantine /Applications/OrbDock.app
   ```

## 从源码编译与打包

环境要求：macOS 14.0+（推荐 macOS 26/27 以启用原生 Liquid Glass）、Xcode / Swift 5.9+。

```bash
# 仅编译并生成 OrbDock.app
./build_app.sh

# 编译并打包发布用 DMG（输出至 dist/OrbDock-1.0.2.dmg 与 .sha256）
./scripts/build_dmg.sh
```

## License

[MIT](LICENSE)
