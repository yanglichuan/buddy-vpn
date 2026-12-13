import Foundation
import Network

// MARK: - 错误

enum StreamError: LocalizedError {
    case closed
    case timeout
    case cancelled
    case protocolFailure(String)
    case unsupported(String)
    case io(String)

    var errorDescription: String? {
        switch self {
        case .closed: return "连接已关闭"
        case .timeout: return "连接超时"
        case .cancelled: return "连接已取消"
        case .protocolFailure(let m): return "协议错误：\(m)"
        case .unsupported(let m): return "不支持：\(m)"
        case .io(let m): return "IO 错误：\(m)"
        }
    }
}

// MARK: - 双向流

protocol DuplexStream: AnyObject {
    func send(_ data: Data, completion: @escaping (Error?) -> Void)
    /// 读取任意长度的数据块；EOF 以 .failure(StreamError.closed) 表示
    func read(_ completion: @escaping (Result<Data, Error>) -> Void)
    func cancel()
}

extension DuplexStream {
    func send(_ data: Data) {
        send(data) { _ in }
    }
}

// MARK: - NWConnection 封装

final class NWStream: DuplexStream {
    let connection: NWConnection
    private let queue: DispatchQueue
    private var isCancelled = false

    init(connection: NWConnection, queue: DispatchQueue) {
        self.connection = connection
        self.queue = queue
    }

    func send(_ data: Data, completion: @escaping (Error?) -> Void) {
        connection.send(content: data, completion: .contentProcessed { error in
            completion(error)
        })
    }

    func read(_ completion: @escaping (Result<Data, Error>) -> Void) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, isComplete, error in
            if let error {
                completion(.failure(StreamError.io(error.localizedDescription)))
                return
            }
            if let data, !data.isEmpty {
                completion(.success(data))
                return
            }
            if isComplete {
                completion(.failure(StreamError.closed))
                return
            }
            // 空读取，重试
            self.read(completion)
        }
    }

    func cancel() {
        guard !isCancelled else { return }
        isCancelled = true
        connection.cancel()
    }
}

// MARK: - 拨号

enum Dialer {

    /// 建立一条到 host:port 的 TCP（或 TCP+TLS）连接
    static func connect(host: String,
                        port: Int,
                        tls: Bool,
                        sni: String?,
                        allowInsecure: Bool,
                        queue: DispatchQueue,
                        timeout: TimeInterval = 12,
                        completion: @escaping (Result<DuplexStream, Error>) -> Void) {

        let params: NWParameters
        if tls {
            let tlsOptions = NWProtocolTLS.Options()
            let secOpts = tlsOptions.securityProtocolOptions
            sec_protocol_options_set_tls_server_name(secOpts, sni ?? host)
            if allowInsecure {
                sec_protocol_options_set_verify_block(secOpts, { _, _, complete in
                    complete(true)
                }, queue)
            }
            let tcpOptions = NWProtocolTCP.Options()
            tcpOptions.noDelay = true
            params = NWParameters(tls: tlsOptions, tcp: tcpOptions)
        } else {
            let tcpOptions = NWProtocolTCP.Options()
            tcpOptions.noDelay = true
            params = NWParameters(tls: nil, tcp: tcpOptions)
        }

        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(clamping: port)) else {
            completion(.failure(StreamError.io("端口无效 \(port)")))
            return
        }

        let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: params)
        let stream = NWStream(connection: conn, queue: queue)

        var finished = false
        let finish: (Result<DuplexStream, Error>) -> Void = { result in
            guard !finished else { return }
            finished = true
            completion(result)
        }

        conn.stateUpdateHandler = { state in
            switch state {
            case .ready:
                finish(.success(stream))
            case .failed(let error):
                finish(.failure(StreamError.io(error.localizedDescription)))
            case .cancelled:
                finish(.failure(StreamError.cancelled))
            default:
                break
            }
        }

        conn.start(queue: queue)

        queue.asyncAfter(deadline: .now() + timeout) {
            if !finished {
                conn.cancel()
                finish(.failure(StreamError.timeout))
            }
        }
    }
}

// MARK: - 带缓冲的读取器

final class BufferedReader {
    private let stream: DuplexStream
    var buffer = Data()
    private var eof = false

    init(_ stream: DuplexStream) {
        self.stream = stream
    }

    var bufferedCount: Int { buffer.count }

    /// 接管另一个 reader 已经缓冲但尚未消费的数据（协议握手阶段用）
    func takeOver(from other: BufferedReader) {
        buffer.append(other.buffer)
        other.buffer = Data()
    }

    /// 把已经读出来的数据放回缓冲区头部
    func prepend(_ data: Data) {
        buffer.insert(contentsOf: data, at: buffer.startIndex)
    }

