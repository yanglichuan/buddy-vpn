import Foundation
import Network

/// 命令行自检：真实走一遍「抓取订阅 → 测速 → 起本地代理 → 通过代理发请求」。
/// 用来验证内核（Shadowsocks / VLESS / Trojan / SOCKS5 / HTTP）是否真的能用。
enum SelfTest {

    /// 对本机 state.json 里已抓取的节点做端到端验证，列出真正能用的。
    /// 用法：BuddyVPN --verify [数量]
    static func verifySavedNodes(limit: Int = 300) async -> Int32 {
        print("══════════════════════════════════════════════")
        print("  端到端验证（真正通过节点发一次 HTTP 请求）")
        print("══════════════════════════════════════════════")

        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("BuddyVPN", isDirectory: true)
        let url = dir.appendingPathComponent("state.json")
        guard let data = try? Data(contentsOf: url),
              let saved = try? JSONDecoder().decode(AppState.Persisted.self, from: data) else {
            print("✗ 读不到已保存的节点（先在应用里点「抓取节点」）：\(url.path)")
            return 1
        }

        let targets = Array(saved.nodes.filter { $0.alive != false }.prefix(limit))
        guard !targets.isEmpty else {
            print("✗ 没有待验证的节点")
            return 1
        }
        print("待验证 \(targets.count) 个节点（库内共 \(saved.nodes.count) 个）\n")

        var usable: [Node] = []
        var done = 0
        let batchSize = 24
        var index = 0
        while index < targets.count {
            let batch = Array(targets[index..<min(index + batchSize, targets.count)])
            await withTaskGroup(of: (Node, Bool).self) { group in
                for node in batch {
                    group.addTask { (node, await NodeVerifier.verify(node)) }
                }
                for await (node, ok) in group {
                    done += 1
                    if ok { usable.append(node) }
                    if done % 24 == 0 {
                        print("  …已验证 \(done)/\(targets.count)，可用 \(usable.count)")
                    }
                }
            }
            index += batchSize
        }

        usable.sort { ($0.latency ?? Int.max) < ($1.latency ?? Int.max) }
        print("\n真正可用：\(usable.count) / \(targets.count)")
        for n in usable.prefix(25) {
            let ms = n.latency.map { "\($0)ms" } ?? "—"
            print("  ✓ \(ms.padding(toLength: 7, withPad: " ", startingAt: 0)) \(n.proto.shortName.padding(toLength: 7, withPad: " ", startingAt: 0)) \(n.displayName)  [\(n.host):\(n.port)]")
        }
        return usable.isEmpty ? 1 : 0
    }

    /// 跨并发传递结果用的小盒子（避免「并发闭包里修改被捕获的 var」）
    final class ResultBox {
        var nodes: [Node] = []
        var skipped = 0
        var exitCode: Int32 = 1
    }

