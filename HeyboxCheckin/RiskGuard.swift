import Foundation

/// 风控 / 人机验证的**账号级当日暂停**。
///
/// 与 `BiliShareGuard` 分工不同，不要混：
/// - `BiliShareGuard`：B 站「分享」这一项任务，照上游 `SHARE_BLOCK_DAYS` 停 7 天；
/// - 这里：整个账号停到**当天 24:00**，次日 0 点自动恢复。
///
/// 为什么要它：被风控或验证码拦一次之后反复自动重试，只会让账号标记更重、验证码更多。
/// 自动路径（一键执行 / 快捷指令 / 后台刷新）命中暂停就不发请求；
/// 用户自己点「执行」仍允许试一次（与 B 站分享口径一致），成功就清掉暂停。
enum RiskGuard {

    enum Reason: String {
        case riskBlocked
        case captcha

        var text: String {
            switch self {
            case .riskBlocked: return "风控"
            case .captcha: return "人机验证"
            }
        }
    }

    private static let untilPrefix = "risk.paused.until."
    private static let reasonPrefix = "risk.paused.why."

    static func pausedUntil(_ accountId: String) -> Date? {
        let ms = UserDefaults.standard.double(forKey: untilPrefix + accountId)
        guard ms > 0 else { return nil }
        return Date(timeIntervalSince1970: ms / 1000)
    }

    static func isPaused(_ accountId: String, now: Date = Date()) -> Bool {
        guard let until = pausedUntil(accountId) else { return false }
        return until > now
    }

    static func reason(_ accountId: String) -> Reason? {
        guard let raw = UserDefaults.standard.string(forKey: reasonPrefix + accountId) else { return nil }
        return Reason(rawValue: raw)
    }

    /// 暂停到当天 24:00（即次日 0 点自动恢复）。
    static func pause(
        _ accountId: String,
        reason: Reason,
        now: Date = Date(),
        calendar: Calendar = .current
    ) {
        let dayStart = calendar.startOfDay(for: now)
        let until = calendar.date(byAdding: .day, value: 1, to: dayStart) ?? now.addingTimeInterval(86_400)
        UserDefaults.standard.set(until.timeIntervalSince1970 * 1000, forKey: untilPrefix + accountId)
        UserDefaults.standard.set(reason.rawValue, forKey: reasonPrefix + accountId)
    }

    static func clear(_ accountId: String) {
        UserDefaults.standard.removeObject(forKey: untilPrefix + accountId)
        UserDefaults.standard.removeObject(forKey: reasonPrefix + accountId)
    }

    /// 自动路径被挡下时给用户看的一句。
    static func pausedText(_ accountId: String) -> String {
        let why = reason(accountId)?.text ?? "风控"
        return "\(why)暂停中，今天不再自动重试，明天 0 点自动恢复"
    }
}
