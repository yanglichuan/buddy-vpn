import Foundation
import Combine

/// 节点按可用性分组，能用的集中放最前面。
struct NodeGroups {
    /// 端到端验证通过（真正能用），延迟升序
    var usable: [Node]
    /// 端口可达，但还没验证或验证失败
    var reachable: [Node]
    /// 还没测速
    var untested: [Node]
    /// 测速失败 / 超时
    var dead: [Node]

    var isEmpty: Bool { usable.isEmpty && reachable.isEmpty && untested.isEmpty && dead.isEmpty }
    var total: Int { usable.count + reachable.count + untested.count + dead.count }
}

enum ConnectionStatus: Equatable {
    case disconnected
    case connecting
    case connected
    case failed(String)

    var isConnected: Bool { self == .connected }
    var isBusy: Bool { self == .connecting }

    var title: String {
        switch self {
        case .disconnected: return "未连接"
        case .connecting: return "连接中…"
        case .connected: return "已连接"
        case .failed: return "连接失败"
        }
    }

    var detail: String {
        switch self {
        case .disconnected: return "点击中间按钮开始"
        case .connecting: return "正在建立隧道"
        case .connected: return "流量正经过本地代理"
        case .failed(let m): return m
        }
    }
}

struct Settings: Codable {
    var port: Int = 1080
    var setSystemProxy: Bool = true
    var autoSelectFastest: Bool = true
    var maxLatencyTest: Int = 300
}

struct SpeedSample: Identifiable {
    let id = UUID()
    let up: Double
    let down: Double
}

final class AppState: ObservableObject {

    static let shared = AppState()

    // MARK: - 发布状态

    @Published var nodes: [Node] = []
    @Published var sources: [SubscriptionSource] = []
    @Published var selectedNodeID: String?
    @Published var status: ConnectionStatus = .disconnected
    @Published var searchText: String = ""
    @Published var protocolFilter: ProxyProtocol?
    @Published var upSpeed: Double = 0
    @Published var downSpeed: Double = 0
    @Published var totalUp: Int64 = 0
    @Published var totalDown: Int64 = 0
    @Published var speedHistory: [SpeedSample] = []
    @Published var isFetching = false
    @Published var isTesting = false
    /// 测速已完成、正在做端到端验证
    @Published var isVerifying = false
    @Published var isDiscovering = false
    @Published var sessionCount = 0
    @Published var logs: [LogStore.Entry] = []
    @Published var settings = Settings()
    @Published var lastError: String?

    let server = ProxyServer()
    private let systemProxy = SystemProxy()
    private var trafficTimer: Timer?
    private var logObserver: NSObjectProtocol?

    // MARK: - 持久化

    struct Persisted: Codable {
        var nodes: [Node]
        var sources: [SubscriptionSource]
        var settings: Settings
        var selectedNodeID: String?
    }

    private var storeURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("BuddyVPN", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("state.json")
    }

    private init() {
        load()
        setup()
    }

    /// 预览/截图用的实例：填入演示数据，不读写磁盘
    init(preview: Bool) {
        setupPreview()
        setup(keepPreviewLogs: true)
    }

    private func setup(keepPreviewLogs: Bool = false) {
        server.onLog = { msg in
            LogStore.shared.log(msg)
        }
        server.onSessionCountChanged = { count in
            DispatchQueue.main.async { self.sessionCount = count }
        }

        logObserver = NotificationCenter.default.addObserver(
            forName: LogStore.didAppend, object: nil, queue: .main) { [weak self] note in
                guard let self, let entry = note.object as? LogStore.Entry else { return }
                self.logs.append(entry)
                if self.logs.count > 800 { self.logs.removeFirst(self.logs.count - 800) }
            }
        if !keepPreviewLogs { logs = LogStore.shared.all() }
    }

