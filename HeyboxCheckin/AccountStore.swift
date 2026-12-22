import Foundation

/// 一个已登录的小黑盒账号。config 里含 pkey（等价于登录凭据），整体只存钥匙串。
struct StoredAccount: Codable, Identifiable {
    var config: HeyboxConfig
    var alias: String
    var addedAt: Date

    var id: String { config.session.heyboxId }

    var displayName: String {
        alias.isEmpty ? "小黑盒 \(config.session.heyboxId)" : alias
    }

    /// 列表里的副标题：ID + 手机号不一定有，就只显示 ID。
    var subtitle: String {
        "ID \(config.session.heyboxId)"
    }
}

/// 多账号存储。账号列表序列化后放钥匙串单条，活动账号 id 放 UserDefaults。
enum AccountStore {

    private static let listAccount = "heybox-accounts"
    private static let activeKey = "heybox-active-account"
    private static let legacyAccount = "heybox-config"

    // MARK: - 读

    static func all() -> [StoredAccount] {
        migrateLegacyIfNeeded()
        guard let text = KeychainStore.read(account: listAccount),
              let data = text.data(using: .utf8),
              var list = try? JSONDecoder().decode([StoredAccount].self, from: data) else {
            return []
        }
        list.sort { $0.addedAt < $1.addedAt }
        return list
    }

    static var activeId: String? {
        UserDefaults.standard.string(forKey: activeKey)
    }

    static func active() -> StoredAccount? {
        let list = all()
        guard !list.isEmpty else { return nil }
        if let id = activeId, let match = list.first(where: { $0.id == id }) {
            return match
        }
        // 活动账号被删掉或从没设过，就退回第一个。
        setActive(list[0].id)
        return list[0]
    }

    static func activeConfig() -> HeyboxConfig? {
        active()?.config
    }

    static func find(_ id: String) -> StoredAccount? {
        all().first { $0.id == id }
    }

    static var isEmpty: Bool { all().isEmpty }

    // MARK: - 写

    /// 新增或更新账号（同 ID 视为同一账号，只刷新凭据）。
    @discardableResult
    static func upsert(_ config: HeyboxConfig, alias: String? = nil) -> StoredAccount {
        var list = all()
        let id = config.session.heyboxId
        let index: Int

        if let existing = list.firstIndex(where: { $0.id == id }) {
            list[existing].config = config
            if let alias, !alias.isEmpty { list[existing].alias = alias }
            index = existing
        } else {
            let name = (alias?.isEmpty == false) ? alias! : defaultAlias(id)
            list.append(StoredAccount(config: config, alias: name, addedAt: Date()))
            index = list.count - 1
        }

        save(list)
        setActive(id)
        return list[index]
    }

    static func remove(_ id: String) {
        var list = all()
        list.removeAll { $0.id == id }
        save(list)
        if activeId == id {
            if let first = list.first {
                setActive(first.id)
            } else {
                UserDefaults.standard.removeObject(forKey: activeKey)
            }
        }
    }

    static func setActive(_ id: String) {
        UserDefaults.standard.set(id, forKey: activeKey)
    }

    static func rename(_ id: String, alias: String) {
        var list = all()
        guard let index = list.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = alias.trimmingCharacters(in: .whitespacesAndNewlines)
        list[index].alias = trimmed.isEmpty ? defaultAlias(id) : trimmed
        save(list)
    }

    static func defaultAlias(_ heyboxId: String) -> String {
        let tail = heyboxId.count > 4 ? String(heyboxId.suffix(4)) : heyboxId
        return "小黑盒 \(tail)"
    }

    private static func save(_ list: [StoredAccount]) {
        guard let data = try? JSONEncoder().encode(list),
              let text = String(data: data, encoding: .utf8) else { return }
        KeychainStore.write(text, account: listAccount)
    }

    /// 0.3.x 及更早版本只有一个账号，存在 heybox-config 里；升级后自动搬进列表。
    private static func migrateLegacyIfNeeded() {
        guard KeychainStore.read(account: listAccount) == nil,
              let text = KeychainStore.read(account: legacyAccount),
              let data = text.data(using: .utf8),
              let config = try? JSONDecoder().decode(HeyboxConfig.self, from: data) else {
            return
        }
        let account = StoredAccount(
            config: config,
            alias: defaultAlias(config.session.heyboxId),
            addedAt: Date()
        )
        save([account])
        setActive(account.id)
        KeychainStore.delete(account: legacyAccount)
    }
}
