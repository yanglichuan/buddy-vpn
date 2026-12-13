import Foundation

// MARK: - 通用包装：读走 BufferedReader，写走底层流

final class ReaderStream: DuplexStream {
    private let base: DuplexStream
    private let reader: BufferedReader

    init(base: DuplexStream, reader: BufferedReader) {
        self.base = base
        self.reader = reader
    }

    func send(_ data: Data, completion: @escaping (Error?) -> Void) {
        base.send(data, completion: completion)
    }

    func read(_ completion: @escaping (Result<Data, Error>) -> Void) {
        reader.readSome(completion: completion)
    }

    func cancel() { base.cancel() }
}

// MARK: - VLESS

/// VLESS 请求头在连接建立时发送一次；响应开头有 [version][addonsLen][addons]。
final class VLESSStream: DuplexStream {
    private let base: DuplexStream
    private let reader: BufferedReader
    private var responseHeaderConsumed = false

    init(base: DuplexStream, reader: BufferedReader) {
        self.base = base
        self.reader = reader
    }

    /// 构造 VLESS 请求头。
    /// 注意：VLESS 的顺序是 命令 → 端口(2 字节大端) → 地址类型 → 地址，
    /// 与 SOCKS5 / Shadowsocks / Trojan 的「地址在前、端口在后」相反。
    static func makeHeader(uuid: String, targetHost: String, targetPort: Int) -> Data? {
        guard let uuidBytes = uuidBytes(uuid) else { return nil }
        var out = Data()
        out.append(0x00)                       // version
        out.append(contentsOf: uuidBytes)      // 16 字节 UUID
        out.append(0x00)                       // addons 长度
        out.append(0x01)                       // cmd = TCP
        out.append(AddressCodec.encodePort(targetPort))
        out.append(AddressCodec.encodeAddressOnly(host: targetHost))
        return out
    }

    static func uuidBytes(_ uuid: String) -> [UInt8]? {
        let hex = uuid.replacingOccurrences(of: "-", with: "")
        guard hex.count == 32 else { return nil }
        var bytes: [UInt8] = []
        var idx = hex.startIndex
        for _ in 0..<16 {
            let next = hex.index(idx, offsetBy: 2)
            guard let b = UInt8(hex[idx..<next], radix: 16) else { return nil }
            bytes.append(b)
            idx = next
        }
        return bytes
    }

    func send(_ data: Data, completion: @escaping (Error?) -> Void) {
        base.send(data, completion: completion)
    }

    func read(_ completion: @escaping (Result<Data, Error>) -> Void) {
        guard !responseHeaderConsumed else {
            reader.readSome(completion: completion)
            return
        }
        reader.readExactly(2) { result in
            switch result {
            case .failure(let e):
                completion(.failure(e))
            case .success(let d):
                let b = [UInt8](d)
                guard b.count == 2, b[0] == 0x00 else {
                    completion(.failure(StreamError.protocolFailure("VLESS 响应头异常")))
                    return
                }
                let addonsLen = Int(b[1])
                if addonsLen == 0 {
                    self.responseHeaderConsumed = true
                    self.reader.readSome(completion: completion)
                } else {
                    self.reader.readExactly(addonsLen) { r2 in
                        switch r2 {
                        case .failure(let e): completion(.failure(e))
                        case .success:
                            self.responseHeaderConsumed = true
                            self.reader.readSome(completion: completion)
                        }
                    }
                }
            }
        }
    }

    func cancel() { base.cancel() }
}

// MARK: - 出站拨号

enum Outbound {