    private func setupPreview() {
        status = .connected
        selectedNodeID = "preview-1"
        sessionCount = 7
        upSpeed = 128 * 1024
        downSpeed = 2.4 * 1024 * 1024
        totalUp = 48 * 1024 * 1024
        totalDown = 620 * 1024 * 1024

        var history: [SpeedSample] = []
        for i in 0..<60 {
            let t = Double(i)
            let down = 1_200_000 + 900_000 * sin(t / 5.0) + Double.random(in: -200_000...200_000)
            let up = 90_000 + 50_000 * cos(t / 4.0) + Double.random(in: -15_000...15_000)
            history.append(SpeedSample(up: max(up, 0), down: max(down, 0)))
        }
        speedHistory = history

        let samples: [(String, ProxyProtocol, String, String, Int, Int, TransportKind, Bool)] = [
            ("🇯🇵 东京 · BGP 专线", .vless, "jp-01.example.net", "203.0.113.11", 443, 68, .ws, true),
            ("🇸🇬 新加坡 · 狮城节点", .shadowsocks, "sg-02.example.net", "198.51.100.24", 8388, 92, .tcp, false),
            ("🇺🇸 洛杉矶 · CN2 GIA", .vless, "la-03.example.net", "203.0.113.45", 8443, 176, .ws, true),
            ("🇩🇪 法兰克福 · 中转", .trojan, "de-04.example.net", "198.51.100.77", 443, 241, .ws, true),
            ("🇰🇷 首尔 · 直连", .shadowsocks, "kr-05.example.net", "203.0.113.88", 20001, 133, .tcp, false),
            ("🇬🇧 伦敦 · 备用", .trojan, "uk-06.example.net", "198.51.100.102", 443, 388, .tcp, true),
            ("🇹🇷 伊斯坦布尔", .vless, "tr-07.example.net", "203.0.113.120", 2096, 512, .ws, true),
            ("🇧🇷 圣保罗 · 公益", .socks5, "br-08.example.net", "198.51.100.150", 1080, 845, .tcp, false),
            ("🇮🇳 孟买 · 慢", .vless, "in-09.example.net", "203.0.113.180", 443, 0, .ws, true)
        ]

        nodes = samples.enumerated().map { idx, s in
            Node(key: "preview-\(idx + 1)",
                 proto: s.1,
                 name: s.0,
                 host: s.3,
                 port: s.4,
                 flag: NodeParser.extractFlag(s.0),
                 source: idx % 2 == 0 ? "free-nodes / v2rayfree" : "Barabama / clashnode",
                 cipher: s.1 == .shadowsocks ? "aes-256-gcm" : nil,
                 password: s.1 == .shadowsocks ? "demo" : (s.1 == .trojan ? "demo" : nil),
                 uuid: s.1 == .vless ? "00000000-0000-0000-0000-00000000000\(idx)" : nil,
                 username: nil,
                 tls: s.7,
                 sni: s.7 ? s.2 : nil,
                 allowInsecure: false,
                 transport: s.6,
                 wsPath: s.6 == .ws ? "/vless" : nil,
                 wsHost: s.6 == .ws ? s.2 : nil,
                 latency: s.5 > 0 ? s.5 : nil,
                 testedAt: Date(),
                 alive: s.5 > 0,
                 verified: s.5 > 0,
                 verifiedAt: Date())
        }

        sources = [
            varSource(name: "free-nodes / v2rayfree",
                      url: "https://raw.githubusercontent.com/free-nodes/v2rayfree/main/sub",
                      builtIn: true, count: 52, skipped: 9),
            varSource(name: "Barabama / clashnode",
                      url: "https://raw.githubusercontent.com/Barabama/FreeNodes/main/nodes/clashnode.txt",
                      builtIn: true, count: 431, skipped: 187),
            varSource(name: "Barabama / clashmeta",
                      url: "https://raw.githubusercontent.com/Barabama/FreeNodes/main/nodes/clashmeta.txt",
                      builtIn: true, count: 265, skipped: 121),
            varSource(name: "snakem982 / proxypool",
                      url: "https://raw.githubusercontent.com/snakem982/proxypool/main/source/v2ray-2.txt",
                      builtIn: true, count: 58, skipped: 3),
            varSource(name: "Pawdroid / Free-servers",
                      url: "https://raw.githubusercontent.com/Pawdroid/Free-servers/main/sub",
                      builtIn: true, count: 9, skipped: 0),
            varSource(name: "zhuhaiuk / free-nodes",
                      url: "https://raw.githubusercontent.com/zhuhaiuk/free-nodes/main/nodes.txt",
                      builtIn: true, count: 8, skipped: 18)
        ]

        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        let now = Date()
        logs = [
            LogStore.Entry(date: now.addingTimeInterval(-180), message: "开始抓取 6 个订阅源…", level: .info),
            LogStore.Entry(date: now.addingTimeInterval(-178), message: "✓ free-nodes / v2rayfree：52 个节点", level: .info),
            LogStore.Entry(date: now.addingTimeInterval(-176), message: "✓ Barabama / clashnode：431 个节点", level: .info),
            LogStore.Entry(date: now.addingTimeInterval(-174), message: "✓ snakem982 / proxypool：58 个节点", level: .info),
            LogStore.Entry(date: now.addingTimeInterval(-170), message: "抓取完成：823 个可用节点（跳过 338 个不支持的协议），失败 0 个源", level: .info),
            LogStore.Entry(date: now.addingTimeInterval(-120), message: "测速完成：412 个节点可达", level: .info),
            LogStore.Entry(date: now.addingTimeInterval(-60), message: "正在连接：🇯🇵 东京 · BGP 专线  [VLESS · WS+TLS]", level: .info),
            LogStore.Entry(date: now.addingTimeInterval(-59), message: "本地代理已启动：127.0.0.1:1080（SOCKS5 + HTTP）", level: .info),
            LogStore.Entry(date: now.addingTimeInterval(-58), message: "已为 3 个网络服务开启系统代理（管理员授权）", level: .info),
            LogStore.Entry(date: now.addingTimeInterval(-30), message: "→ www.apple.com:443  via 🇯🇵 东京 · BGP 专线", level: .info),
            LogStore.Entry(date: now.addingTimeInterval(-12), message: "→ api.github.com:443  via 🇯🇵 东京 · BGP 专线", level: .info)
        ]
    }

