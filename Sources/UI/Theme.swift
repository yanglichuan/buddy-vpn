import SwiftUI

// MARK: - 配色

enum Theme {
    static let bg = Color(hex: "#0B0E14")
    static let bg2 = Color(hex: "#10141C")
    static let panel = Color(hex: "#161B25")
    static let panelHover = Color(hex: "#1D2431")
    static let stroke = Color.white.opacity(0.08)
    static let strokeStrong = Color.white.opacity(0.14)

    static let textPrimary = Color(hex: "#E9EEF6")
    static let textSecondary = Color(hex: "#8C9BB0")
    static let textTertiary = Color(hex: "#5C6878")

    static let accent1 = Color(hex: "#5B8CFF")
    static let accent2 = Color(hex: "#B07CFF")
    static let green = Color(hex: "#35D6A0")
    static let amber = Color(hex: "#F5B94A")
    static let red = Color(hex: "#FF6B6B")

    static var accentGradient: LinearGradient {
        LinearGradient(colors: [accent1, accent2], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    static var connectedGradient: LinearGradient {
        LinearGradient(colors: [Color(hex: "#2EE6A8"), Color(hex: "#3AA0FF")],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    static func latencyColor(_ grade: Int) -> Color {
        switch grade {
        case 1: return green
        case 2: return Color(hex: "#8CE36B")
        case 3: return amber
        default: return red
        }
    }
}

extension Color {
    init(hex: String) {
        var s = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        if s.count == 6 { s += "FF" }
        var v: UInt64 = 0
        Scanner(string: s).scanHexInt64(&v)
        let r = Double((v >> 24) & 0xFF) / 255
        let g = Double((v >> 16) & 0xFF) / 255
        let b = Double((v >> 8) & 0xFF) / 255
        let a = Double(v & 0xFF) / 255
        self.init(.sRGB, red: r, green: g, blue: b, opacity: a)
    }
}

// MARK: - 字节格式化

enum Format {
    static func speed(_ bytesPerSec: Double) -> String {
        let units = ["B/s", "KB/s", "MB/s", "GB/s"]
        var value = max(bytesPerSec, 0)
        var i = 0
        while value >= 1024, i < units.count - 1 {
            value /= 1024
            i += 1
        }
        return String(format: value >= 100 || i == 0 ? "%.0f %@" : "%.1f %@", value, units[i])
    }

    static func total(_ bytes: Int64) -> String {
        let units = ["B", "KB", "MB", "GB"]
        var value = Double(max(bytes, 0))
        var i = 0
        while value >= 1024, i < units.count - 1 {
            value /= 1024
            i += 1
        }
        return String(format: "%.1f %@", value, units[i])
    }
}

// MARK: - 离屏渲染开关
//
// ImageRenderer（生成 README 截图）有两个限制：不渲染 TextField，
// 也不会让 LazyVStack 生成视图。界面通过这个环境值在离屏渲染时改用等价的静态实现，
// 真实运行时仍然是可输入、可懒加载的版本。

private struct SnapshotRenderingKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var isSnapshotRendering: Bool {
        get { self[SnapshotRenderingKey.self] }
        set { self[SnapshotRenderingKey.self] = newValue }
    }
}
