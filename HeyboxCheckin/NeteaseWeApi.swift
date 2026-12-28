import Foundation
import CommonCrypto
import Security

/// 网易云 web 端接口的加密（社区叫 weapi）。照上游 `WeApi.kt` 1:1 搬。
///
/// 请求体是两个字段：`params`（加密后的 JSON）和 `encSecKey`（加密后的随机密钥）：
/// 1. 取一个 16 位随机字符串 `secret`
/// 2. 用固定 key `0CoJUm6Qyw8W8jud` 把 JSON 做一次 AES-128-CBC，输出 Base64
/// 3. 用 `secret` 再做一次 AES-128-CBC，输出 Base64 —— 这是 `params`
/// 4. 把 `secret` **倒序**后用 RSA 公钥做纯模幂（不做填充），输出 256 位十六进制 —— 这是 `encSecKey`
///
/// 常量是网易云前端公开的，接口本身是私有协议：只在「领黑胶乐签成长值」这类低频请求上用。
enum NeteaseWeApi {

    /// 两层 AES 共用的 IV。
    static let iv = "0102030405060708"

    /// 第一层 AES 的固定 key。
    static let presetKey = "0CoJUm6Qyw8W8jud"

    /// 网易云前端公开的 1024 位 RSA 公钥（SubjectPublicKeyInfo 形式）。
    static let publicKeyBase64 = "MIGfMA0GCSqGSIb3DQEBAQUAA4GNADCBiQKBgQDgtQn2JZ34ZC28NWYpAUd98iZ37BUrX/aKzmFbt7clFSs6sXqHauqKWqdtLkF2KexO40H1YTX8z2lSgBBOAxLsvaklV8k4cBFK9snQXE9/DDaFt6Rr7iVZMldczhC0JNgTz+SHXT6CBHuX3e9SdB1Ua44oncaTWz7OBGLbCiK45wIDAQAB"

    /// 加密后的请求体：`params` 与 `encSecKey`。
    /// `secret` 可注入，留给单测对齐参考向量；正常调用取 16 位随机串。
    static func encrypt(_ payload: String, secret: String = randomKey()) -> [String: String] {
        let first = aesCbcBase64(key: presetKey, text: payload)
        let second = aesCbcBase64(key: secret, text: first)
        return [
            "params": second,
            "encSecKey": rsaEncrypt(String(secret.reversed())),
        ]
    }

    /// 16 位随机字母数字。
    static func randomKey() -> String {
        let chars = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        return String((0..<16).map { _ in chars[Int.random(in: 0..<chars.count)] })
    }

    /// AES-128-CBC + PKCS7 填充，输出 Base64。空的返回值表示加密失败。
    static func aesCbcBase64(key: String, text: String) -> String {
        let keyData = Data(key.utf8)
        let ivData = Data(iv.utf8)
        let input = Data(text.utf8)
        let capacity = input.count + kCCBlockSizeAES128
        var output = Data(count: capacity)
        let result = output.withUnsafeMutableBytes { (outPtr: UnsafeMutableRawBufferPointer) -> (status: CCCryptorStatus, moved: Int) in
            var moved = 0
            let status = input.withUnsafeBytes { (inPtr: UnsafeRawBufferPointer) -> CCCryptorStatus in
                keyData.withUnsafeBytes { (keyPtr: UnsafeRawBufferPointer) -> CCCryptorStatus in
                    ivData.withUnsafeBytes { (ivPtr: UnsafeRawBufferPointer) -> CCCryptorStatus in
                        CCCrypt(
                            CCOperation(kCCEncrypt),
                            CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(kCCOptionPKCS7Padding),
                            keyPtr.baseAddress, keyData.count,
                            ivPtr.baseAddress,
                            inPtr.baseAddress, input.count,
                            outPtr.baseAddress, capacity,
                            &moved
                        )
                    }
                }
            }
            return (status, moved)
        }
        guard result.status == kCCSuccess, result.moved > 0 else { return "" }
        return output.prefix(result.moved).base64EncodedString()
    }

    private static var cachedKey: SecKey?

    /// 取出可用的 RSA 公钥。`SecKeyCreateWithData` 要裸 PKCS#1，给的是 SPKI，
    /// 需要剥掉前面 AlgorithmIdentifier 与 BIT STRING 的头（03 81 8D 00）。
    private static func rsaPublicKey() -> SecKey? {
        if let cachedKey { return cachedKey }
        guard let spki = Data(base64Encoded: publicKeyBase64) else { return nil }
        let marker = Data([0x03, 0x81, 0x8D, 0x00])
        guard let range = spki.range(of: marker) else { return nil }
        let body = spki.subdata(in: range.upperBound..<spki.count)
        let attrs: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass as String: kSecAttrKeyClassPublic,
            kSecAttrKeySizeInBits as String: 1024,
        ]
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateWithData(body as CFData, attrs as CFDictionary, &error) else {
            return nil
        }
        cachedKey = key
        return key
    }

    /// RSA 公钥纯模幂（不做填充），输出定长 256 位十六进制。
    /// 明文只有 16 字节，远小于模数；用 `.rsaEncryptionRaw` 才是「不填充」的纯模幂。
    static func rsaEncrypt(_ plain: String) -> String {
        guard let key = rsaPublicKey() else { return "" }
        var error: Unmanaged<CFError>?
        guard let cipher = SecKeyCreateEncryptedData(key, .rsaEncryptionRaw, Data(plain.utf8) as CFData, &error) else {
            return ""
        }
        return (cipher as Data).map { String(format: "%02x", $0) }.joined()
    }
}