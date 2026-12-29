import Foundation

/// 某个任务槽当前的风控 / 人机验证暂停。
/// 暂停期间：自动执行跳过这一项，详情页开关置灰标「暂停中」，完成度分母剔掉这一项；
/// 用户自己点「执行」仍可试一次，成功或判成不适用就清掉暂停。
struct TaskPause: Codable, Equatable {
    /// 到期时间（毫秒时间戳）。
    let until: Int64
    /// 暂停原因，如「被 B 站风控拦截」「需要人机验证」。
    let reason: String
    /// 额外做法提示（如米游社去 App 手动打卡一次）；没有就按默认文案。
    let guidance: String?
}

/// 槽级暂停存储：按账号存 `[slot: TaskPause]`。
///
/// 和 `RiskGuard`（账号级停到当天 24:00）分工：
/// - 这里精确到某一个任务槽，支持停 7 天（B 站大会员 / 分享）或停到当天结束（库街区 / 米游社人机验证）；
/// - 账号级暂停期间，所有启用的任务都按暂停处理（`pausedSlots(accountId:platform:)` 会并进去）。
///
/// B 站分享的旧键 `bili.share.blocked.<id>` 继续由 `BiliShareGuard` 读写，这里读的时候兼容，
/// 避免升级后把一个还在 7 天暂停期里的分享任务放出来。
enum TaskPauseStore {

    private static let prefix = "task.pause."
    private static let queue = DispatchQueue(label: "cn.heybox.store.task-pause")

    /// 存储后端：生产走 UserDefaults（纯本地状态），测试换 `MemoryBackend`。
    static var backend: StoreBackend = UserDefaultsBackend()

    // MARK: - 写入

    /// 暂停某个槽到指定时间。
    static func pause(
        account: String,
        slot: String,
        reason: String,
        until: Date,
        guidance: String? = nil
    ) {
        queue.sync {
            var map = load(account)
            map[slot] = TaskPause(
                until: Int64(until.timeIntervalSince1970 * 1000),
                reason: reason,
                guidance: guidance
            )
            save(map, account: account)
        }
    }

    /// 暂停到当天 24:00（次日 0 点自动恢复），用于当天的人机验证 / 账号级风控。
    static func pauseUntilEndOfDay(
        account: String,
        slot: String,
        reason: String,
        guidance: String? = nil,
        now: Date = Date(),
        calendar: Calendar = .current
    ) {
        pause(account: account, slot: slot, reason: reason, until: endOfToday(now: now, calendar: calendar), guidance: guidance)
    }

    /// 当前周期的最后时刻（次日 0 点）。
    static func endOfToday(now: Date = Date(), calendar: Calendar = .current) -> Date {
        let dayStart = calendar.startOfDay(for: now)
        return calendar.date(byAdding: .day, value: 1, to: dayStart) ?? now.addingTimeInterval(86_400)
    }

    /// 清掉某个槽的暂停（成功 / 判成不适用 / 删账号时调）。
    static func clear(account: String, slot: String) {
        queue.sync {
            var map = load(account)
            guard map.removeValue(forKey: slot) != nil else { return }
            save(map, account: account)
        }
        if slot == "share" {
            BiliShareGuard.clearPause(account)
        }
    }

    static func clearAll(account: String) {
        queue.sync {
            backend.delete(prefix + account)
        }
    }

    /// 一次执行跑完后对齐：完成 / 不适用就清掉这一槽的暂停；暂停中的槽保持原样。
    static func reconcile(account: String, result: PlatformRunResult) {
        for (slot, state) in result.tasks where state == .finish || state == .skip {
            clear(account: account, slot: slot)
        }
    }

    // MARK: - 读取

    /// 某一槽当前是否暂停，取暂停详情。
    static func entry(account: String, slot: String, now: Date = Date()) -> TaskPause? {
        let nowMs = Int64(now.timeIntervalSince1970 * 1000)
        let current: TaskPause? = queue.sync {
            guard let pause = load(account)[slot], pause.until > nowMs else { return nil }
            return pause
        }
        if let current { return current }
        // 兼容 B 站分享的旧键（0.28.0 之前写的是裸时间戳）。
        if slot == "share", BiliShareGuard.isPaused(account, now: now) {
            return TaskPause(
                until: BiliShareGuard.blockedUntil(account),
                reason: "被 B 站风控拦截",
                guidance: nil
            )
        }
        return nil
    }

    /// 账号自己记的槽级暂停（不含 `RiskGuard` 的账号级暂停）。
    static func rawPausedSlots(account: String, now: Date = Date()) -> Set<String> {
        let nowMs = Int64(now.timeIntervalSince1970 * 1000)
        var slots: Set<String> = queue.sync {
            Set(load(account).filter { $0.value.until > nowMs }.map { $0.key })
        }
        if BiliShareGuard.isPaused(account, now: now) {
            slots.insert("share")
        }
        return slots
    }

    /// 口径统一用的暂停槽集合：槽级暂停 + 账号级 `RiskGuard` 暂停时所有启用的槽。
    static func pausedSlots(accountId: String, platform: PlatformKind, now: Date = Date()) -> Set<String> {
        var slots = rawPausedSlots(account: accountId, now: now)
        if RiskGuard.isPaused(accountId, now: now) {
            slots.formUnion(PlatformTaskPrefs.enabledSlots(platform, account: accountId))
        }
        return slots
    }

    static func pausedSlots(account: PlatformAccount, now: Date = Date()) -> Set<String> {
        pausedSlots(accountId: account.id, platform: account.platform, now: now)
    }

    // MARK: - 分母 / 文案

    /// 分母剔除暂停槽；但如果一个都不剩（全被暂停），保留原来的槽，避免出现 0/0。
    static func countableSlots(_ slots: Set<String>, excluding paused: Set<String>) -> Set<String> {
        let left = slots.subtracting(paused)
        return left.isEmpty && !slots.isEmpty ? slots : left
    }

    /// 「约 7 天后恢复」这类摘要文案。
    static func remainingText(untilMs: Int64, now: Date = Date()) -> String {
        let left = untilMs - Int64(now.timeIntervalSince1970 * 1000)
        guard left > 0 else { return "已到期" }
        let days = Int((left + 86_399_999) / 86_400_000)
        return days <= 1 ? "24 小时内恢复" : "约 \(days) 天后恢复"
    }

    /// 小卡片上的恢复时间：停到当天 24:00 的写「明天 0 点自动恢复」，多天的写「约 N 天后恢复」。
    static func recoveryText(untilMs: Int64, now: Date = Date(), calendar: Calendar = .current) -> String {
        let until = Date(timeIntervalSince1970: Double(untilMs) / 1000)
        let midnight = endOfToday(now: now, calendar: calendar)
        if until.timeIntervalSince(now) > 0, abs(until.timeIntervalSince(midnight)) < 120 {
            return "明天 0 点自动恢复"
        }
        return remainingText(untilMs: untilMs, now: now)
    }

    // MARK: - 存取

    private static func load(_ account: String) -> [String: TaskPause] {
        guard let data = backend.read(prefix + account),
              let map = try? JSONDecoder().decode([String: TaskPause].self, from: data) else { return [:] }
        return map
    }

    private static func save(_ map: [String: TaskPause], account: String) {
        if map.isEmpty {
            backend.delete(prefix + account)
        } else if let data = try? JSONEncoder().encode(map) {
            _ = backend.write(data, account: prefix + account)
        }
    }
}
