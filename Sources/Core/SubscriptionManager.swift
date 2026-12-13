import Foundation

/// 订阅抓取 + GitHub 节点源发现
final class SubscriptionManager {

    static let shared = SubscriptionManager()

    /// 内置源：均为 GitHub 公开仓库的 raw 文件（已实测可访问）
    static let builtInSources: [SubscriptionSource] = [
        SubscriptionSource(
            name: "free-nodes / v2rayfree",
            url: "https://raw.githubusercontent.com/free-nodes/v2rayfree/main/sub",
            builtIn: true),
        SubscriptionSource(
            name: "Barabama / clashnode",
            url: "https://raw.githubusercontent.com/Barabama/FreeNodes/main/nodes/clashnode.txt",
            builtIn: true),
        SubscriptionSource(
            name: "Barabama / clashmeta",
            url: "https://raw.githubusercontent.com/Barabama/FreeNodes/main/nodes/clashmeta.txt",
            builtIn: true),
        SubscriptionSource(
            name: "snakem982 / proxypool",
            url: "https://raw.githubusercontent.com/snakem982/proxypool/main/source/v2ray-2.txt",
            builtIn: true),
        SubscriptionSource(
            name: "Pawdroid / Free-servers",
            url: "https://raw.githubusercontent.com/Pawdroid/Free-servers/main/sub",
            builtIn: true),
        SubscriptionSource(
            name: "zhuhaiuk / free-nodes",
            url: "https://raw.githubusercontent.com/zhuhaiuk/free-nodes/main/nodes.txt",
            builtIn: true)
    ]

    /// 聚合站：一个文件里列了几百个订阅地址，用来做「发现新源」
    static let aggregatorURL = "https://raw.githubusercontent.com/mermeroo/V2RAY-CLASH-BASE64-Subscription.Links/main/SUB%20LINKS"

    private let session: URLSession

