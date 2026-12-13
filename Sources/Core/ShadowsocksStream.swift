import Foundation
import CryptoKit

// MARK: - 加密套件

enum SSCipher {
    case aes256gcm
    case aes128gcm
    case chacha20poly1305

    init?(name: String) {
        switch name.lowercased() {
        case "aes-256-gcm": self = .aes256gcm
        case "aes-128-gcm": self = .aes128gcm
        case "chacha20-ietf-poly1305": self = .chacha20poly1305
        default: return nil
        }
    }

    var keyLength: Int {
        switch self {
        case .aes128gcm: return 16
        default: return 32
        }
    }

    /// AEAD nonce 长度（AES-GCM / ChaCha20-Poly1305 均为 12 字节）
    var nonceLength: Int { 12 }
    var tagLength: Int { 16 }

    func seal(_ plaintext: Data, key: Data, nonce: Data) throws -> (cipher: Data, tag: Data) {
        let symmetricKey = SymmetricKey(data: key)
        switch self {
        case .aes256gcm, .aes128gcm:
            let box = try AES.GCM.seal(plaintext, using: symmetricKey, nonce: AES.GCM.Nonce(data: nonce))
            return (box.ciphertext, box.tag)
        case .chacha20poly1305:
            let box = try ChaChaPoly.seal(plaintext, using: symmetricKey, nonce: ChaChaPoly.Nonce(data: nonce))
            return (box.ciphertext, box.tag)
        }
    }

    func open(_ ciphertext: Data, tag: Data, key: Data, nonce: Data) throws -> Data {
        let symmetricKey = SymmetricKey(data: key)
        switch self {
        case .aes256gcm, .aes128gcm:
            let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: nonce),
                                            ciphertext: ciphertext, tag: tag)
            return try AES.GCM.open(box, using: symmetricKey)
        case .chacha20poly1305:
            let box = try ChaChaPoly.SealedBox(nonce: ChaChaPoly.Nonce(data: nonce),
                                               ciphertext: ciphertext, tag: tag)
            return try ChaChaPoly.open(box, using: symmetricKey)
        }
    }
}

// MARK: - Shadowsocks AEAD 流

/// 实现 Shadowsocks AEAD 协议（aes-256-gcm / aes-128-gcm / chacha20-ietf-poly1305）。
/// 全部基于 CryptoKit，无任何第三方依赖。
///
/// 密钥体系（已对照 sing-box / shadowsocks-libev 源码确认）：
///   masterKey = EVP_BytesToKey(password, keyLen)         // MD5 迭代
///   subkey    = HKDF-SHA1(masterKey, salt, "ss-subkey", keyLen)   // 只输出 keyLen 字节
///   salt      = 随机 keyLen 字节，每个方向各一个
///   nonce     = 12 字节全 0 起始，每做一次 AEAD 运算按小端 +1
/// 数据帧：[加密的 2 字节长度][16 字节 tag][加密的 payload][16 字节 tag]
final class ShadowsocksStream: DuplexStream {

    private let base: DuplexStream
    private let reader: BufferedReader
    private let cipher: SSCipher
    private let masterKey: Data
    private let queue = DispatchQueue(label: "buddyvpn.ss")

    private static let maxChunk = 0x3FFF

    // 写方向
    private let wSalt: Data
    private var wKey: Data?
    private var wNonce = [UInt8](repeating: 0, count: 12)
    private var wSaltSent = false

    // 读方向
    private var rKey: Data?
    private var rNonce = [UInt8](repeating: 0, count: 12)
    private var rBuffer = Data()

    init?(base: DuplexStream, cipherName: String, password: String) {
        guard let cipher = SSCipher(name: cipherName) else { return nil }
        self.base = base
        self.reader = BufferedReader(base)
        self.cipher = cipher
        self.masterKey = Self.deriveMasterKey(password: password, keyLen: cipher.keyLength)

        var salt = [UInt8](repeating: 0, count: cipher.keyLength)
        for i in salt.indices { salt[i] = UInt8.random(in: 0...255) }
        self.wSalt = Data(salt)
    }

    // MARK: DuplexStream

    func send(_ data: Data, completion: @escaping (Error?) -> Void) {
        queue.async {

            var out = Data()
            if !self.wSaltSent {
                out.append(self.wSalt)
                // HKDF 只输出 keyLen 字节；nonce 从全 0 开始
                self.wKey = Self.hkdfSHA1(key: self.masterKey,
                                          salt: self.wSalt,
                                          info: Data("ss-subkey".utf8),
                                          length: self.cipher.keyLength)
                self.wNonce = [UInt8](repeating: 0, count: self.cipher.nonceLength)
                self.wSaltSent = true
            }
            guard let key = self.wKey else {
                completion(StreamError.protocolFailure("缺少会话密钥"))
                return
            }

            let start = data.startIndex
            var offset = 0
            do {
                while offset < data.count {
                    let end = min(offset + Self.maxChunk, data.count)
                    let chunk = Data(data[(start + offset)..<(start + end)])

                    // [2 字节长度 + tag] [payload + tag]
                    let lenPlain = Data([UInt8((chunk.count >> 8) & 0xFF), UInt8(chunk.count & 0xFF)])
                    let (lenCipher, lenTag) = try self.cipher.seal(lenPlain, key: key,
                                                                  nonce: Data(self.wNonce))
                    Self.increment(&self.wNonce)

                    let (pCipher, pTag) = try self.cipher.seal(chunk, key: key,
                                                               nonce: Data(self.wNonce))
                    Self.increment(&self.wNonce)

                    out.append(lenCipher)
                    out.append(lenTag)
                    out.append(pCipher)
                    out.append(pTag)

                    offset = end
                }
            } catch {
                completion(StreamError.protocolFailure("加密失败：\(error.localizedDescription)"))
                return
            }

            self.base.send(out, completion: completion)
        }
    }

