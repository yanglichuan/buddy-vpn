import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {

    private var statusItem: NSStatusItem!
    private var popover: NSPopover!
    private var mainWindow: NSWindow?
    private let state = AppState.shared

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupStatusItem()
        setupPopover()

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

    // MARK: - 菜单栏

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "bolt.horizontal.circle",
                                   accessibilityDescription: "BuddyVPN")
            button.image?.isTemplate = true
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp {
            showMenu()
        } else {
            togglePopover()
        }
    }

    private func showMenu() {
        let menu = NSMenu()
        menu.addItem(withTitle: "打开主窗口", action: #selector(openMainWindow), keyEquivalent: "")
        menu.addItem(withTitle: state.status.isConnected ? "断开连接" : "连接",
                     action: #selector(toggleConnection), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "抓取节点", action: #selector(refreshNodes), keyEquivalent: "")
        menu.addItem(withTitle: "全部测速", action: #selector(testAll), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "退出 BuddyVPN", action: #selector(quit), keyEquivalent: "q")
        for item in menu.items where item.action != nil { item.target = self }
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    // MARK: - 弹出面板

    private func setupPopover() {
        popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        popover.contentSize = NSSize(width: 384, height: 640)
        let root = MenuBarView(
            state: state,
            onOpenMainWindow: { [weak self] in
                self?.popover.performClose(nil)
                self?.openMainWindow()
            },
            onQuit: { [weak self] in self?.quit() }
        )
        popover.contentViewController = NSHostingController(rootView: root)
    }

    @objc private func togglePopover() {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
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

    @objc private func quit() {
        if state.status.isConnected { state.disconnect() }
        NSApp.terminate(nil)
    }
}
