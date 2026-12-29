import Foundation

/// 每个账号的「分享任务」开关：关掉就不执行这个任务，签到本身不可关。
/// 开关只放在「账号」页进详情页的那个入口；首页点进去是只读的，只看状态。
enum TaskPrefs {

    private static let key = "heybox-task-prefs"
    private static let lock = NSLock()
    /// 内存缓存：之前每次 isEnabled 都从 UserDefaults 读整段 JSON 解码，
    /// 记录页在 body 里对每条历史记录反复调用，一次重绘能解码上千次。
    private static var cached: [String: [String: Bool]]?

    /// [账号ID: [任务原始值: 是否执行]]
    private static func load() -> [String: [String: Bool]] {
        lock.lock()
        defer { lock.unlock() }
        if let cached { return cached }
        let dict: [String: [String: Bool]]
        if let data = UserDefaults.standard.data(forKey: key),
           let decoded = try? JSONDecoder().decode([String: [String: Bool]].self, from: data) {
            dict = decoded
        } else {
            dict = [:]
        }
        cached = dict
        return dict
    }

    private static func save(_ dict: [String: [String: Bool]]) {
        lock.lock()
        cached = dict
        lock.unlock()
        guard let data = try? JSONEncoder().encode(dict) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }

    /// 测试用：换了 UserDefaults / 清库后丢掉内存缓存。
    static func invalidateCache() {
        lock.lock()
        cached = nil
        lock.unlock()
    }

    /// 默认全部开启；签到任务不受开关影响。
    static func isEnabled(_ kind: TaskKind, account: String) -> Bool {
        if kind == .sign { return true }
        return load()[account]?[kind.rawValue] ?? true
    }

    static func setEnabled(_ kind: TaskKind, account: String, _ value: Bool) {
        var dict = load()
        var mine = dict[account] ?? [:]
        mine[kind.rawValue] = value
        dict[account] = mine
        save(dict)
    }

    static func taskTotal(account: String) -> Int {
        1 + TaskKind.allCases.filter { $0 != .sign && isEnabled($0, account: account) }.count
    }

    /// 一条记录里的完成数：签到做了算 1，分享任务只算开着的。
    static func doneCount(_ record: DayRecord, account: String) -> Int {
        let sign = record.signDone ? 1 : 0
        return sign + TaskKind.allCases.filter {
            $0 != .sign && isEnabled($0, account: account) && record.done($0)
        }.count
    }

    /// 那天是否「开着的任务全做完了」。关掉的任务不算欠账。
    static func isComplete(_ record: DayRecord, account: String) -> Bool {
        let total = taskTotal(account: account)
        return total > 0 && doneCount(record, account: account) >= total
    }

    static func remove(account: String) {
        var dict = load()
        dict.removeValue(forKey: account)
        save(dict)
    }
}
