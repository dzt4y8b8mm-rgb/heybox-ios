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

    /// 和记录存储同一天口径（北京时间）；DateFormatter 创建很贵，不能每次访问都 new 一个。
    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private static var day: String { dayFormatter.string(from: Date()) }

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

    // MARK: - 其它平台的任务资格（按天）

    private static func platformEligibilityKey(_ id: String) -> String { "daily-pf-elig-\(day)-\(id)" }

    /// 今天这次资格检测的结果（槽 → 有资格 / 不适用 / 未知 + 卡片行）。
    /// 跨天自动作废：昨天不是超会、今天开了，第二天重查就能恢复。
    static func platformEligibility(_ id: String) -> EligibilityReport? {
        guard let data = UserDefaults.standard.data(forKey: platformEligibilityKey(id)),
              let report = try? JSONDecoder().decode(EligibilityReport.self, from: data) else {
            return nil
        }
        return report
    }

    static func setPlatformEligibility(_ id: String, _ report: EligibilityReport) {
        guard let data = try? JSONEncoder().encode(report) else { return }
        UserDefaults.standard.set(data, forKey: platformEligibilityKey(id))
    }
}