    static func run() -> Int32 {
        print("══════════════════════════════════════════════")
        print("  BuddyVPN 自检")
        print("══════════════════════════════════════════════")

        // 1. 抓取
        print("\n[1/4] 抓取内置订阅源…")
        let sem = DispatchSemaphore(value: 0)
        let box = ResultBox()
        Task {
            let summary = await SubscriptionManager.shared.fetchAll(SubscriptionManager.builtInSources) { msg in
                print("      \(msg)")
            }
            box.nodes = summary.nodes
            box.skipped = summary.skippedNodes
            sem.signal()
        }
        sem.wait()

        let nodes = box.nodes
        let skipped = box.skipped

        guard !nodes.isEmpty else {
            print("✗ 没有抓到任何节点")
            return 1
        }
        print("      共 \(nodes.count) 个可用节点，跳过 \(skipped) 个不支持的协议")

        // 2. 测速
        print("\n[2/4] 测速（并发 24）…")
        let targets = Array(nodes.prefix(160))
        let results = testLatency(targets)
        let alive = results.filter { $0.1 != nil }
        print("      \(alive.count)/\(targets.count) 个节点可达")

        guard !alive.isEmpty else {
            print("✗ 没有可达节点")
            return 1
        }

        // 3. 每种协议挑若干最快的节点，逐个验证
        print("\n[3/4] 逐协议端到端验证…")
        var candidates: [ProxyProtocol: [(Node, Int)]] = [:]
        for (node, ms) in alive {
            guard let ms else { continue }
            candidates[node.proto, default: []].append((node, ms))
        }
        for k in candidates.keys {
            candidates[k]?.sort { $0.1 < $1.1 }
        }

        var successCount = 0
        for proto in ProxyProtocol.allCases {
            guard let list = candidates[proto], !list.isEmpty else { continue }
            print("\n  ── \(proto.displayName)（候选 \(list.count) 个，取延迟最低的前 6 个）")

            var passed = false
            for (i, entry) in list.prefix(8).enumerated() {
                let (node, ms) = entry
                let r = verify(node: node, verbose: i == 0, portIndex: i)
                let head = "     \(r.ok ? "✓" : "·") #\(i + 1) \(node.displayName) [\(node.transportText)] \(ms)ms"
                print("\(head)\n        \(r.detail)")
                if r.ok { passed = true; break }
            }
            if passed { successCount += 1 } else { print("     ✗ \(proto.displayName) 前 8 个候选均未通过") }
        }

        // 4. 汇总
        print("\n[4/4] 汇总")
        print("      候选协议：\(candidates.keys.map { $0.shortName }.sorted().joined(separator: " / "))")
        print("      端到端通过：\(successCount)/\(candidates.count)")
        print("══════════════════════════════════════════════")
        return successCount > 0 ? 0 : 1
    }

    /// 对接本机 sing-box 服务端，逐协议验证实现是否正确。
    /// 用法：先起 sing-box（VLESS/Trojan/SS inbound）+ 本机 HTTP 服务，再跑 --protocheck
    static func protoCheck() -> Int32 {
        let targetHost = "127.0.0.1"
        let targetPort = 9999

        let uuid = "b831381d-6324-4d53-ad4f-8cda48b30811"
        let password = "buddy-test-password"

        func node(_ proto: ProxyProtocol, port: Int, ws: Bool, tls: Bool, cipher: String? = nil) -> Node {
            Node(key: "\(proto.rawValue)-ws\(ws)-tls\(tls)-\(port)",
                 proto: proto,
                 name: "\(proto.shortName) \(ws ? "WS" : "TCP")\(tls ? "+TLS" : "") :\(port)",
                 host: "127.0.0.1",
                 port: port,
                 flag: "",
                 source: "local sing-box",
                 cipher: cipher,
                 password: proto == .vless ? nil : password,
                 uuid: proto == .vless ? uuid : nil,
                 username: nil,
                 tls: tls,
                 sni: tls ? "localhost" : nil,
                 allowInsecure: tls,
                 transport: ws ? .ws : .tcp,
                 wsPath: ws ? "/ws" : nil,
                 wsHost: ws ? "localhost" : nil)
        }

        let cases: [Node] = [
            node(.shadowsocks, port: 10003, ws: false, tls: false, cipher: "aes-256-gcm"),
            node(.shadowsocks, port: 10005, ws: false, tls: false, cipher: "chacha20-ietf-poly1305"),
            node(.vless, port: 10001, ws: true, tls: false),
            node(.vless, port: 10004, ws: false, tls: false),
            node(.trojan, port: 10002, ws: true, tls: true),
            node(.trojan, port: 10006, ws: false, tls: true)
        ]

        print("══════════════════════════════════════════════")
        print("  协议实现验证（对接本机 sing-box）")
        print("  目标：\(targetHost):\(targetPort)")
        print("══════════════════════════════════════════════")

        var passed = 0
        for (i, n) in cases.enumerated() {
            let port: UInt16 = 18400 + UInt16(i)
            let server = ProxyServer()
            server.node = n

            let startSem = DispatchSemaphore(value: 0)
            var started = false
            server.start(port: port) { result in
                if case .success = result { started = true }
                startSem.signal()
            }
            startSem.wait()

            guard started else {
                print("  ✗ \(n.name)：本地代理启动失败")
                continue
            }

            let socks = socks5Request(host: targetHost, port: targetPort, proxyPort: port)
            let connect = httpConnectTest(targetHost: targetHost, targetPort: targetPort, proxyPort: port)
            let plain = httpPlainTest(targetHost: targetHost, targetPort: targetPort, proxyPort: port)

            let ok = socks.ok && connect.ok && plain.ok
            if ok { passed += 1 }

            print("  \(ok ? "✓" : "✗") \(n.name)")
            print("      SOCKS5  \(socks.ok ? "✓" : "✗") \(socks.detail)")
            print("      CONNECT \(connect.ok ? "✓" : "✗") \(connect.detail)")
            print("      HTTP    \(plain.ok ? "✓" : "✗") \(plain.detail)")

            server.stop()
            Thread.sleep(forTimeInterval: 0.3)
        }

        print("══════════════════════════════════════════════")
        print("  通过：\(passed)/\(cases.count)")
        return passed == cases.count ? 0 : 1
    }