    private func varSource(name: String, url: String, builtIn: Bool, count: Int, skipped: Int) -> SubscriptionSource {
        var s = SubscriptionSource(name: name, url: url, enabled: true, builtIn: builtIn)
        s.nodeCount = count
        s.skippedCount = skipped
        s.lastFetched = Date().addingTimeInterval(-Double.random(in: 60...600))
        return s
    }

    deinit {
        if let o = logObserver { NotificationCenter.default.removeObserver(o) }
    }

    private func load() {
        guard let data = try? Data(contentsOf: storeURL),
              let p = try? JSONDecoder().decode(Persisted.self, from: data) else {
            sources = SubscriptionManager.builtInSources
            return
        }
        nodes = p.nodes
        settings = p.settings
        selectedNodeID = p.selectedNodeID

        // 内置源始终存在，用户的启用状态保留
        var merged: [SubscriptionSource] = []
        var used = Set<String>()
        for builtin in SubscriptionManager.builtInSources {
            if let existing = p.sources.first(where: { $0.url == builtin.url }) {
                var b = builtin
                b.enabled = existing.enabled
                b.nodeCount = existing.nodeCount
                b.skippedCount = existing.skippedCount
                b.lastFetched = existing.lastFetched
                b.lastError = existing.lastError
                merged.append(b)
            } else {
                merged.append(builtin)
            }
            used.insert(builtin.url)
        }
        for s in p.sources where !used.contains(s.url) && !s.builtIn {
            merged.append(s)
        }
        sources = merged
    }

    func persist() {
        let p = Persisted(nodes: Array(nodes.prefix(3000)),
                          sources: sources,
                          settings: settings,
                          selectedNodeID: selectedNodeID)
        if let data = try? JSONEncoder().encode(p) {
            try? data.write(to: storeURL)
        }
    }

    // MARK: - 派生数据

    var currentNode: Node? {
        guard let id = selectedNodeID else { return nil }
        return nodes.first { $0.key == id }
    }

