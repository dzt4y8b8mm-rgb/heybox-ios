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

    /// 串行队列：读和写都从这里过，保证「整段读—改—写」是原子的。
    ///
    /// 为什么不用 actor：这些 API 全是同步 static，调用点散在 SwiftUI body、AppIntents、
    /// 后台 Task 几十处，改成 actor 要全线 async，回归风险远大于收益。
    /// 队列只包 JSON 编解码 + 存储读写，单次毫秒级，主线程 sync 不会卡界面，也绝不放网络请求。
    private static let queue = DispatchQueue(label: "cn.heybox.store.account")
    /// 存储后端：生产是钥匙串，测试换 `MemoryBackend`。
    static var backend: StoreBackend = KeychainBackend() {
        didSet { didCheckMigration = false }
    }

    // MARK: - 读

    static func all() -> [StoredAccount] { queue.sync { allLocked() } }

    /// 旧版迁移只在本次进程第一次访问时查一次：之前每次 all() 都会多读一次钥匙串。
    private static var didCheckMigration = false

    /// 无锁读：只允许在 `queue` 内部调用，外面一律走 `all()`。
    private static func allLocked() -> [StoredAccount] {
        if !didCheckMigration {
            migrateLocked()
            didCheckMigration = true
        }
        guard let data = backend.read(listAccount),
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
    /// 返回 nil 表示没写进去——调用方要弹窗，不能当成添加成功。
    @discardableResult
    static func upsert(_ config: HeyboxConfig, alias: String? = nil) -> StoredAccount? {
        queue.sync {
            var list = allLocked()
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

            guard saveLocked(list) else { return nil }
            return list[index]
        }
    }

    @discardableResult
    static func remove(_ id: String) -> Bool {
        queue.sync {
            var list = allLocked()
            list.removeAll { $0.id == id }
            return saveLocked(list)
        }
    }

    /// 开 / 关某个账号是否参与签到任务。
    @discardableResult
    static func setEnabled(_ id: String, _ enabled: Bool) -> Bool {
        queue.sync {
            var list = allLocked()
            guard let index = list.firstIndex(where: { $0.id == id }) else { return false }
            list[index].enabled = enabled
            return saveLocked(list)
        }
    }

    /// 参与签到任务的账号，按添加顺序。快捷指令和多账号一键执行只用这一批。
    static func enabled() -> [StoredAccount] {
        all().filter { $0.enabled }
    }

    @discardableResult
    static func rename(_ id: String, alias: String) -> Bool {
        queue.sync {
            var list = allLocked()
            guard let index = list.firstIndex(where: { $0.id == id }) else { return false }
            let trimmed = alias.trimmingCharacters(in: .whitespacesAndNewlines)
            list[index].alias = trimmed.isEmpty ? defaultAlias(id) : trimmed
            return saveLocked(list)
        }
    }

    static func defaultAlias(_ heyboxId: String) -> String {
        let tail = heyboxId.count > 4 ? String(heyboxId.suffix(4)) : heyboxId
        return "小黑盒 \(tail)"
    }

    /// 无锁写：只允许在 `queue` 内部调用。
    private static func saveLocked(_ list: [StoredAccount]) -> Bool {
        guard let data = try? JSONEncoder().encode(list) else { return false }
        return backend.write(data, account: listAccount)
    }

    /// 0.3.x 及更早版本只有一个账号，存在 heybox-config 里；升级后自动搬进列表。
    /// 无锁版本，只允许在 `queue` 内部调用（由 `allLocked()` 触发）。
    private static func migrateLocked() {
        // 正常升级路径只有一次读；已有列表就不用再去碰旧键。
        guard backend.read(listAccount) == nil else { return }
        guard let data = backend.read(legacyAccount),
              let config = try? JSONDecoder().decode(HeyboxConfig.self, from: data) else {
            return
        }
        let account = StoredAccount(
            config: config,
            alias: defaultAlias(config.session.heyboxId),
            addedAt: Date()
        )
        guard saveLocked([account]) else { return }
        backend.delete(legacyAccount)
    }
}
