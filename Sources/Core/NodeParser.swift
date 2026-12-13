import Foundation

/// 把订阅文本 / 分享链接解析成 Node。
///
/// 支持：ss://  vless://  trojan://  socks5://  socks://
/// 明确不支持（会被标记并跳过）：REALITY、Hysteria/Hysteria2、gRPC、xhttp、
/// XTLS flow、Shadowsocks 流式加密（aes-*-cfb / rc4-md5）、SIP003 plugin。
enum NodeParser {

    static let supportedSSCiphers: Set<String> = [
        "aes-256-gcm", "aes-128-gcm", "chacha20-ietf-poly1305"
    ]

    // MARK: - 订阅文本

    /// 解析一份订阅内容。整份内容可能是 base64，也可能是逐行 base64。
    static func parseSubscription(_ text: String, source: String) -> (nodes: [Node], skipped: Int) {
        var lines = text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        // 整份 base64
        if !lines.contains(where: { $0.contains("://") }),
           let decoded = base64Decode(lines.joined()), decoded.contains("://") {
            lines = decoded
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        }

        var nodes: [Node] = []
        var skipped = 0
        var seen = Set<String>()

        for line in lines {
            var candidate = line
            // 逐行 base64（常见于合并订阅）
            if !candidate.contains("://"), let decoded = base64Decode(candidate), decoded.contains("://") {
                candidate = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard candidate.contains("://") else { continue }

            switch parse(candidate, source: source) {
            case .success(let node):
                if seen.insert(node.key).inserted { nodes.append(node) }
            case .failure:
                skipped += 1
            case .none:
                break
            }
        }
        return (nodes, skipped)
    }

    // MARK: - 单条链接

    enum ParseResult {
        case success(Node)
        case failure(String)
    }

    static func parse(_ uri: String, source: String) -> ParseResult? {
        let trimmed = uri.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let schemeRange = trimmed.range(of: "://") else { return nil }
        let scheme = String(trimmed[trimmed.startIndex..<schemeRange.lowerBound]).lowercased()
        var rest = String(trimmed[schemeRange.upperBound...])

        // fragment -> 名称
        var name = ""
        if let hashIdx = rest.firstIndex(of: "#") {
            name = String(rest[rest.index(after: hashIdx)...])
            name = name.removingPercentEncoding ?? name
            rest = String(rest[rest.startIndex..<hashIdx])
        }

        // query
        var query: [String: String] = [:]
        if let qIdx = rest.firstIndex(of: "?") {
            let q = String(rest[rest.index(after: qIdx)...])
            rest = String(rest[rest.startIndex..<qIdx])
            for pair in q.split(separator: "&") {
                let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                guard let k = kv.first?.removingPercentEncoding?.lowercased() else { continue }
                let v = kv.count > 1 ? (String(kv[1]).removingPercentEncoding ?? String(kv[1])) : ""
                query[k] = v
            }
        }

        let displayName = name.trimmingCharacters(in: .whitespaces)

        switch scheme {
        case "ss":
            return parseShadowsocks(rest, name: displayName, query: query, source: source)
        case "vless":
            return parseVLESS(rest, name: displayName, query: query, source: source)
        case "trojan":
            return parseTrojan(rest, name: displayName, query: query, source: source)
        case "socks5", "socks":
            return parseSocks(rest, name: displayName, source: source)
        default:
            return nil   // http(s)/vmess/hysteria 等：直接忽略，不计入跳过
        }
    }

    // MARK: ss://

    private static func parseShadowsocks(_ rest: String, name: String, query: [String: String], source: String) -> ParseResult {
        // SIP003 plugin 不支持
        if let plugin = query["plugin"], !plugin.isEmpty {
            return .failure("SIP003 plugin 不支持")
        }

        let body = rest
        var userInfo: String
        var hostPort: String

        if let at = body.lastIndex(of: "@") {
            userInfo = String(body[body.startIndex..<at])
            hostPort = String(body[body.index(after: at)...])
        } else if let decoded = base64Decode(body), let at = decoded.lastIndex(of: "@") {
            // 旧格式：整体 base64
            userInfo = String(decoded[decoded.startIndex..<at])
            hostPort = String(decoded[decoded.index(after: at)...])
        } else {
            return .failure("ss 链接格式错误")
        }

        // userInfo 可能是 base64(method:password)
        if !userInfo.contains(":"), let decoded = base64Decode(userInfo), decoded.contains(":") {
            userInfo = decoded
        }
        guard let colon = userInfo.firstIndex(of: ":") else {
            return .failure("ss 缺少密码")
        }
        let cipher = String(userInfo[userInfo.startIndex..<colon]).lowercased()
        let password = String(userInfo[userInfo.index(after: colon)...])

        guard supportedSSCiphers.contains(cipher) else {
            return .failure("不支持的加密方式 \(cipher)")
        }
        guard let (host, port) = splitHostPort(hostPort) else {
            return .failure("ss 地址错误")
        }

        return .success(Node(
            key: "ss://\(host):\(port)#\(cipher)#\(stableHash(password))",
            proto: .shadowsocks,
            name: name,
            host: host,
            port: port,
            flag: extractFlag(name),
            source: source,
            cipher: cipher,
            password: password,
            uuid: nil,
            username: nil,
            tls: false,
            sni: nil,
            allowInsecure: false,
            transport: .tcp,
            wsPath: nil,
            wsHost: nil
        ))
    }

    // MARK: vless://

    private static func parseVLESS(_ rest: String, name: String, query: [String: String], source: String) -> ParseResult {
        guard let at = rest.lastIndex(of: "@") else { return .failure("vless 缺少 UUID") }
        let uuid = String(rest[rest.startIndex..<at])
        let hostPort = String(rest[rest.index(after: at)...])
        guard let (host, port) = splitHostPort(hostPort) else { return .failure("vless 地址错误") }

        let security = (query["security"] ?? "none").lowercased()
        if security == "reality" { return .failure("REALITY 需要 uTLS 指纹，不支持") }
        if security != "none" && security != "tls" { return .failure("不支持的安全层 \(security)") }

        if let flow = query["flow"], !flow.isEmpty {
            return .failure("不支持 XTLS flow (\(flow))")
        }

        let type = (query["type"] ?? "tcp").lowercased()
        let transport: TransportKind
        switch type {
        case "tcp": transport = .tcp
        case "ws": transport = .ws
        case "grpc", "xhttp", "httpupgrade", "h2", "http", "quic", "kcp":
            return .failure("不支持的传输层 \(type)")
        default:
            return .failure("未知的传输层 \(type)")
        }

        let tls = security == "tls"
        let sni = query["sni"] ?? query["peer"] ?? query["host"]
        let path = query["path"].flatMap { $0.isEmpty ? nil : $0 }
        let wsHost = query["host"]

        return .success(Node(
            key: "vless://\(uuid)@\(host):\(port)?\(type)\(tls ? "t" : "")\(sni ?? "")\(path ?? "")",
            proto: .vless,
            name: name,
            host: host,
            port: port,
            flag: extractFlag(name),
            source: source,
            cipher: nil,
            password: nil,
            uuid: uuid,
            username: nil,
            tls: tls,
            sni: sni,
            allowInsecure: isTrue(query["allowinsecure"]) || isTrue(query["insecure"]) || isTrue(query["skip-cert-verify"]),
            transport: transport,
            wsPath: path ?? (transport == .ws ? "/" : nil),
            wsHost: wsHost
        ))
    }

    // MARK: trojan://

    private static func parseTrojan(_ rest: String, name: String, query: [String: String], source: String) -> ParseResult {
        guard let at = rest.lastIndex(of: "@") else { return .failure("trojan 缺少密码") }
        let password = String(rest[rest.startIndex..<at])
            .removingPercentEncoding ?? String(rest[rest.startIndex..<at])
        let hostPort = String(rest[rest.index(after: at)...])
        guard let (host, port) = splitHostPort(hostPort) else { return .failure("trojan 地址错误") }

        let security = (query["security"] ?? "tls").lowercased()
        if security == "reality" { return .failure("REALITY 不支持") }

        let type = (query["type"] ?? "tcp").lowercased()
        let transport: TransportKind
        switch type {
        case "tcp": transport = .tcp
        case "ws": transport = .ws
        case "grpc", "xhttp", "httpupgrade", "h2", "http":
            return .failure("不支持的传输层 \(type)")
        default:
            return .failure("未知的传输层 \(type)")
        }

        let sni = query["sni"] ?? query["peer"] ?? query["host"]
        let path = query["path"].flatMap { $0.isEmpty ? nil : $0 }

        return .success(Node(
            key: "trojan://\(host):\(port)?\(type)\(sni ?? "")\(path ?? "")#\(stableHash(password))",
            proto: .trojan,
            name: name,
            host: host,
            port: port,
            flag: extractFlag(name),
            source: source,
            cipher: nil,
            password: password,
            uuid: nil,
            username: nil,
            tls: security != "none",
            sni: sni,
            allowInsecure: isTrue(query["allowinsecure"]) || isTrue(query["insecure"]) || isTrue(query["skip-cert-verify"]),
            transport: transport,
            wsPath: path ?? (transport == .ws ? "/" : nil),
            wsHost: query["host"]
        ))
    }

    // MARK: socks5://

    private static func parseSocks(_ rest: String, name: String, source: String) -> ParseResult {
        var body = rest
        if !body.contains(":"), let decoded = base64Decode(body) { body = decoded }

        // socks5://user:pass@host:port
        var username: String?
        var password: String?
        if let at = body.lastIndex(of: "@") {
            let userInfo = String(body[body.startIndex..<at])
            body = String(body[body.index(after: at)...])
            if let colon = userInfo.firstIndex(of: ":") {
                let u = String(userInfo[userInfo.startIndex..<colon])
                let p = String(userInfo[userInfo.index(after: colon)...])
                username = u.removingPercentEncoding ?? u
                password = p.removingPercentEncoding ?? p
            } else {
                username = userInfo.removingPercentEncoding ?? userInfo
            }
        }
        guard let (host, port) = splitHostPort(body) else { return .failure("socks 地址错误") }

        return .success(Node(
            key: "socks5://\(username ?? "")@\(host):\(port)",
            proto: .socks5,
            name: name,
            host: host,
            port: port,
            flag: extractFlag(name),
            source: source,
            cipher: nil,
            password: password,
            uuid: nil,
            username: username,
            tls: false,
            sni: nil,
            allowInsecure: false,
            transport: .tcp,
            wsPath: nil,
            wsHost: nil
        ))
    }

    // MARK: - 工具

    static func splitHostPort(_ s: String) -> (String, Int)? {
        var str = s.trimmingCharacters(in: .whitespaces)
        if str.hasSuffix("/") { str.removeLast() }

        if str.hasPrefix("[") {
            // IPv6: [::1]:443
            guard let close = str.firstIndex(of: "]") else { return nil }
            let host = String(str[str.index(after: str.startIndex)..<close])
            let after = str[str.index(after: close)...]
            guard after.hasPrefix(":"), let port = Int(after.dropFirst()), port > 0, port < 65536 else { return nil }
            return (host, port)
        }

        guard let colon = str.lastIndex(of: ":") else { return nil }
        let host = String(str[str.startIndex..<colon])
        guard let port = Int(str[str.index(after: colon)...]), port > 0, port < 65536 else { return nil }
        guard !host.isEmpty else { return nil }
        return (host, port)
    }

    static func base64Decode(_ s: String) -> String? {
        var str = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !str.isEmpty, str.count % 4 != 1 else { return nil }
        str = str.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        str += String(repeating: "=", count: (4 - str.count % 4) % 4)
        guard let data = Data(base64Encoded: str, options: [.ignoreUnknownCharacters]) else { return nil }
        let text = String(data: data, encoding: .utf8) ?? ""
        return text.isEmpty ? nil : text
    }

    private static func isTrue(_ v: String?) -> Bool {
        guard let v = v?.lowercased() else { return false }
        return v == "1" || v == "true" || v == "yes"
    }

    /// 跨进程稳定的哈希（Swift 的 hashValue 每次启动都不同，不能用来做去重键）
    static func stableHash(_ s: String) -> UInt64 {
        var h: UInt64 = 0xcbf29ce484222325
        for b in s.utf8 {
            h ^= UInt64(b)
            h = h &* 0x100000001b3
        }
        return h
    }

    /// 只提取节点名里已经存在的旗帜 emoji（不做任何地区推断）
    static func extractFlag(_ name: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: "[\\U0001F1E6-\\U0001F1FF]{2}") else { return "" }
        let range = NSRange(name.startIndex..<name.endIndex, in: name)
        guard let m = regex.firstMatch(in: name, range: range), let r = Range(m.range, in: name) else { return "" }
        return String(name[r])
    }
}