    var filteredNodes: [Node] {
        var list = nodes
        if let f = protocolFilter {
            list = list.filter { $0.proto == f }
        }
        let q = searchText.trimmingCharacters(in: .whitespaces)
        if !q.isEmpty {
            list = list.filter {
                $0.displayName.localizedCaseInsensitiveContains(q)
                    || $0.addressText.localizedCaseInsensitiveContains(q)
                    || $0.source.localizedCaseInsensitiveContains(q)
            }
        }
        return list.sorted { a, b in
            let la = a.latency ?? Int.max
            let lb = b.latency ?? Int.max
            if la != lb { return la < lb }
            return a.displayName < b.displayName
        }
    }

    var aliveCount: Int { nodes.filter { $0.alive == true }.count }

    /// 真正可用的节点数（端到端验证通过）
    var usableCount: Int { nodes.filter { $0.isUsable }.count }

    /// 仅可用的节点（受搜索与协议筛选影响），延迟升序
    var usableNodes: [Node] { filteredNodes.filter { $0.isUsable } }

    /// 已测速的节点数
    var testedCount: Int { nodes.filter { $0.alive != nil }.count }

    /// 按可用性分组：真正可用的集中排在最前面，不可用的一律沉底。
    /// 组内保持 filteredNodes 的顺序（延迟升序）。
    var nodeGroups: NodeGroups {
        var usable: [Node] = [], reachable: [Node] = [], untested: [Node] = [], dead: [Node] = []
        for n in filteredNodes {
            if n.isUsable {
                usable.append(n)
            } else if n.alive == true {
                reachable.append(n)      // 端口通，但还没验证 / 验证失败
            } else if n.alive == false {
                dead.append(n)
            } else {
                untested.append(n)
            }
        }
        return NodeGroups(usable: usable, reachable: reachable, untested: untested, dead: dead)
    }

    var protocolCounts: [ProxyProtocol: Int] {
        var d: [ProxyProtocol: Int] = [:]
        for n in nodes { d[n.proto, default: 0] += 1 }
        return d
    }

    // MARK: - 订阅

    func refreshNodes() {
        guard !isFetching else { return }
        let enabled = sources.filter { $0.enabled }
        guard !enabled.isEmpty else {
            lastError = "没有启用的订阅源"
            return
        }
        isFetching = true
        lastError = nil
        LogStore.shared.log("开始抓取 \(enabled.count) 个订阅源…")

        Task {
            let summary = await SubscriptionManager.shared.fetchAll(enabled) { msg in
                LogStore.shared.log(msg, level: msg.hasPrefix("✗") ? .warn : .info)
            }
            await MainActor.run { self.applyFetch(summary) }
        }
    }

    private func applyFetch(_ summary: FetchSummary) {
        // 更新各源的统计
        var stats: [String: SubscriptionSource] = [:]
        for s in summary.sources { stats[s.url] = s }
        for i in sources.indices {
            guard let u = stats[sources[i].url] else { continue }
            sources[i].nodeCount = u.nodeCount
            sources[i].skippedCount = u.skippedCount
            sources[i].lastFetched = u.lastFetched
            sources[i].lastError = u.lastError
        }

        // 保留旧节点的延迟结果
        var oldLatency: [String: (Int?, Bool?, Date?)] = [:]
        for n in nodes { oldLatency[n.key] = (n.latency, n.alive, n.testedAt) }

        var merged: [Node] = []
        for var n in summary.nodes {
            if let old = oldLatency[n.key] {
                n.latency = old.0
                n.alive = old.1
                n.testedAt = old.2
            }
            merged.append(n)
        }
        nodes = merged

        isFetching = false
        LogStore.shared.log("抓取完成：\(merged.count) 个可用节点（跳过 \(summary.skippedNodes) 个不支持的协议），失败 \(summary.failedSources) 个源")

        if selectedNodeID == nil || !merged.contains(where: { $0.key == selectedNodeID }) {
            selectedNodeID = merged.first?.key
        }
        persist()
    }

