import Foundation

/// 全局日志（环形缓冲，最多保留 800 条）
final class LogStore {

    static let shared = LogStore()
    static let didAppend = Notification.Name("BuddyVPNLogDidAppend")

    enum Level: String {
        case info, warn, error

        var color: String {
            switch self {
            case .info: return "#8FA3BF"
            case .warn: return "#F5B94A"
            case .error: return "#FF6B6B"
            }
        }
    }

    struct Entry: Identifiable {
        let id = UUID()
        let date: Date
        let message: String
        let level: Level
    }

    private var entries: [Entry] = []
    private let lock = NSLock()
    private let maxCount = 800

    private init() {}

    func log(_ message: String, level: Level = .info) {
        let entry = Entry(date: Date(), message: message, level: level)
        lock.lock()
        entries.append(entry)
        if entries.count > maxCount { entries.removeFirst(entries.count - maxCount) }
        lock.unlock()

        DispatchQueue.main.async {
            NotificationCenter.default.post(name: Self.didAppend, object: entry)
        }
    }

    func all() -> [Entry] {
        lock.lock(); defer { lock.unlock() }
        return entries
    }

    func clear() {
        lock.lock(); entries.removeAll(); lock.unlock()
    }

    /// 导出为纯文本
    func exportText() -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return all().map { "[\(f.string(from: $0.date))] \($0.message)" }.joined(separator: "\n")
    }
}
