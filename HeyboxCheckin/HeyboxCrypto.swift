import Foundation
import Security

/// 登录用加密工具。移植自 heybox-checkin 的 HeyboxCrypto（MIT）。
enum HeyboxCrypto {

    /// 官方 APP 内置的 RSA 公钥（SubjectPublicKeyInfo 形式）。
    private static let publicKeyBase64 = """
    MIGfMA0GCSqGSIb3DQEBAQUAA4GNADCBiQKBgQDZgjVwAiKTjZ55nG+mW6r3TSU4ECvNYqDMIS/bhCj2QaH5GI/KZb2TBp+CBvUj9SLFnmJQ0kzHzHoGZCQ88VevCffF7JePGF9cmKQqotlfTKbV4oxV5iLz7JSG6b/Vg7AXtrTolNtWsa8HiB0tI0YClYaQlOXm4UxLeSxQwSFETwIDAQAB
    """

    private static var cachedKey: SecKey?

    /// 取出可用的 RSA 公钥。SecKeyCreateWithData 要的是裸 PKCS#1，
    /// 而这里给的是 SPKI，需要剥掉固定 24 字节的 DER 头。
    private static func rsaPublicKey() -> SecKey? {
        if let cachedKey { return cachedKey }
        let compact = publicKeyBase64.components(separatedBy: .whitespacesAndNewlines).joined()
        guard let spki = Data(base64Encoded: compact) else { return nil }

        // 结构：30 81 9F | 30 0D 06 09 ... | 03 81 8D 00 | PKCS#1
        var body = spki
        if spki.count > 24, spki[24] == 0x30 {
            body = spki.subdata(in: 24..<spki.count)
        } else if let range = spki.range(of: Data([0x03, 0x81, 0x8D, 0x00])) {
            body = spki.subdata(in: range.upperBound..<spki.count)
        }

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

    /// 与 Android 端一致的 Base64：每 76 字符换行，末尾补一个换行。
    static func androidBase64(_ data: Data) -> String {
        let b64 = data.base64EncodedString()
        if b64.isEmpty { return "" }
        var out = ""
        var index = b64.startIndex
        while index < b64.endIndex {
            let end = b64.index(index, offsetBy: 76, limitedBy: b64.endIndex) ?? b64.endIndex
            out += b64[index..<end]
            out += "\n"
            index = end
        }
        return out
    }

    /// RSA/ECB/PKCS1Padding 加密后转 Base64。
    static func rsaEncryptBase64(_ plain: Data) throws -> String {
        guard let key = rsaPublicKey() else {
            throw HeyboxError.crypto("RSA 公钥不可用")
        }
        var error: Unmanaged<CFError>?
        guard let cipher = SecKeyCreateEncryptedData(key, .rsaEncryptionPKCS1, plain as CFData, &error) else {
            let message = (error?.takeRetainedValue() as Error?)?.localizedDescription ?? "未知错误"
            throw HeyboxError.crypto("RSA 加密失败：\(message)")
        }
        return androidBase64(cipher as Data)
    }

    /// 手机号加密：官方要求带 +86 / +区号前缀。
    static func encryptPhone(_ phone: String) throws -> String {
        try rsaEncryptBase64(Data(phone.utf8))
    }

    /// 手机号规范化：纯 11 位国内号码补 +86，其余必须自带 + 前缀。
    static func normalizePhone(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.range(of: "^1[3-9]\\d{9}$", options: .regularExpression) != nil {
            return "+86" + trimmed
        }
        if trimmed.range(of: "^\\+[1-9]\\d{7,14}$", options: .regularExpression) != nil {
            return trimmed
        }
        throw HeyboxError.input("手机号格式不正确，海外号码请带 + 和国家区号")
    }

    /// 设备令牌校验：数美返回的 token 固定以 B 开头、共 89 位。
    static func isValidToken(_ token: String) -> Bool {
        token.range(of: "^B[A-Za-z0-9+/=_-]{88}$", options: .regularExpression) != nil
    }
}