    func read(_ completion: @escaping (Result<Data, Error>) -> Void) {
        queue.async {
            self.fillReadBuffer { result in
                switch result {
                case .failure(let e):
                    completion(.failure(e))
                case .success:
                    if self.rBuffer.isEmpty {
                        self.read(completion)
                    } else {
                        let out = self.rBuffer
                        self.rBuffer = Data()
                        completion(.success(out))
                    }
                }
            }
        }
    }

    func cancel() { base.cancel() }

    // MARK: - 读路径

    private func fillReadBuffer(completion: @escaping (Result<Void, Error>) -> Void) {
        if !rBuffer.isEmpty {
            completion(.success(()))
            return
        }
        guard rKey != nil else {
            reader.readExactly(cipher.keyLength) { result in
                switch result {
                case .failure(let e):
                    completion(.failure(e))
                case .success(let salt):
                    self.rKey = Self.hkdfSHA1(key: self.masterKey,
                                              salt: salt,
                                              info: Data("ss-subkey".utf8),
                                              length: self.cipher.keyLength)
                    self.rNonce = [UInt8](repeating: 0, count: self.cipher.nonceLength)
                    self.readChunk(completion: completion)
                }
            }
            return
        }
        readChunk(completion: completion)
    }

    private func readChunk(completion: @escaping (Result<Void, Error>) -> Void) {
        guard let key = rKey else {
            completion(.failure(StreamError.protocolFailure("缺少会话密钥")))
            return
        }
        let tagLen = cipher.tagLength

        reader.readExactly(2 + tagLen) { result in
            switch result {
            case .failure(let e):
                completion(.failure(e))
            case .success(let lenData):
                let bytes = [UInt8](lenData)
                guard bytes.count == 2 + tagLen else {
                    completion(.failure(StreamError.protocolFailure("长度块不完整")))
                    return
                }
                let lenCipher = Data(bytes[0..<2])
                let lenTag = Data(bytes[2..<(2 + tagLen)])
                do {
                    let plain = try self.cipher.open(lenCipher, tag: lenTag, key: key,
                                                     nonce: Data(self.rNonce))
                    Self.increment(&self.rNonce)
                    let pb = [UInt8](plain)
                    guard pb.count == 2 else {
                        completion(.failure(StreamError.protocolFailure("长度块长度错误")))
                        return
                    }
                    let n = Int(pb[0]) << 8 | Int(pb[1])
                    guard n > 0, n <= Self.maxChunk + 1 else {
                        completion(.failure(StreamError.protocolFailure("数据块长度异常 \(n)")))
                        return
                    }

                    self.reader.readExactly(n + tagLen) { payloadResult in
                        switch payloadResult {
                        case .failure(let e):
                            completion(.failure(e))
                        case .success(let payloadData):
                            let pb2 = [UInt8](payloadData)
                            guard pb2.count == n + tagLen else {
                                completion(.failure(StreamError.protocolFailure("数据块不完整")))
                                return
                            }
                            do {
                                let p = try self.cipher.open(Data(pb2[0..<n]),
                                                             tag: Data(pb2[n..<(n + tagLen)]),
                                                             key: key,
                                                             nonce: Data(self.rNonce))
                                Self.increment(&self.rNonce)
                                self.rBuffer.append(p)
                                completion(.success(()))
                            } catch {
                                completion(.failure(StreamError.protocolFailure("解密失败")))
                            }
                        }
                    }
                } catch {
                    completion(.failure(StreamError.protocolFailure("解密失败")))
                }
            }
        }
    }

    // MARK: - 密钥派生

    /// EVP_BytesToKey（MD5，无盐），与 Shadowsocks 兼容
    static func deriveMasterKey(password: String, keyLen: Int) -> Data {
        let pwd = Data(password.utf8)
        var out = Data()
        var last = Data()
        while out.count < keyLen {
            var input = Data()
            if !last.isEmpty { input.append(last) }
            input.append(pwd)
            let digest = Insecure.MD5.hash(data: input)
            last = Data(digest)
            out.append(last)
        }
        return Data(out.prefix(keyLen))
    }

    /// HKDF-SHA1（手动实现 extract + expand）
    static func hkdfSHA1(key: Data, salt: Data, info: Data, length: Int) -> Data {
        let prk = Data(HMAC<Insecure.SHA1>.authenticationCode(for: key, using: SymmetricKey(data: salt)))
        var out = Data()
        var t = Data()
        var counter: UInt8 = 1
        while out.count < length {
            var input = t
            input.append(info)
            input.append(counter)
            t = Data(HMAC<Insecure.SHA1>.authenticationCode(for: input, using: SymmetricKey(data: prk)))
            out.append(t)
            counter &+= 1
        }
        return Data(out.prefix(length))
    }

    /// 小端序计数器自增
    private static func increment(_ iv: inout [UInt8]) {
        var i = 0
        while i < iv.count {
            if iv[i] == 0xFF {
                iv[i] = 0
                i += 1
            } else {
                iv[i] += 1
                return
            }
        }
    }
}
