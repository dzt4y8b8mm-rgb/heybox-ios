import Foundation

/// 登录态落盘与设备令牌的本地存储。
/// 账号本身都在 AccountStore，这里只管「保存一次登录」和数美令牌缓存。
enum SessionStore {

    private static let tokenAccount = "heybox-device-token"

    // MARK: - 登录

    /// 登录成功把凭据存进账号列表（同一个 ID 只刷新凭据）。
    static func save(_ config: HeyboxConfig) {
        AccountStore.upsert(config)
    }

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
