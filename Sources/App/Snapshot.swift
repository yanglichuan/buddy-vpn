import AppKit
import SwiftUI

/// 用 ImageRenderer 把真实界面渲染成 PNG（README 截图用）。
/// 界面代码和 App 完全一致，只是数据换成演示数据。
enum SnapshotRunner {

    @MainActor
    static func render(to dir: String) {
        let fm = FileManager.default
        try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)

        NSApp.appearance = NSAppearance(named: .darkAqua)
        let state = AppState(preview: true)

        let shots: [(String, AnyView, CGSize)] = [
            ("01-menubar", AnyView(
                MenuBarView(state: state, onOpenMainWindow: {}, onQuit: {})
            ), CGSize(width: 384, height: 640)),

            ("02-main-nodes", AnyView(
                MainWindowView(state: state, initialTab: .nodes)
            ), CGSize(width: 980, height: 660)),

            ("03-main-sources", AnyView(
                MainWindowView(state: state, initialTab: .sources)
            ), CGSize(width: 980, height: 660)),

            ("04-main-logs", AnyView(
                MainWindowView(state: state, initialTab: .logs)
            ), CGSize(width: 980, height: 660)),

            ("05-main-settings", AnyView(
                MainWindowView(state: state, initialTab: .settings)
            ), CGSize(width: 980, height: 660)),

            ("06-main-about", AnyView(
                MainWindowView(state: state, initialTab: .about)
            ), CGSize(width: 980, height: 660))
        ]

        for (name, view, size) in shots {
            let renderer = ImageRenderer(content:
                view
                    .frame(width: size.width, height: size.height)
                    .environment(\.colorScheme, .dark)
                    .environment(\.isSnapshotRendering, true)
            )
            renderer.scale = 2
            guard let image = renderer.nsImage,
                  let tiff = image.tiffRepresentation,
                  let rep = NSBitmapImageRep(data: tiff),
                  let png = rep.representation(using: .png, properties: [:]) else {
                print("✗ 渲染失败: \(name)")
                continue
            }
            let path = "\(dir)/\(name).png"
            do {
                try png.write(to: URL(fileURLWithPath: path))
                print("✓ \(path)  (\(Int(image.size.width * 2))×\(Int(image.size.height * 2)))")
            } catch {
                print("✗ 写入失败 \(path): \(error.localizedDescription)")
            }
        }
    }
}
