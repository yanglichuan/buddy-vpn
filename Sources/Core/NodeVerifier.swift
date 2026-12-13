import Foundation

/// 端到端验证：真正通过节点建立隧道并完成一次 HTTP 请求。
/// TCP 握手成功只说明端口开着，免费节点里大量「端口通但协议/密码/路径已失效」，
/// 只有端到端跑通一次真实请求才算「可用」。
enum NodeVerifier {

    private static let queue = DispatchQueue(label: "buddyvpn.verify",
                                             qos: .utility,
                                             attributes: .concurrent)

    /// 探测目标：Google 的 204 端点，全球可达、响应极小、不需要 TLS
    private static let probeHost = "www.gstatic.com"
    private static let probePort = 80
    private static let probeRequest =
        "GET /generate_204 HTTP/1.1\r\nHost: www.gstatic.com\r\nConnection: close\r\n\r\n"

    static func verify(_ node: Node,
                       timeout: TimeInterval = 8,
                       completion: @escaping (Bool) -> Void) {
        let lock = NSLock()
        var finished = false
        let finish: (Bool) -> Void = { ok in
            lock.lock()
            defer { lock.unlock() }
            guard !finished else { return }
            finished = true
            completion(ok)
        }

        // 整体超时兜底
        queue.asyncAfter(deadline: .now() + timeout + 1.5) { finish(false) }

        Outbound.dial(node: node,
                      targetHost: probeHost,
                      targetPort: probePort,
                      queue: queue) { result in
            switch result {
            case .failure:
                finish(false)
            case .success(let stream):
                stream.send(Data(probeRequest.utf8)) { sendError in
                    if sendError != nil {
                        stream.cancel()
                        finish(false)
                        return
                    }
                    stream.read { readResult in
                        switch readResult {
                        case .success(let data):
                            stream.cancel()
                            // 收到任何合法 HTTP 响应头即视为隧道可用
                            let head = String(data: data.prefix(24), encoding: .utf8) ?? ""
                            finish(head.hasPrefix("HTTP/"))
                        case .failure:
                            stream.cancel()
                            finish(false)
                        }
                    }
                }
            }
        }
    }

    static func verify(_ node: Node, timeout: TimeInterval = 8) async -> Bool {
        await withCheckedContinuation { cont in
            verify(node, timeout: timeout) { ok in
                cont.resume(returning: ok)
            }
        }
    }
}
