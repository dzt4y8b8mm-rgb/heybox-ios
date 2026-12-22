import Foundation

/// 登录态与设备令牌的本地存储。
/// 账号现在支持多个，实际都放在 AccountStore；这里保留一层薄封装，
/// 让「当前账号」的读写调用点不必到处改。
enum SessionStore {

    private static let tokenAccount = "heybox-device-token"

    // MARK: - 当前账号

    /// 保存即代表「这个账号已登录」，并且自动设为当前账号。
    static func save(_ config: HeyboxConfig) {
        AccountStore.upsert(config)
    }

    static func load() -> HeyboxConfig? {
        AccountStore.activeConfig()
    }

    /// 只移除当前账号，其他账号保留。
    static func clear() {
        guard let id = AccountStore.activeId else { return }
        AccountStore.remove(id)
    }

    static var hasSession: Bool { AccountStore.activeConfig() != nil }

    // MARK: - 设备令牌

    /// 数美令牌跑一次要十几秒，拿到就存，重试时不必再跑。
    static func saveToken(_ token: String) {
        KeychainStore.write(token, account: tokenAccount)
    }

    static func cachedToken() -> String? {
        guard let token = KeychainStore.read(account: tokenAccount),
              HeyboxCrypto.isValidToken(token) else {
            return nil
        }
        return token
    }
}