    func discoverSources() {
        guard !isDiscovering else { return }
        isDiscovering = true
        LogStore.shared.log("正在从 GitHub 发现新的节点源…")

        Task {
            async let a = SubscriptionManager.shared.discoverFromAggregator(limit: 30)
            async let b = SubscriptionManager.shared.discoverFromGitHub()
            let found = await a + b
            await MainActor.run { self.applyDiscovery(found) }
        }
    }

    private func applyDiscovery(_ found: [SubscriptionSource]) {
        var added = 0
        let existing = Set(sources.map { $0.url })
        for var s in found where !existing.contains(s.url) {
            s.enabled = false
            sources.append(s)
            added += 1
        }
        isDiscovering = false
        LogStore.shared.log("发现完成：新增 \(added) 个候选源（默认未启用，可在订阅源页勾选）")
        persist()
    }

    func addSource(name: String, url: String) {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("http"), !sources.contains(where: { $0.url == trimmed }) else { return }
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        sources.append(SubscriptionSource(
            name: n.isEmpty ? (URL(string: trimmed)?.host ?? trimmed) : n,
            url: trimmed))
        persist()
    }

    func removeSource(_ s: SubscriptionSource) {
        guard !s.builtIn else { return }
        sources.removeAll { $0.url == s.url }
        persist()
    }

    func toggleSource(_ s: SubscriptionSource) {
        guard let idx = sources.firstIndex(where: { $0.url == s.url }) else { return }
        sources[idx].enabled.toggle()
        persist()
    }

    // MARK: - 测速 / 验证

    /// 第一阶段：TCP(+TLS) 握手测延迟；第二阶段：对可达节点做端到端验证。
    /// 只有验证通过的节点才会进入「可用」列表。
    func testAllLatencies() {
        guard !isTesting else { return }
        // 优先测还没测过的，其次重测最久没测的，避免永远只测列表前面那几个
        let ordered = filteredNodes.sorted { a, b in
            let ta = a.testedAt ?? .distantPast
            let tb = b.testedAt ?? .distantPast
            if ta != tb { return ta < tb }
            return a.displayName < b.displayName
        }
        let targets = Array(ordered.prefix(settings.maxLatencyTest))
        guard !targets.isEmpty else { return }

        isTesting = true
        LogStore.shared.log("开始测速 \(targets.count) 个节点…")

        Task { [weak self] in
            guard let self else { return }

            // ---- 阶段一：TCP 测速 ----
            await self.runInBatches(targets, size: 32) { node in
                let ms = await LatencyTester.measure(node)
                await MainActor.run { self.updateLatency(key: node.key, ms: ms) }
            }
            let aliveCount = await MainActor.run { self.nodes.filter { $0.alive == true }.count }
            LogStore.shared.log("测速完成：\(aliveCount) 个节点端口可达，开始端到端验证…")
            await MainActor.run { self.persist() }

            // ---- 阶段二：端到端验证（真正发一次 HTTP 请求）----
            let candidates = await MainActor.run {
                self.nodes
                    .filter { $0.alive == true }
                    .sorted { ($0.latency ?? Int.max) < ($1.latency ?? Int.max) }
                    .prefix(self.settings.maxLatencyTest)
            }
            await MainActor.run { self.isVerifying = true }
            await self.runInBatches(Array(candidates), size: 24) { node in
                let ok = await NodeVerifier.verify(node)
                await MainActor.run { self.updateVerified(key: node.key, ok: ok) }
            }

            await MainActor.run { self.finishTesting() }
        }
    }

    /// 分批并发执行，每批结束后回到主线程落盘一次（测速中途退出也不丢结果）
    private func runInBatches(_ items: [Node],
                              size: Int,
                              _ work: @escaping (Node) async -> Void) async {
        var index = 0
        while index < items.count {
            let batch = Array(items[index..<min(index + size, items.count)])
            await withTaskGroup(of: Void.self) { group in
                for node in batch {
                    group.addTask { await work(node) }
                }
            }
            index += size
            await MainActor.run { self.persist() }
        }
    }

