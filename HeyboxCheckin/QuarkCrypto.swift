import Foundation
import CryptoKit
import CommonCrypto

/// 夸克网盘的凭据信封。
///
/// 夸克的签到请求带一组 wg 三元组（`kps` / `sign` / `vcode`），服务端用它认出是哪个账号。
/// **这组参数不是抓包来的**：密钥和算法是公开协议，可以本地现算——
/// 移植自上游 `huututu939/heybox-checkin` 的 `QuarkCrypto.kt`，那一份又来自
/// `nircikt/magpie-kbot`（MIT）的 `wsg.mjs` / `signer.mjs`。
enum QuarkCrypto {

    /// 移动端信封密钥（网盘接口认这套）。
    static let secret = "64b6dab569294b3e99ad04e140b66302"

    /// PC 客户端那把密钥，留着备用（夸克随时可能换）。
    static let secretPC = "C88EAC2B-F07C-4FE2-ABDF-C8F049C46C7B"

    /// 信封头部的两字节大端序号。
    static let secureNo: UInt16 = 0x3714

    /// UOP 通道签名的固定盐。
    static let uopSalt = "cti30uk26JyjgDQI"

    static let secureNoHex = "3714"

    // MARK: - 基础摘要

    static func md5Hex(_ text: String) -> String {
        Insecure.MD5.hash(data: Data(text.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }

    static func hmacSha1Hex(key: String, text: String) -> String {
        let mac = HMAC<Insecure.SHA1>.authenticationCode(
            for: Data(text.utf8),
            using: SymmetricKey(data: Data(key.utf8))
        )
        return mac.map { String(format: "%02x", $0) }.joined()
    }

    /// UOP 通道签名：key 按**字典序**拼，真正发出去的 query 按插入顺序——两者不一样。
    static func uopSign(_ params: [String: String]) -> String {
        let text = params.keys.sorted()
            .map { "\($0)=\(params[$0] ?? "")" }
            .joined() + uopSalt
        return secureNoHex + hmacSha1Hex(key: secret, text: text)
    }

    // MARK: - 信封

    /// key 与 iv 都是密钥 MD5 的前 16 位（当 ASCII 用）。
    private static func keyIv(_ secret: String) -> [UInt8] {
        Array(md5Hex(secret).prefix(16).utf8)
    }

    /// 明文装信封：两字节序号 0x3714 + AES-128-CBC（PKCS7），整体 base64。
    static func encrypt(_ plain: String, secret: String = QuarkCrypto.secret) -> String? {
        let iv = keyIv(secret)
        let input = Data(plain.utf8)
        let capacity = input.count + kCCBlockSizeAES128
        var output = Data(count: capacity)
        // 容量与指针分开取，闭包里不再读 output，否则会重叠访问
        let result = output.withUnsafeMutableBytes { (outPtr: UnsafeMutableRawBufferPointer) -> (status: CCCryptorStatus, moved: Int) in
            var moved = 0
            let status = input.withUnsafeBytes { (inPtr: UnsafeRawBufferPointer) -> CCCryptorStatus in
                CCCrypt(
                    CCOperation(kCCEncrypt),
                    CCAlgorithm(kCCAlgorithmAES),
                    CCOptions(kCCOptionPKCS7Padding),
                    iv, iv.count,
                    iv,
                    inPtr.baseAddress, input.count,
                    outPtr.baseAddress, capacity,
                    &moved
                )
            }
            return (status, moved)
        }
        guard result.status == kCCSuccess else { return nil }
        var framed = Data([UInt8(secureNo >> 8), UInt8(secureNo & 0xFF)])
        framed.append(output.prefix(result.moved))
        return framed.base64EncodedString()
    }

    /// 拆信封。服务端响应体开头会带一段标记（常见是 `Nx`），
    /// base64 解出来会整体错位，所以原样与去掉前两个字符各试一次。
    static func decryptAny(_ value: String, secret: String = QuarkCrypto.secret) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidates = [trimmed, String(trimmed.dropFirst(2))]
        for candidate in candidates {
            if let text = decrypt(candidate, secret: secret) { return text }
        }
        return nil
    }

    private static func decrypt(_ base64: String, secret: String) -> String? {
        guard let raw = Data(base64Encoded: base64, options: [.ignoreUnknownCharacters]), raw.count > 18 else {
            return nil
        }
        let body = raw.subdata(in: 2..<raw.count)
        let iv = keyIv(secret)
        let capacity = body.count + kCCBlockSizeAES128
        var output = Data(count: capacity)
        let result = output.withUnsafeMutableBytes { (outPtr: UnsafeMutableRawBufferPointer) -> (status: CCCryptorStatus, moved: Int) in
            var moved = 0
            let status = body.withUnsafeBytes { (inPtr: UnsafeRawBufferPointer) -> CCCryptorStatus in
                CCCrypt(
                    CCOperation(kCCDecrypt),
                    CCAlgorithm(kCCAlgorithmAES),
                    CCOptions(kCCOptionPKCS7Padding),
                    iv, iv.count,
                    iv,
                    inPtr.baseAddress, body.count,
                    outPtr.baseAddress, capacity,
                    &moved
                )
            }
            return (status, moved)
        }
        guard result.status == kCCSuccess else { return nil }
        return String(data: output.prefix(result.moved), encoding: .utf8)
    }

    // MARK: - 现算三元组

    struct Wg {
        let kps: String
        let sign: String
        let vcode: String
    }

    /// `vcode` 是当前毫秒时间戳；换一组就是换一次身份，签到前现算即可，不用缓存。
    static func mint(ticket: String, uid: String, nickname: String, vcode: String) -> Wg? {
        guard let kps = encrypt("token=\(ticket)&uid=\(uid)&nickname=\(nickname)") else { return nil }
        let source = String(vcode.prefix(5)) + ticket + uid + nickname + String(vcode.suffix(1))
        guard let sign = encrypt(md5Hex(source).uppercased()) else { return nil }
        return Wg(kps: kps, sign: sign, vcode: vcode)
    }

    /// 备用密钥的指纹，排查「服务端换了哪一套」时用。
    static func pcSecretFingerprint() -> String {
        String(md5Hex(secretPC).prefix(8))
    }
}