    /// 持续读取直到响应头完整、连接关闭或达到上限，返回累积文本
    private static func readAll(reader: BufferedReader, maxReads: Int = 20,
                                completion: @escaping (String) -> Void) {
        var acc = Data()

        func step(_ n: Int) {
            reader.readSome { r in
                switch r {
                case .failure:
                    completion(String(data: acc, encoding: .utf8) ?? "")
                case .success(let d):
                    acc.append(d)
                    let text = String(data: acc, encoding: .utf8) ?? ""
                    let headersDone = text.contains("\r\n\r\n")
                    if n >= maxReads || (headersDone && n >= 1) {
                        completion(text)
                    } else {
                        step(n + 1)
                    }
                }
            }
        }
        step(0)
    }

    /// 手工发 CONNECT，验证本地 HTTP 代理的隧道能力
    private static func httpConnectTest(targetHost: String, targetPort: Int,
                                        proxyPort: UInt16) -> (ok: Bool, detail: String) {
        let queue = DispatchQueue(label: "protocheck.connect")
        let sem = DispatchSemaphore(value: 0)
        var ok = false
        var detail = "无响应"

        Dialer.connect(host: "127.0.0.1", port: Int(proxyPort), tls: false, sni: nil,
                       allowInsecure: false, queue: queue, timeout: 8) { result in
            switch result {
            case .failure(let e):
                detail = e.localizedDescription
                sem.signal()
            case .success(let stream):
                let reader = BufferedReader(stream)
                let req = "CONNECT \(targetHost):\(targetPort) HTTP/1.1\r\nHost: \(targetHost):\(targetPort)\r\n\r\n"
                stream.send(Data(req.utf8)) { e1 in
                    if let e1 { detail = e1.localizedDescription; sem.signal(); return }
                    reader.readHeaderBlock { r1 in
                        switch r1 {
                        case .failure(let e):
                            detail = e.localizedDescription
                            sem.signal()
                        case .success(let d):
                            let head = String(data: d, encoding: .utf8) ?? ""
                            guard head.contains("200") else {
                                detail = head.components(separatedBy: "\r\n").first ?? "非 200"
                                stream.cancel(); sem.signal(); return
                            }
                            let get = "GET / HTTP/1.1\r\nHost: \(targetHost):\(targetPort)\r\nConnection: close\r\n\r\n"
                            stream.send(Data(get.utf8)) { e2 in
                                if let e2 { detail = e2.localizedDescription; sem.signal(); return }
                                readAll(reader: reader) { text in
                                    ok = text.hasPrefix("HTTP/1.")
                                    let first = text.components(separatedBy: "\r\n").first ?? ""
                                    detail = ok ? "\(first) · \(text.count)B" : "响应异常（\(text.count)B）"
                                    stream.cancel()
                                    sem.signal()
                                }
                            }
                        }
                    }
                }
            }
        }
        _ = sem.wait(timeout: .now() + 25)
        return (ok, detail)
    }

