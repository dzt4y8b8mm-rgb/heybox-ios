import Foundation

/// 「今天的签到状态」本地缓存 + 「每天只自动检测一次」的闸门。
///
/// 签到结果一天之内不会变（签完就是签完），所以首页没必要每次打开都打一遍接口：
/// - 今天自动检测过就记住日期，剩下靠本地记录和这份缓存；
/// - 跨天（含零点之后）日期一变就自动作废，下次打开重新检测；
/// - 用户想立刻看最新状态，下拉刷新即可。
///
/// 服务端确认的完成项原本只活在 AppState 内存里，杀进程就丢，
/// 所以这里按「日期 + 账号」落到 UserDefaults——跨天自然读不到旧数据。
enum DailyCache {

    private static let autoKey = "daily-auto-refresh"

    private static var day: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: Date())
    }

    /// 今天还没自动检测过。零点一过日期变了，这里自动变回 true。
    static var needsAutoRefresh: Bool {
        UserDefaults.standard.string(forKey: autoKey) != day
    }

    static func markAutoRefreshed() {
        UserDefaults.standard.set(day, forKey: autoKey)
    }

    // MARK: - 小黑盒

    private static func heyboxKey(_ id: String) -> String { "daily-hb-\(day)-\(id)" }

    static func heyboxDone(_ id: String) -> Set<TaskKind> {
        let raw = UserDefaults.standard.stringArray(forKey: heyboxKey(id)) ?? []
        return Set(raw.compactMap { TaskKind(rawValue: $0) })
    }

    static func setHeyboxDone(_ id: String, _ kinds: Set<TaskKind>) {
        UserDefaults.standard.set(kinds.map { $0.rawValue }, forKey: heyboxKey(id))
    }

    // MARK: - 其它平台

    private static func platformKey(_ id: String) -> String { "daily-pf-\(day)-\(id)" }

    static func platformDone(_ id: String) -> Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: platformKey(id)) ?? [])
    }

    static func setPlatformDone(_ id: String, _ slots: Set<String>) {
        UserDefaults.standard.set(Array(slots), forKey: platformKey(id))
    }
}
