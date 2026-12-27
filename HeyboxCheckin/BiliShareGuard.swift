import Foundation

/// B 站「分享被风控」的本地记账：暂停期内自动执行跳过，手动执行仍允许试一次。
///
/// 上游为这件事专门加了 `share_blocked_until` 与 `bili_gaia_for` 两个键
/// （`PlatformStore.kt`、`BilibiliClient.kt`）。被 `-403` 撞一次之后反复重试
/// 只会让账号标记更重，所以停 7 天。
enum BiliShareGuard {

    private static let blockedPrefix = "bili.share.blocked."
    private static let gaiaPrefix = "bili.gaia.for."

    /// 暂停到什么时候（毫秒时间戳），0 表示没暂停。
    static func blockedUntil(_ accountId: String) -> Int64 {
        Int64(UserDefaults.standard.double(forKey: blockedPrefix + accountId))
    }

    static func isPaused(_ accountId: String, now: Date = Date()) -> Bool {
        let until = blockedUntil(accountId)
        return until > Int64(now.timeIntervalSince1970 * 1000)
    }

    /// 被风控拦了：记下暂停期。默认 7 天，与上游 `SHARE_BLOCK_DAYS` 一致。
    static func pause(_ accountId: String, days: Int = 7, now: Date = Date()) {
        let until = Int64((now.timeIntervalSince1970 + Double(days) * 86_400) * 1000)
        UserDefaults.standard.set(Double(until), forKey: blockedPrefix + accountId)
    }

    static func clearPause(_ accountId: String) {
        UserDefaults.standard.removeObject(forKey: blockedPrefix + accountId)
    }

    /// 暂停期还剩几天（向上取整），用来写摘要。
    static func pausedDays(_ accountId: String, now: Date = Date()) -> Int {
        let left = blockedUntil(accountId) - Int64(now.timeIntervalSince1970 * 1000)
        guard left > 0 else { return 0 }
        return Int((left + 86_399_999) / 86_400_000)
    }

    /// 这台设备的档案是不是已经为当前 `buvid3` 上报过。
    static func gaiaDone(_ accountId: String, buvid3: String) -> Bool {
        UserDefaults.standard.string(forKey: gaiaPrefix + accountId) == buvid3
    }

    static func markGaia(_ accountId: String, buvid3: String) {
        UserDefaults.standard.set(buvid3, forKey: gaiaPrefix + accountId)
    }
}

/// 这次执行是「用户自己点的」还是「自动 / 快捷指令」。
///
/// B 站分享的语义照上游：风控暂停期内自动执行跳过，手动执行仍允许试一次。
enum RunOrigin {
    private static let lock = NSLock()
    private static var manual = false

    static func setManual(_ value: Bool) {
        lock.lock()
        manual = value
        lock.unlock()
    }

    static var isManual: Bool {
        lock.lock()
        defer { lock.unlock() }
        return manual
    }
}
