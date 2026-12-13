import Foundation

/// 极简 WebSocket 客户端（RFC 6455）。
/// 只实现客户端需要的能力：二进制帧、掩码、分片、ping/pong、close。
/// 用于 VLESS / Trojan 的 ws 传输。
final class WebSocketStream: DuplexStream {

    private let base: DuplexStream
    private let reader: BufferedReader
    private var fragmentBuffer = Data()
    private var cancelled = false

    private init(base: DuplexStream, reader: BufferedReader) {
        self.base = base
        self.reader = reader
    }

    // MARK: - 握手

    static func upgrade(base: DuplexStream,
                        hostHeader: String,
                        path: String,
                        extraHeaders: [String: String] = [:],
                        completion: @escaping (Result<WebSocketStream, Error>) -> Void) {

        var request = "GET \(path.isEmpty ? "/" : path) HTTP/1.1\r\n"
        request += "Host: \(hostHeader)\r\n"
        request += "Upgrade: websocket\r\n"
        request += "Connection: Upgrade\r\n"
        request += "Sec-WebSocket-Version: 13\r\n"

        var keyBytes = [UInt8](repeating: 0, count: 16)
        for i in 0..<16 { keyBytes[i] = UInt8.random(in: 0...255) }
        request += "Sec-WebSocket-Key: \(Data(keyBytes).base64EncodedString())\r\n"
        // 注意：不要带 User-Agent。Xray / sing-box 的 WS 握手都不发它，
        // 很多 CDN（Cloudflare 等）会对陌生 UA 直接返回 403。
        for (k, v) in extraHeaders {
            request += "\(k): \(v)\r\n"
        }
        request += "\r\n"

        base.send(Data(request.utf8)) { error in
            if let error {
                completion(.failure(error))
                return
            }
            let r = BufferedReader(base)
            r.readHeaderBlock { result in
                switch result {
                case .failure(let e):
                    completion(.failure(e))
                case .success(let data):
                    let text = String(data: data, encoding: .utf8) ?? ""
                    guard text.hasPrefix("HTTP/1.1 101") || text.hasPrefix("HTTP/1.0 101") else {
                        let firstLine = text.components(separatedBy: "\r\n").first ?? ""
                        completion(.failure(StreamError.protocolFailure("WebSocket 握手失败：\(firstLine)")))
                        return
                    }
                    let ws = WebSocketStream(base: base, reader: r)
                    completion(.success(ws))
                }
            }
        }
    }

    // MARK: - 发送（客户端帧必须掩码）

    func send(_ data: Data, completion: @escaping (Error?) -> Void) {
        guard !cancelled else { completion(StreamError.cancelled); return }
        let frame = Self.makeFrame(opcode: 0x2, payload: data, fin: true)
        base.send(frame, completion: completion)
    }

    private static func makeFrame(opcode: UInt8, payload: Data, fin: Bool) -> Data {
        var frame = Data()
        frame.append((fin ? 0x80 : 0x00) | opcode)

        let mask = (0..<4).map { _ in UInt8.random(in: 0...255) }
        let n = payload.count
        if n < 126 {
            frame.append(0x80 | UInt8(n))
        } else if n <= 0xFFFF {
            frame.append(0x80 | 126)
            frame.append(UInt8((n >> 8) & 0xFF))
            frame.append(UInt8(n & 0xFF))
        } else {
            frame.append(0x80 | 127)
            for i in stride(from: 7, through: 0, by: -1) {
                frame.append(UInt8((n >> (8 * i)) & 0xFF))
            }
        }
        frame.append(contentsOf: mask)

        var bytes = [UInt8](payload)
        for i in bytes.indices {
            bytes[i] ^= mask[i % 4]
        }
        frame.append(contentsOf: bytes)
        return frame
    }

    // MARK: - 接收

    func read(_ completion: @escaping (Result<Data, Error>) -> Void) {
        guard !cancelled else { completion(.failure(StreamError.cancelled)); return }
        readFrame(completion: completion)
    }

    private func readFrame(completion: @escaping (Result<Data, Error>) -> Void) {
        reader.readExactly(2) { result in
            switch result {
            case .failure(let e):
                completion(.failure(e))
            case .success(let headerData):
                let h = [UInt8](headerData)
                guard h.count == 2 else {
                    completion(.failure(StreamError.protocolFailure("帧头不完整")))
                    return
                }
                let fin = (h[0] & 0x80) != 0
                let opcode = h[0] & 0x0F
                let masked = (h[1] & 0x80) != 0
                let shortLen = Int(h[1] & 0x7F)

                self.readLength(shortLen) { lenResult in
                    switch lenResult {
                    case .failure(let e):
                        completion(.failure(e))
                    case .success(let length):
                        self.readMaskKey(masked) { maskResult in
                            switch maskResult {
                            case .failure(let e):
                                completion(.failure(e))
                            case .success(let maskKey):
                                self.reader.readExactly(length) { payloadResult in
                                    switch payloadResult {
                                    case .failure(let e):
                                        completion(.failure(e))
                                    case .success(let payload):
                                        let data = maskKey.isEmpty ? payload : Self.unmask(payload, key: maskKey)
                                        self.handleFrame(opcode: opcode, fin: fin, payload: data, completion: completion)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func readLength(_ shortLen: Int, completion: @escaping (Result<Int, Error>) -> Void) {
        if shortLen < 126 {
            completion(.success(shortLen))
            return
        }
        let extra = shortLen == 126 ? 2 : 8
        reader.readExactly(extra) { result in
            switch result {
            case .failure(let e):
                completion(.failure(e))
            case .success(let d):
                var value = 0
                for byte in [UInt8](d) { value = (value << 8) | Int(byte) }
                guard value <= 32 * 1024 * 1024 else {
                    completion(.failure(StreamError.protocolFailure("帧过大")))
                    return
                }
                completion(.success(value))
            }
        }
    }

    private func readMaskKey(_ masked: Bool, completion: @escaping (Result<[UInt8], Error>) -> Void) {
        guard masked else { completion(.success([])); return }
        reader.readExactly(4) { result in
            switch result {
            case .failure(let e): completion(.failure(e))
            case .success(let d): completion(.success([UInt8](d)))
            }
        }
    }

    private static func unmask(_ data: Data, key: [UInt8]) -> Data {
        guard key.count == 4 else { return data }
        var bytes = [UInt8](data)
        for i in bytes.indices { bytes[i] ^= key[i % 4] }
        return Data(bytes)
    }

    private func handleFrame(opcode: UInt8, fin: Bool, payload: Data,
                             completion: @escaping (Result<Data, Error>) -> Void) {
        switch opcode {
        case 0x0, 0x1, 0x2:      // continuation / text / binary
            fragmentBuffer.append(payload)
            if fin {
                let out = fragmentBuffer
                fragmentBuffer = Data()
                completion(.success(out))
            } else {
                readFrame(completion: completion)
            }
        case 0x9:                // ping -> pong
            let pong = Self.makeFrame(opcode: 0xA, payload: payload, fin: true)
            base.send(pong) { error in
                if let error {
                    completion(.failure(error))
                } else {
                    self.readFrame(completion: completion)
                }
            }
        case 0xA:                // pong
            readFrame(completion: completion)
        case 0x8:                // close
            completion(.failure(StreamError.closed))
        default:
            readFrame(completion: completion)
        }
    }

    func cancel() {
        cancelled = true
        base.cancel()
    }
}
