import Foundation
import Security

/// 登录态与设备令牌的本地存储。
/// 存的是 pkey、设备令牌这类等价于账号凭据的东西，所以放钥匙串，不进 UserDefaults。
enum SessionStore {

    private static let service = "cn.heybox.checkin"
    private static let configAccount = "heybox-config"
    private static let tokenAccount = "heybox-device-token"

    // MARK: - 登录态

    static func save(_ config: HeyboxConfig) {
        guard let data = try? JSONEncoder().encode(config),
              let text = String(data: data, encoding: .utf8) else { return }
        write(text, account: configAccount)
    }

    static func load() -> HeyboxConfig? {
        guard let text = read(account: configAccount),
              let data = text.data(using: .utf8),
              let config = try? JSONDecoder().decode(HeyboxConfig.self, from: data) else {
            return nil
        }
        return config
    }

    static func clear() {
        delete(account: configAccount)
    }

    static var hasSession: Bool { load() != nil }

    // MARK: - 设备令牌

    /// 数美令牌跑一次要十几秒，拿到就存，重试时不必再跑。
    static func saveToken(_ token: String) {
        write(token, account: tokenAccount)
    }

    static func cachedToken() -> String? {
        guard let token = read(account: tokenAccount), HeyboxCrypto.isValidToken(token) else {
            return nil
        }
        return token
    }

    // MARK: - 钥匙串读写

    private static func baseQuery(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    private static func write(_ value: String, account: String) {
        let data = Data(value.utf8)
        SecItemDelete(baseQuery(account: account) as CFDictionary)

        var add = baseQuery(account: account)
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }

    private static func read(account: String) -> String? {
        var query = baseQuery(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func delete(account: String) {
        SecItemDelete(baseQuery(account: account) as CFDictionary)
    }
}
