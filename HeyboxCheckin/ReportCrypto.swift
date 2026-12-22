import Foundation
import CommonCrypto

/// 分享行为上报的加密体，逐字节对齐上游 HeyboxProtocol.encryptReport：
/// 8 字节随机 key → hex 当 AES-128 密钥 → 内容 gzip → AES/CBC/PKCS7 → Base64（76 字符折行）。
struct ReportPayload {
    let data: String
    let key: String
    let sid: String
    let time: String
}

enum ReportCrypto {

    /// 上游 AES_IV 是固定字符串，不是随机 IV。
    static let aesIV = Array("abcdefghijklmnop".utf8)

    static func encryptReport(eventsJson: String, time: String? = nil) throws -> ReportPayload {
        let stamp = time ?? String(Int64(Date().timeIntervalSince1970))
        var keyBytes = [UInt8](repeating: 0, count: 8)
        for i in 0..<8 { keyBytes[i] = UInt8.random(in: 0...255) }
        let aesKey = keyBytes.map { String(format: "%02x", $0) }.joined()

        let plain = Array(eventsJson.utf8)
        let gzipped = gzip(plain)
        guard let cipher = aesCBCEncrypt(key: Array(aesKey.utf8), iv: aesIV, data: gzipped) else {
            throw HeyboxError.response("AES 加密失败")
        }

        let data = androidBase64(cipher)
        let wrappedKey = try HeyboxCrypto.rsaEncryptBase64(Data(aesKey.utf8))
        let sid = md5Hex(wrappedKey + stamp) + md5Hex(data)
        return ReportPayload(data: data, key: wrappedKey, sid: sid, time: stamp)
    }

    // MARK: - Base64（76 字符折行，每行含结尾换行）

    static func androidBase64(_ bytes: [UInt8]) -> String {
        let raw = Data(bytes).base64EncodedString()
        if raw.isEmpty { return "" }
        var out = ""
        var index = raw.startIndex
        while index < raw.endIndex {
            let end = raw.index(index, offsetBy: 76, limitedBy: raw.endIndex) ?? raw.endIndex
            out += raw[index..<end]
            out += "\n"
            index = end
        }
        return out
    }

    // MARK: - MD5

    static func md5Hex(_ text: String) -> String {
        let bytes = Array(text.utf8)
        var digest = [UInt8](repeating: 0, count: Int(CC_MD5_DIGEST_LENGTH))
        CC_MD5(bytes, CC_LONG(bytes.count), &digest)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - AES-128-CBC + PKCS7

    static func aesCBCEncrypt(key: [UInt8], iv: [UInt8], data: [UInt8]) -> [UInt8]? {
        let capacity = data.count + kCCBlockSizeAES128
        var output = [UInt8](repeating: 0, count: capacity)
        var moved = 0
        let status = output.withUnsafeMutableBytes { outBuffer -> CCCryptorStatus in
            guard let outBase = outBuffer.baseAddress else { return CCCryptorStatus(kCCMemoryFailure) }
            return data.withUnsafeBytes { inBuffer -> CCCryptorStatus in
                guard let inBase = inBuffer.baseAddress else { return CCCryptorStatus(kCCMemoryFailure) }
                return CCCrypt(
                    CCOperation(kCCEncrypt),
                    CCAlgorithm(kCCAlgorithmAES),
                    CCOptions(kCCOptionPKCS7Padding),
                    key, key.count,
                    iv,
                    inBase, data.count,
                    outBase, capacity,
                    &moved
                )
            }
        }
        guard status == CCCryptorStatus(kCCSuccess) else { return nil }
        return Array(output[0..<moved])
    }

    // MARK: - gzip

    /// 按 RFC 1952 打包：10 字节头 + DEFLATE 块 + CRC32 + ISIZE。
    /// 该 JSON 只有几百字节，直接用 DEFLATE 的 stored（不压缩）块，输出仍是合法 gzip 流，
    /// 服务端 GZIPInputStream 能正常解压，也避免链接 zlib 带来的编译差异。
    static func gzip(_ input: [UInt8]) -> [UInt8] {
        var out: [UInt8] = [0x1f, 0x8b, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xff]
        let maxBlock = 65535
        var index = 0
        repeat {
            let remain = input.count - index
            let size = min(remain, maxBlock)
            let isLast = index + size >= input.count
            out.append(isLast ? 0x01 : 0x00)
            out.append(UInt8(size & 0xff))
            out.append(UInt8((size >> 8) & 0xff))
            let nlen = UInt16(~size & 0xffff)
            out.append(UInt8(nlen & 0xff))
            out.append(UInt8((nlen >> 8) & 0xff))
            if size > 0 { out.append(contentsOf: input[index..<(index + size)]) }
            index += size
        } while index < input.count

        let crc = crc32(input)
        out.append(contentsOf: [
            UInt8(crc & 0xff), UInt8((crc >> 8) & 0xff),
            UInt8((crc >> 16) & 0xff), UInt8((crc >> 24) & 0xff),
        ])
        let isize = UInt32(truncatingIfNeeded: input.count)
        out.append(contentsOf: [
            UInt8(isize & 0xff), UInt8((isize >> 8) & 0xff),
            UInt8((isize >> 16) & 0xff), UInt8((isize >> 24) & 0xff),
        ])
        return out
    }

    /// 标准 CRC32（与小黑盒签名里那两个自定义反射 CRC 无关）。
    static func crc32(_ bytes: [UInt8]) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in bytes {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                if crc & 1 != 0 {
                    crc = (crc >> 1) ^ 0xEDB8_8320
                } else {
                    crc >>= 1
                }
            }
        }
        return ~crc
    }
}
