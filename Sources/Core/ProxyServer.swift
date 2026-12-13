import Foundation
import Network

/// 本地代理服务器：一个端口同时支持 SOCKS5 和 HTTP（mixed port）。
/// 流量经过选定节点的出站隧道转发。
final class ProxyServer {

    // MARK: - 状态

    private let queue = DispatchQueue(label: "buddyvpn.proxy", qos: .userInitiated)
    private var listener: NWListener?
    private var sessions: [UUID: Session] = [:]
    private(set) var port: UInt16 = 0
    private(set) var isRunning = false

    var node: Node?

    private let statsLock = NSLock()
    private var totalUp: Int64 = 0
    private var totalDown: Int64 = 0
    private var lastUp: Int64 = 0
    private var lastDown: Int64 = 0

    var onLog: ((String) -> Void)?
    var onSessionCountChanged: ((Int) -> Void)?

    // MARK: - 生命周期

    func start(port: UInt16, completion: @escaping (Result<UInt16, Error>) -> Void) {
        queue.async { [weak self] in
            guard let self else { return }
            if self.isRunning {
                completion(.success(self.port))
                return
            }
            do {
                let params = NWParameters.tcp
                if let tcp = params.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options {
                    tcp.noDelay = true
                }
                guard let nwPort = NWEndpoint.Port(rawValue: port) else {
                    completion(.failure(StreamError.io("端口无效")))
                    return
                }
                let listener = try NWListener(using: params, on: nwPort)
                listener.newConnectionHandler = { [weak self] conn in
                    self?.accept(conn)
                }
                listener.stateUpdateHandler = { [weak self] state in
                    guard let self else { return }
                    switch state {
                    case .ready:
                        self.isRunning = true
                        self.port = port
                        completion(.success(port))
                    case .failed(let error):
                        self.isRunning = false
                        completion(.failure(StreamError.io("监听失败：\(error.localizedDescription)")))
                    default:
                        break
                    }
                }
                listener.start(queue: self.queue)
                self.listener = listener
            } catch {
                completion(.failure(StreamError.io("监听失败：\(error.localizedDescription)")))
            }
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.listener?.cancel()
            self.listener = nil
            for s in self.sessions.values { s.close() }
            self.sessions.removeAll()
            self.isRunning = false
            self.port = 0
            self.onSessionCountChanged?(0)
        }
    }

    /// 取走自上次调用以来的流量增量（字节）
    func takeTraffic() -> (up: Int64, down: Int64) {
        statsLock.lock()
        let up = totalUp - lastUp
        let down = totalDown - lastDown
        lastUp = totalUp
        lastDown = totalDown
        statsLock.unlock()
        return (up, down)
    }

    var sessionCount: Int {
        queue.sync { sessions.count }
    }

    private func addTraffic(_ bytes: Int, isUp: Bool) {
        statsLock.lock()
        if isUp { totalUp += Int64(bytes) } else { totalDown += Int64(bytes) }
        statsLock.unlock()
    }

    // MARK: - 会话

    private final class Session {
        let id = UUID()
        var client: DuplexStream?
        var upstream: DuplexStream?
        private let lock = NSLock()
        private var closed = false

        func close() {
            lock.lock()
            if closed { lock.unlock(); return }
            closed = true
            lock.unlock()
            client?.cancel()
            upstream?.cancel()
        }

        var isClosed: Bool {
            lock.lock(); defer { lock.unlock() }
            return closed
        }
    }

    private func accept(_ conn: NWConnection) {
        conn.start(queue: queue)
        let client = NWStream(connection: conn, queue: queue)
        let reader = BufferedReader(client)

        reader.readSome { [weak self] result in
            guard let self else { client.cancel(); return }
            switch result {
            case .failure:
                client.cancel()
            case .success(let first):
                if first.first == 0x05 {
                    self.handleSOCKS(client: client, reader: reader, greeting: [UInt8](first))
                } else {
                    reader.prepend(first)
                    self.handleHTTP(client: client, reader: reader)
                }
            }
        }
    }

    private func registerSession(client: DuplexStream, upstream: DuplexStream) -> Session {
        let s = Session()
        s.client = client
        s.upstream = upstream
        queue.async { [weak self] in
            guard let self else { return }
            self.sessions[s.id] = s
            self.onSessionCountChanged?(self.sessions.count)
        }
        return s
    }

    private func endSession(_ s: Session) {
        s.close()
        queue.async { [weak self] in
            guard let self else { return }
            self.sessions.removeValue(forKey: s.id)
            self.onSessionCountChanged?(self.sessions.count)
        }
    }

    // MARK: - 双向转发

    private func relay(client: DuplexStream, upstream: DuplexStream, session: Session) {
        pump(from: client, to: upstream, isUp: true, session: session)
        pump(from: upstream, to: client, isUp: false, session: session)
    }

