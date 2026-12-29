import Foundation
import Security

/// 钥匙串读写的最小封装。账号列表和设备令牌都放这里，不进 UserDefaults。
enum KeychainStore {

    private static let service = "cn.heybox.checkin"

    /// 写入失败的原因。
    ///
    /// 以前的实现是「先 `SecItemDelete` 再 `SecItemAdd`，两条都不看返回值」：
    /// 删成功了、写失败了，旧凭据已经没了，用户下次打开就是账号凭空消失，
    /// 而且没有任何提示。现在改成**先 `SecItemUpdate` 再 `SecItemAdd`**，
    /// 写不进去时旧值原样保留，错误抛给界面弹窗。
    enum WriteError: LocalizedError {
        case status(OSStatus)

        var errorDescription: String? {
            switch self {
            case .status(let code):
                let detail = SecCopyErrorMessageString(code, nil) as String? ?? "未知错误"
                return "钥匙串写入失败（\(code)：\(detail)）。原来的登录信息没被动过，可以再试一次。"
            }
        }
    }

    /// 写入并确认结果。已有条目走 Update，没有才 Add。
    @discardableResult
    static func write(_ value: String, account: String) -> Result<Void, WriteError> {
        let data = Data(value.utf8)
        let query = baseQuery(account: account)
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]

        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess { return .success(()) }
        // 只有「没这条」才该去 Add；其它错误（例如数据保护锁着）直接上报，
        // 不要接着 Add，那样只会在同一个错误上再失败一次。
        guard updateStatus == errSecItemNotFound else {
            return .failure(.status(updateStatus))
        }

        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let addStatus = SecItemAdd(add as CFDictionary, nil)
        if addStatus == errSecSuccess { return .success(()) }
        return .failure(.status(addStatus))
    }

    static func read(account: String) -> String? {
        var query = baseQuery(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    static func delete(account: String) -> Bool {
        let status = SecItemDelete(baseQuery(account: account) as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }

    private static func baseQuery(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }
}
