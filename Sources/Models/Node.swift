import Foundation

// MARK: - 协议

enum ProxyProtocol: String, Codable, CaseIterable, Identifiable {
    case shadowsocks = "ss"
    case vless
    case trojan
    case socks5

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .shadowsocks: return "Shadowsocks"
        case .vless: return "VLESS"
        case .trojan: return "Trojan"
        case .socks5: return "SOCKS5"
        }
    }

    var shortName: String {
        switch self {
        case .shadowsocks: return "SS"
        case .vless: return "VLESS"
        case .trojan: return "Trojan"
        case .socks5: return "SOCKS"
        }
    }

    var accentHex: String {
        switch self {
        case .shadowsocks: return "#5E9EFF"
        case .vless: return "#B68CFF"
        case .trojan: return "#FF8A5B"
        case .socks5: return "#4FD1A5"
        }
    }
}

enum TransportKind: String, Codable {
    case tcp
    case ws
}

// MARK: - 节点

struct Node: Identifiable, Codable, Hashable {
    /// 去重键：协议 + 地址 + 凭据 + 传输参数
    var key: String
    var proto: ProxyProtocol
    var name: String
    var host: String
    var port: Int
    /// 节点名里自带的旗帜 emoji（直接取自上游数据，不做推断）
    var flag: String
    var source: String

    // Shadowsocks
    var cipher: String?
    var password: String?

    // VLESS / Trojan
    var uuid: String?

    // SOCKS5 上游认证
    var username: String?

    // TLS
    var tls: Bool
    var sni: String?
    var allowInsecure: Bool

    // 传输层
    var transport: TransportKind
    var wsPath: String?
    var wsHost: String?

    // 运行时状态（不参与去重）
    var latency: Int?
    var testedAt: Date?
    var alive: Bool?
    /// 端到端验证：真正通过该节点建立隧道并完成一次 HTTP 请求
    var verified: Bool?
    var verifiedAt: Date?

    var id: String { key }

    /// 真正可用的节点：端到端验证通过
    var isUsable: Bool { verified == true }

    var displayName: String {
        name.isEmpty ? "\(host):\(port)" : name
    }

    var addressText: String { "\(host):\(port)" }

    var transportText: String {
        var parts: [String] = [transport == .ws ? "WS" : "TCP"]
        if tls { parts.append("TLS") }
        return parts.joined(separator: "+")
    }

    var latencyText: String {
        guard let l = latency else { return "—" }
        return l <= 0 ? "超时" : "\(l) ms"
    }

    /// 延迟等级：0 未知 / 1 极好 / 2 良好 / 3 一般 / 4 不可用
    var latencyGrade: Int {
        guard let l = latency, alive == true else { return 4 }
        if l < 150 { return 1 }
        if l < 300 { return 2 }
        if l < 800 { return 3 }
        return 4
    }

    func hash(into hasher: inout Hasher) { hasher.combine(key) }
    static func == (a: Node, b: Node) -> Bool { a.key == b.key }
}

// MARK: - 订阅源

struct SubscriptionSource: Identifiable, Codable, Hashable {
    var id: String { url }
    var name: String
    var url: String
    var enabled: Bool
    var builtIn: Bool

    // 抓取统计
    var nodeCount: Int
    var skippedCount: Int
    var lastFetched: Date?
    var lastError: String?

    init(name: String, url: String, enabled: Bool = true, builtIn: Bool = false) {
        self.name = name
        self.url = url
        self.enabled = enabled
        self.builtIn = builtIn
        self.nodeCount = 0
        self.skippedCount = 0
    }
}

/// 一次抓取的汇总
struct FetchSummary {
    var nodes: [Node]
    /// 抓取后各源的最新统计
    var sources: [SubscriptionSource]
    var fetchedSources: Int
    var failedSources: Int
    var skippedNodes: Int
}
