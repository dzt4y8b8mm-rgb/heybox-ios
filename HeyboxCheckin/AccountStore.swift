import Foundation

/// 一个已登录的小黑盒账号。config 里含 pkey（等价于登录凭据），整体只存钥匙串。
struct StoredAccount: Codable, Identifiable {
    var config: HeyboxConfig
    var alias: String
    var addedAt: Date
    /// 是否参与签到任务。关掉后一键执行（含快捷指令自动化）会跳过这个账号，
    /// 手动进它的详情页仍可以单独执行一次。
    var enabled: Bool

    var id: String { config.session.heyboxId }

    init(config: HeyboxConfig, alias: String, addedAt: Date, enabled: Bool = true) {
        self.config = config
        self.alias = alias
        self.addedAt = addedAt
        self.enabled = enabled
    }

    private enum CodingKeys: String, CodingKey {
        case config, alias, addedAt, enabled
    }

    /// 0.5.0 及更早版本没有 enabled 字段，读出来默认启用。
    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        config = try box.decode(HeyboxConfig.self, forKey: .config)
        alias = try box.decode(String.self, forKey: .alias)
        addedAt = try box.decode(Date.self, forKey: .addedAt)
        enabled = try box.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
    }

    var displayName: String {
        alias.isEmpty ? "小黑盒 \(config.session.heyboxId)" : alias
    }

    /// 列表里的副标题：ID + 手机号不一定有，就只显示 ID。
    /// 列表里只给遮过的 id；完整 id 在二级页显示。
    var subtitle: String {
        "ID \(config.session.heyboxId.maskedId)"
    }
}

/// 多账号存储。账号列表序列化后放钥匙串单条。
/// 没有「当前账号」概念：所有执行都按账号 id 走，一键执行跑全部启用账号。
enum AccountStore {

    private static let listAccount = "heybox-accounts"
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

    static func find(_ id: String) -> StoredAccount? {
        all().first { $0.id == id }
    }

    static var isEmpty: Bool { all().isEmpty }

    // MARK: - 写

    /// 新增或更新账号（同 ID 视为同一账号，只刷新凭据）。
    /// 返回 nil 表示钥匙串没写进去——调用方要弹窗，不能当成添加成功。
    @discardableResult
    static func upsert(_ config: HeyboxConfig, alias: String? = nil) -> StoredAccount? {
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

        guard save(list) else { return nil }
        return list[index]
    }

    @discardableResult
    static func remove(_ id: String) -> Bool {
        var list = all()
        list.removeAll { $0.id == id }
        return save(list)
    }

    /// 开 / 关某个账号是否参与签到任务。
    @discardableResult
    static func setEnabled(_ id: String, _ enabled: Bool) -> Bool {
        var list = all()
        guard let index = list.firstIndex(where: { $0.id == id }) else { return false }
        list[index].enabled = enabled
        return save(list)
    }

    /// 参与签到任务的账号，按添加顺序。快捷指令和多账号一键执行只用这一批。
    static func enabled() -> [StoredAccount] {
        all().filter { $0.enabled }
    }

    @discardableResult
    static func rename(_ id: String, alias: String) -> Bool {
        var list = all()
        guard let index = list.firstIndex(where: { $0.id == id }) else { return false }
        let trimmed = alias.trimmingCharacters(in: .whitespacesAndNewlines)
        list[index].alias = trimmed.isEmpty ? defaultAlias(id) : trimmed
        return save(list)
    }

    static func defaultAlias(_ heyboxId: String) -> String {
        let tail = heyboxId.count > 4 ? String(heyboxId.suffix(4)) : heyboxId
        return "小黑盒 \(tail)"
    }

    private static func save(_ list: [StoredAccount]) -> Bool {
        guard let data = try? JSONEncoder().encode(list),
              let text = String(data: data, encoding: .utf8) else { return false }
        if case .failure(let error) = KeychainStore.write(text, account: listAccount) {
            LogStore.error("keychain", "账号列表写入失败：\(error.localizedDescription)")
            return false
        }
        return true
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
        guard save([account]) else { return }
        KeychainStore.delete(account: legacyAccount)
    }
}
