import Foundation

/// 任务范围。
///
/// 早期版本每个账号可以单独关掉「分享任务」，开关放在账号详情页。详情页改成只读之后
/// 就没有开关入口了，这里统一按「全部执行」处理：签到 + 三个分享。
/// 旧版本留在 UserDefaults 里的偏好不再读取，避免出现「关过就再也打不开」的死角。
enum TaskPrefs {

    private static let legacyKey = "heybox-task-prefs"

    /// 现在固定全开。保留函数是为了调用点（统计、漏签提醒）不用改。
    static func isEnabled(_ kind: TaskKind, account: String) -> Bool { true }

    static func taskTotal(account: String) -> Int {
        1 + TaskKind.allCases.filter { $0 != .sign && isEnabled($0, account: account) }.count
    }

    /// 一条记录里的完成数。
    static func doneCount(_ record: DayRecord, account: String) -> Int {
        1 + TaskKind.allCases.filter {
            $0 != .sign && isEnabled($0, account: account) && record.done($0)
        }.count
    }

    /// 删账号时顺手清掉旧版本留下的开关记录。
    static func remove(account: String) {
        UserDefaults.standard.removeObject(forKey: legacyKey)
    }
}
