import AppKit
import SwiftUI

// BuddyVPN 入口。
//   BuddyVPN                      启动菜单栏应用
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
app.setActivationPolicy(.accessory)   // 只在菜单栏显示，不占 Dock
app.run()