    /// 手工发绝对 URI 的普通 HTTP 请求，验证 origin-form 改写
    private static func httpPlainTest(targetHost: String, targetPort: Int,
                                      proxyPort: UInt16) -> (ok: Bool, detail: String) {
        let queue = DispatchQueue(label: "protocheck.plain")
        let sem = DispatchSemaphore(value: 0)
        var ok = false
        var detail = "无响应"

        Dialer.connect(host: "127.0.0.1", port: Int(proxyPort), tls: false, sni: nil,
                       allowInsecure: false, queue: queue, timeout: 8) { result in
            switch result {
            case .failure(let e):
                detail = e.localizedDescription
                sem.signal()
            case .success(let stream):
                let reader = BufferedReader(stream)
                let req = "GET http://\(targetHost):\(targetPort)/ HTTP/1.1\r\nHost: \(targetHost):\(targetPort)\r\nConnection: close\r\n\r\n"
                stream.send(Data(req.utf8)) { e1 in
                    if let e1 { detail = e1.localizedDescription; sem.signal(); return }
                    readAll(reader: reader) { text in
                        ok = text.hasPrefix("HTTP/1.")
                        let first = text.components(separatedBy: "\r\n").first ?? ""
                        detail = ok ? "\(first) · \(text.count)B" : "响应异常（\(text.count)B）"
                        stream.cancel()
                        sem.signal()
                    }
                }
            }
        }
        _ = sem.wait(timeout: .now() + 25)
        return (ok, detail)
    }

    /// 输出密钥派生结果，和 Python 参考实现逐字节比对（验证 EVP_BytesToKey + HKDF-SHA1）
    static func cryptoCheck() {
        let password = "test-password-123"
        let master = ShadowsocksStream.deriveMasterKey(password: password, keyLen: 32)
        let salt = Data(repeating: 0x41, count: 32)
        let subkey = ShadowsocksStream.hkdfSHA1(key: master, salt: salt,
                                                info: Data("ss-subkey".utf8), length: 48)
        print("master=\(master.hexString)")
        print("subkey=\(subkey.hexString)")
    }

    // MARK: - 测速

    private static func testLatency(_ nodes: [Node]) -> [(Node, Int?)] {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 24
        let lock = NSLock()
        var results: [(Node, Int?)] = []

        for node in nodes {
            queue.addOperation {
                let s = DispatchSemaphore(value: 0)
                var ms: Int?
                LatencyTester.test(node, timeout: 5) { r in
                    ms = r
                    s.signal()
                }
                s.wait()
                lock.lock()
                results.append((node, ms))
                lock.unlock()
            }
        }
        queue.waitUntilAllOperationsAreFinished()
        return results
    }

    // MARK: - 端到端验证

    private static func verify(node: Node, verbose: Bool, portIndex: Int) -> (ok: Bool, detail: String) {
        // 每个候选用独立端口，避免上一个监听器还没完全释放
        let port: UInt16 = 18200 + UInt16(portIndex)
        let server = ProxyServer()
        server.node = node
        if verbose {
            server.onLog = { print("       · \($0)") }
        }

        let startSem = DispatchSemaphore(value: 0)
        var started = false
        var startError = ""
        server.start(port: port) { result in
            switch result {
            case .success: started = true
            case .failure(let e): startError = e.localizedDescription
            }
            startSem.signal()
        }
        startSem.wait()

        guard started else { return (false, "本地代理启动失败：\(startError)") }
        defer {
            server.stop()
            Thread.sleep(forTimeInterval: 0.35)
        }

        // A) HTTP 代理 + CONNECT（HTTPS）
        let https = httpRequest(url: URL(string: "https://example.com/")!, proxyPort: port)
        // B) HTTP 代理 + 普通 HTTP（需要改写成 origin-form）
        let plain = httpRequest(url: URL(string: "http://example.com/")!, proxyPort: port)
        // C) SOCKS5
        let socks = socks5Request(host: "example.com", port: 80, proxyPort: port)

        var parts: [String] = []
        parts.append("CONNECT \(https.ok ? "✓" : "✗ \(https.detail)")")
        parts.append("HTTP \(plain.ok ? "✓" : "✗ \(plain.detail)")")
        parts.append("SOCKS5 \(socks.ok ? "✓" : "✗ \(socks.detail)")")

        let ok = https.ok || plain.ok || socks.ok
        return (ok, parts.joined(separator: "  |  "))
    }