    private func pump(from: DuplexStream, to: DuplexStream, isUp: Bool, session: Session) {
        from.read { [weak self] result in
            guard let self else { return }
            if session.isClosed { return }
            switch result {
            case .failure:
                self.endSession(session)
            case .success(let data):
                self.addTraffic(data.count, isUp: isUp)
                to.send(data) { [weak self] error in
                    if error != nil {
                        self?.endSession(session)
                    } else {
                        self?.pump(from: from, to: to, isUp: isUp, session: session)
                    }
                }
            }
        }
    }

    // MARK: - 拨号到目标

    private func dial(targetHost: String, targetPort: Int,
                      client: DuplexStream,
                      onReady: @escaping (DuplexStream) -> Void,
                      onFailure: @escaping (String) -> Void) {

        guard let node = self.node else {
            onFailure("未选择节点")
            return
        }
        Outbound.dial(node: node, targetHost: targetHost, targetPort: targetPort, queue: queue) { [weak self] result in
            guard let self else { client.cancel(); return }
            switch result {
            case .failure(let e):
                self.onLog?("✗ \(targetHost):\(targetPort) → \(e.localizedDescription)")
                onFailure(e.localizedDescription)
            case .success(let upstream):
                self.onLog?("→ \(targetHost):\(targetPort)  via \(node.displayName)")
                onReady(upstream)
            }
        }
    }

    // MARK: - SOCKS5

    private func handleSOCKS(client: DuplexStream, reader: BufferedReader, greeting: [UInt8]) {
        guard greeting.count >= 2, greeting[0] == 0x05 else { client.cancel(); return }
        let nmethods = Int(greeting[1])
        let need = 2 + nmethods

        let proceed: () -> Void = { [weak self] in
            guard let self else { client.cancel(); return }
            client.send(Data([0x05, 0x00])) { error in
                if error != nil { client.cancel(); return }
                self.socksReadRequest(client: client, reader: reader)
            }
        }

        if greeting.count >= need {
            proceed()
        } else {
            reader.readExactly(need - greeting.count) { result in
                switch result {
                case .failure: client.cancel()
                case .success: proceed()
                }
            }
        }
    }

    private func socksReadRequest(client: DuplexStream, reader: BufferedReader) {
        reader.readExactly(4) { [weak self] result in
            guard let self else { client.cancel(); return }
            switch result {
            case .failure:
                client.cancel()
            case .success(let d):
                let h = [UInt8](d)
                guard h.count == 4, h[0] == 0x05 else { client.cancel(); return }
                let cmd = h[1]
                let atyp = h[3]

                self.readSocksAddress(reader: reader, atyp: atyp) { addrResult in
                    switch addrResult {
                    case .failure:
                        client.cancel()
                    case .success(let (host, port)):
                        guard cmd == 0x01 else {
                            // 只支持 CONNECT
                            client.send(Data([0x05, 0x07, 0x00, 0x01, 0, 0, 0, 0, 0, 0])) { _ in client.cancel() }
                            return
                        }
                        self.dial(targetHost: host, targetPort: port, client: client,
                                  onReady: { upstream in
                            client.send(Data([0x05, 0x00, 0x00, 0x01, 0, 0, 0, 0, 0, 0])) { error in
                                if error != nil {
                                    upstream.cancel()
                                    client.cancel()
                                    return
                                }
                                let session = self.registerSession(client: client, upstream: upstream)
                                self.relay(client: client, upstream: upstream, session: session)
                            }
                        },
                                  onFailure: { _ in
                            client.send(Data([0x05, 0x05, 0x00, 0x01, 0, 0, 0, 0, 0, 0])) { _ in client.cancel() }
                        })
                    }
                }
            }
        }
    }

    private func readSocksAddress(reader: BufferedReader, atyp: UInt8,
                                  completion: @escaping (Result<(String, Int), Error>) -> Void) {
        switch atyp {
        case 0x01:
            reader.readExactly(4 + 2) { r in
                completion(Self.decodeAddress(r, atyp: atyp))
            }
        case 0x04:
            reader.readExactly(16 + 2) { r in
                completion(Self.decodeAddress(r, atyp: atyp))
            }
        case 0x03:
            reader.readExactly(1) { r in
                switch r {
                case .failure(let e): completion(.failure(e))
                case .success(let d):
                    let n = Int([UInt8](d).first ?? 0)
                    reader.readExactly(n + 2) { r2 in
                        completion(Self.decodeAddress(r2, atyp: atyp, domainLength: n))
                    }
                }
            }
        default:
            completion(.failure(StreamError.protocolFailure("地址类型错误")))
        }
    }

