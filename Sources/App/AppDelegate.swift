import AppKit
import SwiftUI

/// Dock 图标应用：启动即显示主窗口，关闭窗口不退出（代理连接保持），
/// 点击 Dock 图标可重新唤起窗口。
final class AppDelegate: NSObject, NSApplicationDelegate {

    private var mainWindow: NSWindow?
    private let state = AppState.shared

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupMainMenu()
        openMainWindow()

        // 首次启动没有节点时自动抓取
        if state.nodes.isEmpty {
            state.refreshNodes()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        // 退出前恢复系统代理，避免留下失效的代理设置
        if state.status.isConnected {
            state.disconnect()
        }
    }

    /// 关闭窗口后继续运行（连接不能断），从 Dock 图标可再次打开
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openMainWindow()
        return true
    }

    // MARK: - 顶部菜单栏

    private func setupMainMenu() {
        let mainMenu = NSMenu()

        // BuddyVPN
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "关于 BuddyVPN",
                        action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "隐藏 BuddyVPN",
                        action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "退出 BuddyVPN",
                        action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        mainMenu.addItem(appItem)

        // 连接
        let connItem = NSMenuItem()
        let connMenu = NSMenu(title: "连接")
        let toggle = connMenu.addItem(withTitle: "连接 / 断开",
                                      action: #selector(toggleConnection), keyEquivalent: "d")
        toggle.target = self
        let refresh = connMenu.addItem(withTitle: "抓取节点",
                                       action: #selector(refreshNodes), keyEquivalent: "r")
        refresh.target = self
        let test = connMenu.addItem(withTitle: "全部测速",
                                    action: #selector(testAll), keyEquivalent: "t")
        test.target = self
        connItem.submenu = connMenu
        mainMenu.addItem(connItem)

        // 窗口
        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: "窗口")
        windowMenu.addItem(withTitle: "最小化",
                           action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "关闭",
                           action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowItem.submenu = windowMenu
        mainMenu.addItem(windowItem)

        NSApp.mainMenu = mainMenu
        NSApp.windowsMenu = windowMenu
    }

    // MARK: - 主窗口

    @objc func openMainWindow() {
        if mainWindow == nil {
            let vc = NSHostingController(rootView: MainWindowView(state: state))
            let w = NSWindow(contentViewController: vc)
            w.setContentSize(NSSize(width: 980, height: 660))
            w.title = "BuddyVPN"
            w.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            w.titlebarAppearsTransparent = true
            w.isReleasedWhenClosed = false
            w.center()
            mainWindow = w
        }
        NSApp.activate(ignoringOtherApps: true)
        mainWindow?.makeKeyAndOrderFront(nil)
    }

    // MARK: - 动作

    @objc private func toggleConnection() { state.toggle() }
    @objc private func refreshNodes() { state.refreshNodes() }
    @objc private func testAll() { state.testAllLatencies() }
}