    /// 通过节点建立一条到目标地址的隧道
    static func dial(node: Node,
                     targetHost: String,
                     targetPort: Int,
                     queue: DispatchQueue,
                     completion: @escaping (Result<DuplexStream, Error>) -> Void) {

        Dialer.connect(host: node.host,
                       port: node.port,
                       tls: node.tls,
                       sni: node.sni ?? node.host,
                       allowInsecure: node.allowInsecure,
                       queue: queue) { result in
            switch result {
            case .failure(let e):
                completion(.failure(e))
            case .success(let raw):
                if node.transport == .ws {
                    let hostHeader = node.wsHost ?? node.sni ?? node.host
                    WebSocketStream.upgrade(base: raw,
                                            hostHeader: hostHeader,
                                            path: node.wsPath ?? "/") { wsResult in
                        switch wsResult {
                        case .failure(let e): completion(.failure(e))
                        case .success(let ws):
                            handshake(node: node, base: ws, targetHost: targetHost,
                                      targetPort: targetPort, completion: completion)
                        }
                    }
                } else {
                    handshake(node: node, base: raw, targetHost: targetHost,
                              targetPort: targetPort, completion: completion)
                }
            }
        }
    }

    private static func handshake(node: Node,
                                  base: DuplexStream,
                                  targetHost: String,
                                  targetPort: Int,
                                  completion: @escaping (Result<DuplexStream, Error>) -> Void) {

        switch node.proto {
        case .shadowsocks:
            guard let cipher = node.cipher, let password = node.password else {
                completion(.failure(StreamError.protocolFailure("节点缺少加密参数")))
                return
            }
            guard let ss = ShadowsocksStream(base: base, cipherName: cipher, password: password) else {
                completion(.failure(StreamError.unsupported("加密方式 \(cipher)")))
                return
            }
            // 第一个数据块是目标地址
            let addr = AddressCodec.encode(host: targetHost, port: targetPort)
            ss.send(addr) { error in
                if let error {
                    completion(.failure(error))
                } else {
                    completion(.success(ss))
                }
            }

        case .vless:
            guard let uuid = node.uuid, let header = VLESSStream.makeHeader(
                uuid: uuid, targetHost: targetHost, targetPort: targetPort) else {
                completion(.failure(StreamError.protocolFailure("VLESS UUID 无效")))
                return
            }
            base.send(header) { error in
                if let error {
                    completion(.failure(error))
                } else {
                    completion(.success(VLESSStream(base: base, reader: BufferedReader(base))))
                }
            }

        case .trojan:
            guard let password = node.password else {
                completion(.failure(StreamError.protocolFailure("节点缺少密码")))
                return
            }
            var header = Data(SHA224.hexString(Data(password.utf8)).utf8)
            header.append(contentsOf: [0x0D, 0x0A])
            header.append(0x01)   // cmd = CONNECT
            header.append(AddressCodec.encode(host: targetHost, port: targetPort))
            header.append(contentsOf: [0x0D, 0x0A])
            base.send(header) { error in
                if let error {
                    completion(.failure(error))
                } else {
                    completion(.success(ReaderStream(base: base, reader: BufferedReader(base))))
                }
            }

        case .socks5:
            socks5Handshake(base: base,
                            targetHost: targetHost,
                            targetPort: targetPort,
                            username: node.username,
                            password: node.password,
                            completion: completion)
        }
    }

    // MARK: SOCKS5 上游

    private static func socks5Handshake(base: DuplexStream,
                                        targetHost: String,
                                        targetPort: Int,
                                        username: String?,
                                        password: String?,
                                        completion: @escaping (Result<DuplexStream, Error>) -> Void) {
        let reader = BufferedReader(base)
        let useAuth = !(username ?? "").isEmpty
        // 同时提供「无认证」和「用户名密码」两种方式，由服务端挑选
        let greeting = useAuth ? Data([0x05, 0x02, 0x00, 0x02]) : Data([0x05, 0x01, 0x00])

        base.send(greeting) { error in
            if let error { completion(.failure(error)); return }

            reader.readExactly(2) { r in
                switch r {
                case .failure(let e):
                    completion(.failure(e))
                case .success(let d):
                    let b = [UInt8](d)
                    guard b.count == 2, b[0] == 0x05 else {
                        completion(.failure(StreamError.protocolFailure("SOCKS5 应答异常")))
                        return
                    }
                    if b[1] == 0x00 {
                        socks5SendConnect(base: base, reader: reader,
                                          targetHost: targetHost, targetPort: targetPort,
                                          completion: completion)
                    } else if b[1] == 0x02, let u = username {
                        socks5Auth(base: base, reader: reader,
                                   username: u, password: password ?? "") { authResult in
                            switch authResult {
                            case .failure(let e):
                                completion(.failure(e))
                            case .success:
                                socks5SendConnect(base: base, reader: reader,
                                                  targetHost: targetHost, targetPort: targetPort,
                                                  completion: completion)
                            }
                        }
                    } else {
                        completion(.failure(StreamError.protocolFailure("SOCKS5 需要不支持的认证方式（\(b[1])）")))
                    }
                }
            }
        }
    }