    private func finishTesting() {
        isTesting = false
        isVerifying = false
        let usable = nodes.filter { $0.isUsable }
        LogStore.shared.log("验证完成：\(usable.count) 个节点真正可用")
        if settings.autoSelectFastest, !status.isConnected {
            selectedNodeID = usable.min(by: { ($0.latency ?? Int.max) < ($1.latency ?? Int.max) })?.key
        }
        persist()
    }

    func testOne(_ node: Node) {
        Task { [weak self] in
            guard let self else { return }
            let ms = await LatencyTester.measure(node)
            await MainActor.run { self.updateLatency(key: node.key, ms: ms) }
            guard ms != nil else { return }
            let ok = await NodeVerifier.verify(node)
            await MainActor.run {
                self.updateVerified(key: node.key, ok: ok)
                self.persist()
            }
        }
    }

    private func updateLatency(key: String, ms: Int?) {
        guard let idx = nodes.firstIndex(where: { $0.key == key }) else { return }
        nodes[idx].latency = ms
        nodes[idx].alive = (ms != nil)
        nodes[idx].testedAt = Date()
        if ms == nil {
            nodes[idx].verified = false
            nodes[idx].verifiedAt = Date()
        }
    }

    private func updateVerified(key: String, ok: Bool) {
        guard let idx = nodes.firstIndex(where: { $0.key == key }) else { return }
        nodes[idx].verified = ok
        nodes[idx].verifiedAt = Date()
    }

    // MARK: - 连接

    func toggle() {
        if status.isConnected || status.isBusy {
            disconnect()
        } else {
            guard let node = currentNode else {
                lastError = "请先选择一个节点"
                return
            }
            connect(to: node)
        }
    }

    func connect(to node: Node) {
        if status.isConnected || status.isBusy { disconnect() }

        selectedNodeID = node.key
        status = .connecting
        lastError = nil
        LogStore.shared.log("正在连接：\(node.displayName)  [\(node.proto.shortName) · \(node.transportText)]")

        server.node = node
        server.start(port: UInt16(settings.port)) { [weak self] result in
            DispatchQueue.main.async {
                guard let self else { return }
                switch result {
                case .failure(let e):
                    self.status = .failed(e.localizedDescription)
                    self.lastError = e.localizedDescription
                    LogStore.shared.log("✗ 本地代理启动失败：\(e.localizedDescription)", level: .error)
                case .success(let port):
                    LogStore.shared.log("本地代理已启动：127.0.0.1:\(port)（SOCKS5 + HTTP）")
                    if self.settings.setSystemProxy {
                        let r = self.systemProxy.enable(host: "127.0.0.1", port: Int(port))
                        if r.ok {
                            LogStore.shared.log(r.message)
                        } else {
                            LogStore.shared.log("系统代理未开启：\(r.message)", level: .warn)
                            self.lastError = "系统代理未开启：\(r.message)"
                        }
                    }
                    self.status = .connected
                    self.startTrafficTimer()
                }
            }
        }
    }

    func disconnect() {
        trafficTimer?.invalidate()
        trafficTimer = nil
        upSpeed = 0
        downSpeed = 0

        if settings.setSystemProxy {
            let r = systemProxy.restore()
            LogStore.shared.log(r.message, level: r.ok ? .info : .warn)
        }
        server.stop()
        status = .disconnected
        LogStore.shared.log("已断开连接")
    }

    private func startTrafficTimer() {
        trafficTimer?.invalidate()
        trafficTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            let t = self.server.takeTraffic()
            self.upSpeed = Double(t.up)
            self.downSpeed = Double(t.down)
            self.totalUp += t.up
            self.totalDown += t.down
            self.speedHistory.append(SpeedSample(up: Double(t.up), down: Double(t.down)))
            if self.speedHistory.count > 60 { self.speedHistory.removeFirst() }
        }
    }

    // MARK: - 日志

    func clearLogs() {
        LogStore.shared.clear()
        logs = []
    }

    func exportLogs() -> String {
        LogStore.shared.exportText()
    }
}