    private static func decodeAddress(_ result: Result<Data, Error>, atyp: UInt8,
                                      domainLength: Int = 0) -> Result<(String, Int), Error> {
        switch result {
        case .failure(let e):
            return .failure(e)
        case .success(let data):
            var bytes = [UInt8](data)
            var host = ""
            if atyp == 0x03 {
                let n = domainLength
                guard bytes.count >= n + 2 else {
                    return .failure(StreamError.protocolFailure("地址不完整"))
                }
                host = String(bytes: bytes[0..<n], encoding: .utf8) ?? ""
                bytes.removeFirst(n)
            } else if atyp == 0x01 {
                guard bytes.count >= 6 else {
                    return .failure(StreamError.protocolFailure("地址不完整"))
                }
                host = bytes[0..<4].map { String($0) }.joined(separator: ".")
                bytes.removeFirst(4)
            } else {
                guard bytes.count >= 18 else {
                    return .failure(StreamError.protocolFailure("地址不完整"))
                }
                var parts: [String] = []
                for i in 0..<8 {
                    parts.append(String(format: "%x", UInt16(bytes[i * 2]) << 8 | UInt16(bytes[i * 2 + 1])))
                }
                host = parts.joined(separator: ":")
                bytes.removeFirst(16)
            }
            guard bytes.count >= 2 else {
                return .failure(StreamError.protocolFailure("端口不完整"))
            }
            let port = Int(bytes[0]) << 8 | Int(bytes[1])
            return .success((host, port))
        }
    }

    // MARK: - HTTP

    private func handleHTTP(client: DuplexStream, reader: BufferedReader) {
        reader.readHeaderBlock { [weak self] result in
            guard let self else { client.cancel(); return }
            switch result {
            case .failure:
                client.cancel()
            case .success(let head):
                let text = String(data: head, encoding: .utf8) ?? ""
                var lines = text.components(separatedBy: "\r\n")
                guard let firstLine = lines.first else { client.cancel(); return }
                let parts = firstLine.split(separator: " ", omittingEmptySubsequences: true)
                guard parts.count >= 3 else {
                    self.httpError(client: client, code: 400, text: "Bad Request")
                    return
                }
                let method = String(parts[0]).uppercased()
                let target = String(parts[1])
                lines.removeFirst()

                if method == "CONNECT" {
                    guard let (host, port) = NodeParser.splitHostPort(target) else {
                        self.httpError(client: client, code: 400, text: "Bad Request")
                        return
                    }
                    self.dial(targetHost: host, targetPort: port, client: client,
                              onReady: { upstream in
                        client.send(Data("HTTP/1.1 200 Connection Established\r\n\r\n".utf8)) { error in
                            if error != nil {
                                upstream.cancel(); client.cancel(); return
                            }
                            let session = self.registerSession(client: client, upstream: upstream)
                            self.relay(client: client, upstream: upstream, session: session)
                        }
                    },
                              onFailure: { _ in
                        self.httpError(client: client, code: 502, text: "Bad Gateway")
                    })
                    return
                }

                // 普通 HTTP 请求：绝对 URI，需要改写成 origin-form
                guard let url = URL(string: target), let host = url.host, !host.isEmpty else {
                    self.httpError(client: client, code: 400, text: "Bad Request")
                    return
                }
                let port = url.port ?? (url.scheme?.lowercased() == "https" ? 443 : 80)
                var path = url.path.isEmpty ? "/" : url.path
                if let q = url.query, !q.isEmpty { path += "?" + q }

                var newLines: [String] = ["\(method) \(path) HTTP/1.1"]
                var hasHost = false
                for line in lines where !line.isEmpty {
                    let lower = line.lowercased()
                    if lower.hasPrefix("proxy-connection") { continue }
                    if lower.hasPrefix("connection:") { continue }
                    if lower.hasPrefix("host:") {
                        hasHost = true
                        newLines.append("Host: \(host)")
                        continue
                    }
                    newLines.append(line)
                }
                if !hasHost { newLines.append("Host: \(host)") }
                newLines.append("Connection: close")
                let newHead = newLines.joined(separator: "\r\n") + "\r\n\r\n"

                self.dial(targetHost: host, targetPort: port, client: client,
                          onReady: { upstream in
                    upstream.send(Data(newHead.utf8)) { error in
                        if error != nil {
                            upstream.cancel(); client.cancel(); return
                        }
                        let session = self.registerSession(client: client, upstream: upstream)
                        self.relay(client: client, upstream: upstream, session: session)
                    }
                },
                          onFailure: { _ in
                    self.httpError(client: client, code: 502, text: "Bad Gateway")
                })
            }
        }
    }

    private func httpError(client: DuplexStream, code: Int, text: String) {
        let body = "\(code) \(text)\r\n"
        client.send(Data(body.utf8)) { _ in client.cancel() }
    }
}