    /// RFC 1929 用户名密码认证
    private static func socks5Auth(base: DuplexStream,
                                   reader: BufferedReader,
                                   username: String,
                                   password: String,
                                   completion: @escaping (Result<Void, Error>) -> Void) {
        let u = [UInt8](username.utf8)
        let p = [UInt8](password.utf8)
        guard u.count <= 255, p.count <= 255 else {
            completion(.failure(StreamError.protocolFailure("SOCKS5 凭据过长")))
            return
        }
        var req = Data([0x01, UInt8(u.count)])
        req.append(contentsOf: u)
        req.append(UInt8(p.count))
        req.append(contentsOf: p)

        base.send(req) { error in
            if let error { completion(.failure(error)); return }
            reader.readExactly(2) { r in
                switch r {
                case .failure(let e):
                    completion(.failure(e))
                case .success(let d):
                    let b = [UInt8](d)
                    guard b.count == 2, b[1] == 0x00 else {
                        completion(.failure(StreamError.protocolFailure("SOCKS5 账号密码错误")))
                        return
                    }
                    completion(.success(()))
                }
            }
        }
    }

    private static func socks5SendConnect(base: DuplexStream,
                                          reader: BufferedReader,
                                          targetHost: String,
                                          targetPort: Int,
                                          completion: @escaping (Result<DuplexStream, Error>) -> Void) {
        var req = Data([0x05, 0x01, 0x00])
        req.append(AddressCodec.encode(host: targetHost, port: targetPort))
        base.send(req) { e2 in
            if let e2 { completion(.failure(e2)); return }

            reader.readExactly(4) { r2 in
                switch r2 {
                case .failure(let e):
                    completion(.failure(e))
                case .success(let d2):
                    let h = [UInt8](d2)
                    guard h.count == 4, h[1] == 0x00 else {
                        completion(.failure(StreamError.protocolFailure("SOCKS5 连接被拒绝")))
                        return
                    }
                    readSocksReplyRest(reader: reader, atyp: h[3]) { result in
                        switch result {
                        case .failure(let e):
                            completion(.failure(e))
                        case .success:
                            completion(.success(ReaderStream(base: base, reader: reader)))
                        }
                    }
                }
            }
        }
    }

    /// 读完 SOCKS5 应答里剩余的 BND.ADDR + BND.PORT
    private static func readSocksReplyRest(reader: BufferedReader,
                                           atyp: UInt8,
                                           completion: @escaping (Result<Void, Error>) -> Void) {
        switch atyp {
        case 0x01:
            reader.readExactly(4 + 2) { finish($0) }
        case 0x04:
            reader.readExactly(16 + 2) { finish($0) }
        case 0x03:
            reader.readExactly(1) { r in
                switch r {
                case .failure(let e): completion(.failure(e))
                case .success(let d):
                    let n = Int([UInt8](d).first ?? 0)
                    reader.readExactly(n + 2) { finish($0) }
                }
            }
        default:
            completion(.failure(StreamError.protocolFailure("SOCKS5 地址类型错误")))
        }

        func finish(_ r: Result<Data, Error>) {
            switch r {
            case .failure(let e): completion(.failure(e))
            case .success: completion(.success(()))
            }
        }
    }
}