    private static func httpRequest(url: URL, proxyPort: UInt16) -> (ok: Bool, detail: String) {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 20
        cfg.connectionProxyDictionary = [
            kCFNetworkProxiesHTTPEnable as AnyHashable: 1,
            kCFNetworkProxiesHTTPProxy as AnyHashable: "127.0.0.1",
            kCFNetworkProxiesHTTPPort as AnyHashable: Int(proxyPort),
            kCFNetworkProxiesHTTPSEnable as AnyHashable: 1,
            kCFNetworkProxiesHTTPSProxy as AnyHashable: "127.0.0.1",
            kCFNetworkProxiesHTTPSPort as AnyHashable: Int(proxyPort)
        ]
        let session = URLSession(configuration: cfg)
        let sem = DispatchSemaphore(value: 0)
        var ok = false
        var detail = "无响应"

        let task = session.dataTask(with: url) { data, resp, err in
            if let http = resp as? HTTPURLResponse {
                ok = (200..<400).contains(http.statusCode)
                detail = "HTTP \(http.statusCode) · \(data?.count ?? 0)B"
            } else if let err {
                detail = err.localizedDescription
            }
            sem.signal()
        }
        task.resume()
        _ = sem.wait(timeout: .now() + 25)
        return (ok, detail)
    }

    /// 手工走一遍 SOCKS5 握手，验证本地 SOCKS5 服务端
    private static func socks5Request(host: String, port: Int, proxyPort: UInt16) -> (ok: Bool, detail: String) {
        let queue = DispatchQueue(label: "selftest.socks")
        let sem = DispatchSemaphore(value: 0)
        var ok = false
        var detail = "无响应"

        Dialer.connect(host: "127.0.0.1", port: Int(proxyPort), tls: false, sni: nil,
                       allowInsecure: false, queue: queue, timeout: 8) { result in
            switch result {
            case .failure(let e):
                detail = e.localizedDescription
                sem.signal()
            case .success(let stream):
                let reader = BufferedReader(stream)
                stream.send(Data([0x05, 0x01, 0x00])) { e1 in
                    if let e1 { detail = e1.localizedDescription; sem.signal(); return }
                    reader.readExactly(2) { r1 in
                        guard case .success(let d1) = r1, [UInt8](d1) == [0x05, 0x00] else {
                            detail = "握手失败"
                            sem.signal()
                            return
                        }
                        var req = Data([0x05, 0x01, 0x00])
                        req.append(AddressCodec.encode(host: host, port: port))
                        stream.send(req) { e2 in
                            if let e2 { detail = e2.localizedDescription; sem.signal(); return }
                            reader.readExactly(4) { r2 in
                                guard case .success(let d2) = r2 else {
                                    detail = "连接应答失败"
                                    sem.signal()
                                    return
                                }
                                let h = [UInt8](d2)
                                guard h.count == 4, h[1] == 0x00 else {
                                    detail = "代理拒绝（rep=\(h.count > 1 ? h[1] : 0)）"
                                    sem.signal()
                                    return
                                }
                                let rest = h[3] == 0x01 ? 6 : (h[3] == 0x04 ? 18 : 1)
                                reader.readExactly(rest) { _ in
                                    let get = "GET / HTTP/1.1\r\nHost: \(host)\r\nConnection: close\r\n\r\n"
                                    stream.send(Data(get.utf8)) { e3 in
                                        if let e3 { detail = e3.localizedDescription; sem.signal(); return }
                                        readAll(reader: reader) { text in
                                            ok = text.hasPrefix("HTTP/1.")
                                            let first = text.components(separatedBy: "\r\n").first ?? ""
                                            detail = ok ? "\(first) · \(text.count)B" : "响应异常（\(text.count)B）"
                                            stream.cancel()
                                            sem.signal()
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        _ = sem.wait(timeout: .now() + 30)
        return (ok, detail)
    }
}