    private init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 20
        cfg.timeoutIntervalForResource = 40
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: cfg)
    }

    // MARK: - 抓取

    func fetchAll(_ sources: [SubscriptionSource],
                  onProgress: @escaping @Sendable (String) -> Void) async -> FetchSummary {
        var all: [Node] = []
        var seen = Set<String>()
        var updatedSources: [SubscriptionSource] = []
        var fetched = 0
        var failed = 0
        var skippedTotal = 0

        await withTaskGroup(of: (SubscriptionSource, [Node], Int, String?).self) { group in
            for s in sources where s.enabled {
                group.addTask { [weak self] in
                    guard let self else { return (s, [], 0, "内部错误") }
                    return await self.fetchOne(s)
                }
            }
            for await (source, nodes, skipped, error) in group {
                updatedSources.append(source)
                if let error {
                    failed += 1
                    onProgress("✗ \(source.name)：\(error)")
                } else {
                    fetched += 1
                    onProgress("✓ \(source.name)：\(nodes.count) 个节点")
                }
                skippedTotal += skipped
                for n in nodes where seen.insert(n.key).inserted {
                    all.append(n)
                }
            }
        }

        return FetchSummary(nodes: all,
                            sources: updatedSources,
                            fetchedSources: fetched,
                            failedSources: failed,
                            skippedNodes: skippedTotal)
    }

    func fetchOne(_ source: SubscriptionSource) async -> (SubscriptionSource, [Node], Int, String?) {
        var updated = source
        guard let url = URL(string: source.url) else {
            updated.lastError = "URL 无效"
            return (updated, [], 0, "URL 无效")
        }
        var req = URLRequest(url: url)
        req.setValue("BuddyVPN/1.0 (macOS)", forHTTPHeaderField: "User-Agent")

        do {
            let (data, resp) = try await session.data(for: req)
            if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                updated.lastError = "HTTP \(http.statusCode)"
                return (updated, [], 0, "HTTP \(http.statusCode)")
            }
            guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
                updated.lastError = "无法解码"
                return (updated, [], 0, "无法解码")
            }
            let result = NodeParser.parseSubscription(text, source: source.name)
            updated.nodeCount = result.nodes.count
            updated.skippedCount = result.skipped
            updated.lastFetched = Date()
            updated.lastError = nil
            return (updated, result.nodes, result.skipped, nil)
        } catch {
            let msg = (error as NSError).localizedDescription
            updated.lastError = msg
            return (updated, [], 0, msg)
        }
    }

    // MARK: - 发现：从聚合站

    /// 从公开的聚合清单里拉出候选订阅地址
    func discoverFromAggregator(limit: Int = 40) async -> [SubscriptionSource] {
        guard let url = URL(string: Self.aggregatorURL) else { return [] }
        var req = URLRequest(url: url)
        req.setValue("BuddyVPN/1.0 (macOS)", forHTTPHeaderField: "User-Agent")
        guard let (data, _) = try? await session.data(for: req),
              let text = String(data: data, encoding: .utf8) else { return [] }

        var urls: [String] = []
        var seen = Set<String>()
        for line in text.components(separatedBy: .newlines) {
            let l = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard l.hasPrefix("http"), seen.insert(l).inserted else { continue }
            urls.append(l)
        }

        // 优先挑 raw.githubusercontent.com 的纯文本订阅
        let ranked = urls.sorted { a, b in
            score(a) > score(b)
        }
        return ranked.prefix(limit).map { url in
            SubscriptionSource(name: prettyName(for: url), url: url, enabled: false, builtIn: false)
        }
    }

    private func score(_ url: String) -> Int {
        var s = 0
        if url.contains("raw.githubusercontent.com") { s += 5 }
        if url.hasSuffix(".txt") || url.hasSuffix("sub") || url.contains("/sub") { s += 3 }
        if url.contains("clash") || url.contains("v2ray") || url.contains("node") { s += 2 }
        if url.contains("refs/heads") { s -= 1 }
        return s
    }

    private func prettyName(for url: String) -> String {
        // https://raw.githubusercontent.com/owner/repo/branch/path
        let parts = url.components(separatedBy: "/")
        if url.contains("raw.githubusercontent.com"), parts.count > 5 {
            let owner = parts[3]
            let repo = parts[4]
            let file = parts.last ?? ""
            return "\(owner)/\(repo) · \(file)"
        }
        return url.replacingOccurrences(of: "https://", with: "")
    }

    // MARK: - 发现：从 GitHub 搜索

    /// 用 GitHub 搜索 API 找「免费节点」仓库，再列出其中像订阅的文件。
    /// 未登录状态下：搜索 10 次/分钟，核心 API 60 次/小时，所以限制仓库数量。
    func discoverFromGitHub(query: String = "免费节点 v2ray", maxRepos: Int = 6) async -> [SubscriptionSource] {
        var comps = URLComponents(string: "https://api.github.com/search/repositories")!
        comps.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "sort", value: "updated"),
            URLQueryItem(name: "order", value: "desc"),
            URLQueryItem(name: "per_page", value: "10")
        ]
        var req = URLRequest(url: comps.url!)
        req.setValue("BuddyVPN/1.0 (macOS)", forHTTPHeaderField: "User-Agent")
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")

        guard let (data, _) = try? await session.data(for: req),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = json["items"] as? [[String: Any]] else { return [] }

        var results: [SubscriptionSource] = []

        for repo in items.prefix(maxRepos) {
            guard let full = repo["full_name"] as? String,
                  let branch = repo["default_branch"] as? String else { continue }

            let treeURL = "https://api.github.com/repos/\(full)/git/trees/\(branch)?recursive=1"
            guard let u = URL(string: treeURL) else { continue }
            var r = URLRequest(url: u)
            r.setValue("BuddyVPN/1.0 (macOS)", forHTTPHeaderField: "User-Agent")
            guard let (d, _) = try? await session.data(for: r),
                  let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                  let tree = j["tree"] as? [[String: Any]] else { continue }

            for t in tree {
                guard let path = t["path"] as? String, t["type"] as? String == "blob" else { continue }
                let size = t["size"] as? Int ?? 0
                guard size > 800, size < 3_000_000 else { continue }
                guard looksLikeSubscription(path) else { continue }

                let raw = "https://raw.githubusercontent.com/\(full)/\(branch)/\(path)"
                results.append(SubscriptionSource(
                    name: "\(full) · \(path.components(separatedBy: "/").last ?? path)",
                    url: raw, enabled: false, builtIn: false))
                if results.count >= 60 { return results }
            }
        }
        return results
    }

    private func looksLikeSubscription(_ path: String) -> Bool {
        let lower = path.lowercased()
        // 排除文档、教程、脚本
        let bad = ["readme", "docs/", "tutorial", "license", "workflow", ".github/", "script", "image", "logo", "screenshot"]
        if bad.contains(where: { lower.contains($0) }) { return false }

        let goodExt = [".txt", ".yaml", ".yml", ".json", ".conf", ".sub", ".list"]
        let hasGoodExt = goodExt.contains { lower.hasSuffix($0) }
        let noExt = !lower.components(separatedBy: "/").last!.contains(".")

        let hints = ["sub", "node", "v2ray", "clash", "free", "all", "vmess", "trojan", "proxy"]
        let hasHint = hints.contains { lower.contains($0) }

        return hasHint && (hasGoodExt || noExt)
    }
}
