import Foundation

/// 每个账号的「分享任务」开关：关掉就不执行这个任务，签到本身不可关。
/// 存在 UserDefaults 里，按账号 ID 分开，属于偏好不是凭据。
enum TaskPrefs {

    private static let key = "heybox-task-prefs"

    /// [账号ID: [任务原始值: 是否执行]]
    private static func load() -> [String: [String: Bool]] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let dict = try? JSONDecoder().decode([String: [String: Bool]].self, from: data) else {
            return [:]
        }
        return dict
    }

    private static func save(_ dict: [String: [String: Bool]]) {
        guard let data = try? JSONEncoder().encode(dict) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }

    /// 默认全部开启；签到任务不受开关影响。
    static func isEnabled(_ kind: TaskKind, account: String) -> Bool {
        if kind == .sign { return true }
        return load()[account]?[kind.rawValue] ?? true
    }

    static func setEnabled(_ kind: TaskKind, account: String, _ value: Bool) {
        guard kind != .sign else { return }
        var dict = load()
        var perAccount = dict[account] ?? [:]
        perAccount[kind.rawValue] = value
        dict[account] = perAccount
        save(dict)
    }

    static func enabledShares(account: String) -> Set<TaskKind> {
        Set(TaskKind.allCases.filter { isEnabled($0, account: account) })
    }

    static func remove(account: String) {
        var dict = load()
        dict.removeValue(forKey: account)
        save(dict)
    }
}
