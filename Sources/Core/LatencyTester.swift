import Foundation

/// 节点延迟测试：测量到节点服务器的 TCP（+TLS）握手耗时。
/// 这是可达性与延迟的近似值，不等同于完整代理链路的质量。
enum LatencyTester {

    private static let queue = DispatchQueue(label: "buddyvpn.latency",
                                             qos: .utility,
                                             attributes: .concurrent)

    static func test(_ node: Node,
                     timeout: TimeInterval = 6,
                     completion: @escaping (Int?) -> Void) {
        let start = CFAbsoluteTimeGetCurrent()

        Dialer.connect(host: node.host,
                       port: node.port,
                       tls: node.tls,
                       sni: node.sni ?? node.host,
                       allowInsecure: node.allowInsecure,
                       queue: queue,
                       timeout: timeout) { result in
            switch result {
            case .success(let stream):
                let ms = Int((CFAbsoluteTimeGetCurrent() - start) * 1000)
                stream.cancel()
                completion(max(ms, 1))
            case .failure:
                completion(nil)
            }
        }
    }

    /// async 版本，供 TaskGroup 并发调用
    static func measure(_ node: Node, timeout: TimeInterval = 6) async -> Int? {
        await withCheckedContinuation { cont in
            test(node, timeout: timeout) { ms in
                cont.resume(returning: ms)
            }
        }
    }
}