    /// 精确读取 n 字节
    ///
    /// 注意：内部回调**强持有 self**。因为调用方常常只在回调里"顺手"用到 reader，
    /// 读取挂起期间 reader 可能已经没有任何强引用；用 weak 会让读取静默返回
    /// .cancelled（表现为"连接已取消"）。连接层会在读取完成后释放闭包，环会自然断开。
    func readExactly(_ n: Int, completion: @escaping (Result<Data, Error>) -> Void) {
        if n == 0 { completion(.success(Data())); return }
        if buffer.count >= n {
            let out = Data(buffer.prefix(n))
            buffer.removeFirst(n)
            completion(.success(out))
            return
        }
        guard !eof else { completion(.failure(StreamError.closed)); return }

        stream.read { result in
            switch result {
            case .success(let d):
                self.buffer.append(d)
                self.readExactly(n, completion: completion)
            case .failure(let e):
                self.eof = true
                completion(.failure(e))
            }
        }
    }

    /// 读取任意可用数据
    func readSome(completion: @escaping (Result<Data, Error>) -> Void) {
        if !buffer.isEmpty {
            let out = buffer
            buffer = Data()
            completion(.success(out))
            return
        }
        guard !eof else { completion(.failure(StreamError.closed)); return }
        stream.read { result in
            switch result {
            case .success(let d): completion(.success(d))
            case .failure(let e):
                self.eof = true
                completion(.failure(e))
            }
        }
    }

    /// 一直读到 HTTP 头部结束（\r\n\r\n），返回包含结束符的数据
    func readHeaderBlock(max: Int = 65_536, completion: @escaping (Result<Data, Error>) -> Void) {
        let terminator = Data([0x0D, 0x0A, 0x0D, 0x0A])
        if let range = buffer.range(of: terminator) {
            let end = range.upperBound
            let out = Data(buffer.prefix(end))
            buffer.removeFirst(end)
            completion(.success(out))
            return
        }
        guard buffer.count < max else {
            completion(.failure(StreamError.protocolFailure("头部过长")))
            return
        }
        guard !eof else { completion(.failure(StreamError.closed)); return }
        stream.read { result in
            switch result {
            case .success(let d):
                self.buffer.append(d)
                self.readHeaderBlock(max: max, completion: completion)
            case .failure(let e):
                self.eof = true
                completion(.failure(e))
            }
        }
    }
}

extension Data {
    var hexString: String {
        map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - 目标地址编码（Shadowsocks / SOCKS5 / Trojan 通用）

enum AddressCodec {
    /// SOCKS5 风格地址块：atyp + addr + port(BE)
    static func encode(host: String, port: Int) -> Data {
        var out = encodeAddressOnly(host: host)
        out.append(UInt8((port >> 8) & 0xFF))
        out.append(UInt8(port & 0xFF))
        return out
    }

    /// 仅地址部分：atyp + addr（VLESS 需要「端口在前、地址在后」）
    static func encodeAddressOnly(host: String) -> Data {
        var out = Data()
        if let v4 = IPv4Address(host) {
            out.append(0x01)
            out.append(contentsOf: v4.rawValue)
        } else if let v6 = IPv6Address(host) {
            out.append(0x04)
            out.append(contentsOf: v6.rawValue)
        } else {
            let bytes = [UInt8](host.utf8)
            out.append(0x03)
            out.append(UInt8(min(bytes.count, 255)))
            out.append(contentsOf: bytes.prefix(255))
        }
        return out
    }

    static func encodePort(_ port: Int) -> Data {
        Data([UInt8((port >> 8) & 0xFF), UInt8(port & 0xFF)])
    }

    /// 解析 SOCKS5 风格地址块，返回 (host, port, 消耗字节数)
    static func decode(_ bytes: [UInt8]) -> (String, Int, Int)? {
        guard bytes.count >= 2 else { return nil }
        let atyp = bytes[0]
        var host = ""
        var idx = 1
        switch atyp {
        case 0x01:
            guard bytes.count >= idx + 4 + 2 else { return nil }
            host = bytes[idx..<(idx + 4)].map { String($0) }.joined(separator: ".")
            idx += 4
        case 0x03:
            guard bytes.count >= idx + 1 else { return nil }
            let len = Int(bytes[idx]); idx += 1
            guard bytes.count >= idx + len + 2 else { return nil }
            host = String(bytes: bytes[idx..<(idx + len)], encoding: .utf8) ?? ""
            idx += len
        case 0x04:
            guard bytes.count >= idx + 16 + 2 else { return nil }
            var parts: [String] = []
            for i in 0..<8 {
                let hi = UInt16(bytes[idx + i * 2])
                let lo = UInt16(bytes[idx + i * 2 + 1])
                parts.append(String(format: "%x", hi << 8 | lo))
            }
            host = parts.joined(separator: ":")
            idx += 16
        default:
            return nil
        }
        guard bytes.count >= idx + 2 else { return nil }
        let port = Int(bytes[idx]) << 8 | Int(bytes[idx + 1])
        idx += 2
        return (host, port, idx)
    }
}
