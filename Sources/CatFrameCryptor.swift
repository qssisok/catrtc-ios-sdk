// CatFrameCryptor.swift
// 按 kb/02-audio-quality-and-3a-spec.md 第五节实现 PBKDF2-HMAC-SHA256 (1000 次迭代) 与 AES-128-GCM 媒体帧端到端加密。
// 与 Go 服务端 server/internal/audio/e2ee.go 帧尾部布局 [unencryptedHeader][ciphertext + 16B Tag][IV(12B)][IVLen(1B)][KeyIndex(1B)] 字节级兼容。

import Foundation
import CryptoKit
import CommonCrypto

public enum CatFrameCryptorError: Error {
    case invalidKeyLength
    case keyDerivationFailed
    case authenticationFailed
}

public struct CatFrameCryptor: Sendable {
    public static let pbkdf2Iterations: UInt32 = 1000
    public static let aes128KeyByteCount = 16
    public static let gcmNonceByteCount = 12
    public static let gcmTagByteCount = 16

    // LiveKit's provider applies its own PBKDF2. Pass it the original material exactly once.
    let passphrase: String
    let salt: String
    private let symmetricKey: SymmetricKey
    public let rawKeyData: Data

    public init(passphrase: String, salt: String) throws {
        let derived = try Self.deriveAES128Key(passphrase: passphrase, salt: salt)
        self.passphrase = passphrase
        self.salt = salt
        self.rawKeyData = derived
        self.symmetricKey = SymmetricKey(data: derived)
    }

    public static func deriveAES128Key(passphrase: String, salt: String) throws -> Data {
        let passwordBytes = Array(passphrase.utf8)
        let saltBytes = Array(salt.utf8)
        var derivedBytes = [UInt8](repeating: 0, count: aes128KeyByteCount)

        let status = CCKeyDerivationPBKDF(
            CCPBKDFAlgorithm(kCCPBKDF2),
            passwordBytes,
            passwordBytes.count,
            saltBytes,
            saltBytes.count,
            CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
            pbkdf2Iterations,
            &derivedBytes,
            aes128KeyByteCount
        )
        guard status == kCCSuccess else {
            throw CatFrameCryptorError.keyDerivationFailed
        }
        return Data(derivedBytes)
    }

    /// 加密 Opus 音频载荷（保留 RTP Header 与 RFC 6464 AudioLevel 扩展明文，仅加密媒体 Payload）。
    public func encryptOpusPayload(_ plainPayload: Data, keyIndex: UInt8 = 0, unencryptedHeaderBytes: Int = 0) throws -> Data {
        let headerLen = max(0, min(unencryptedHeaderBytes, plainPayload.count))
        let headerData = plainPayload.prefix(headerLen)
        let bodyData = plainPayload.dropFirst(headerLen)

        let nonce = AES.GCM.Nonce()
        let nonceData = Data(nonce)
        let sealedBox = try AES.GCM.seal(bodyData, using: symmetricKey, nonce: nonce, authenticating: headerData)

        var out = Data(capacity: headerLen + sealedBox.ciphertext.count + Self.gcmTagByteCount + Self.gcmNonceByteCount + 2)
        out.append(headerData)
        out.append(sealedBox.ciphertext)
        out.append(sealedBox.tag)
        out.append(nonceData)
        out.append(UInt8(nonceData.count))
        out.append(keyIndex)
        return out
    }

    /// 解密远端加密 Opus 载荷（自动兼容 0 字节或 1 字节 Opus TOC 明文头）。
    public func decryptOpusPayload(_ encryptedPayload: Data) throws -> Data {
        guard encryptedPayload.count >= Self.gcmTagByteCount + 4 else {
            throw CatFrameCryptorError.authenticationFailed
        }

        let bytes = [UInt8](encryptedPayload)
        let ivLen = Int(bytes[bytes.count - 2])
        guard ivLen > 0, ivLen <= 16, bytes.count >= ivLen + 2 + Self.gcmTagByteCount else {
            throw CatFrameCryptorError.authenticationFailed
        }

        let ivStart = bytes.count - 2 - ivLen
        let nonceData = Data(bytes[ivStart ..< (ivStart + ivLen)])
        let nonce = try AES.GCM.Nonce(data: nonceData)
        let frameBody = bytes[0 ..< ivStart]

        for unenc in [0, 1] {
            guard frameBody.count >= unenc + Self.gcmTagByteCount else { continue }
            let aad = Data(frameBody[0 ..< unenc])
            let tagStart = frameBody.count - Self.gcmTagByteCount
            let ciphertext = Data(frameBody[unenc ..< tagStart])
            let tag = Data(frameBody[tagStart ..< frameBody.count])

            if let sealed = try? AES.GCM.SealedBox(nonce: nonce, ciphertext: ciphertext, tag: tag),
               let plain = try? AES.GCM.open(sealed, using: symmetricKey, authenticating: aad) {
                var result = Data(capacity: unenc + plain.count)
                result.append(aad)
                result.append(plain)
                return result
            }
        }
        throw CatFrameCryptorError.authenticationFailed
    }
}
