import Foundation

/// 登录态落盘与设备令牌的本地存储。
/// 账号本身都在 AccountStore，这里只管「保存一次登录」和数美令牌缓存。
enum SessionStore {

    private static let tokenAccount = "heybox-device-token"

    // MARK: - 登录

    /// 登录成功把凭据存进账号列表（同一个 ID 只刷新凭据）。
    /// 返回 false 表示钥匙串没写进去，调用方要提示用户。
    @discardableResult
    static func save(_ config: HeyboxConfig) -> Bool {
        AccountStore.upsert(config) != nil
    }

    // MARK: - 设备令牌

    /// 数美令牌跑一次要十几秒，拿到就存，重试时不必再跑。
    /// 这只是缓存，写不进去不影响本次登录，记一条警告就够。
    @discardableResult
    static func saveToken(_ token: String) -> Bool {
        if case .failure(let error) = KeychainStore.write(token, account: tokenAccount) {
            LogStore.warn("token", "设备令牌缓存写入失败：\(error.localizedDescription)")
            return false
        }
        return true
    }

    static func cachedToken() -> String? {
        guard let token = KeychainStore.read(account: tokenAccount),
              HeyboxCrypto.isValidToken(token) else {
            return nil
        }
        return token
    }
}
