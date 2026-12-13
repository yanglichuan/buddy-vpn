import AppKit
import SwiftUI

// BuddyVPN 入口。
//   BuddyVPN                      启动主窗口（Dock 图标应用）
//   BuddyVPN --selftest           命令行端到端自检
//   BuddyVPN --snapshot <目录>    渲染界面截图
//   BuddyVPN --version            版本号

let args = CommandLine.arguments

if args.contains("--version") {
    print("BuddyVPN 1.0.0")
    exit(0)
}

if args.contains("--protocheck") {
    exit(SelfTest.protoCheck())
}

if args.contains("--crypto") {
    SelfTest.cryptoCheck()
    exit(0)
}

if args.contains("--selftest") {
    let code = SelfTest.run()
    exit(code)
}

if args.contains("--verify") {
    var limit = 300
    if let idx = args.firstIndex(of: "--verify"), idx + 1 < args.count,
       let n = Int(args[idx + 1]), n > 0 {
        limit = n
    }
    let sem = DispatchSemaphore(value: 0)
    let box = SelfTest.ResultBox()
    let verifyLimit = limit
    Task {
        box.exitCode = await SelfTest.verifySavedNodes(limit: verifyLimit)
        sem.signal()
    }
    sem.wait()
    exit(box.exitCode)
}

let app = NSApplication.shared

if let idx = args.firstIndex(of: "--snapshot"), idx + 1 < args.count {
    app.setActivationPolicy(.prohibited)
    let dir = args[idx + 1]
    var finished = false
    DispatchQueue.main.async {
        SnapshotRunner.render(to: dir)
        finished = true
    }
    // ImageRenderer 需要主线程，这里手动泵主 runloop
    while !finished {
        RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05))
    }
    exit(0)
}

let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)     // 普通应用：显示 Dock 图标与顶部菜单栏
app.run()
