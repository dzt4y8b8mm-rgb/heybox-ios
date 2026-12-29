import Foundation
import UserNotifications

/// 每日签到提醒的排期。
///
/// 关键点：iOS 不允许 App 在后台准点醒来，但**允许提前预约一个未来的本地通知**，
/// 到点由系统自己弹，不需要 App 正在运行，也不需要快捷指令。
/// 所以这里不用"到点才检查"，而是 App 每次打开就重排未来一个月的提醒：
/// - 今天已经全签完 → 不排今天的那条；
/// - 今天还没签完 → 排上，到点系统弹；
/// - 一直没打开 App → 已经预约好的那些照样按时弹。
///
/// 每天一条、identifier 带日期，这样才能单独取消某一天。
enum ReminderScheduler {

    private static let prefix = "daily-checkin-"
    /// 预约多久：一个月。iOS 单个 App 最多 64 条待发通知，30 条安全。
    private static let horizonDays = 30

    /// 上次排期的「参数指纹」，参数没变就不重排，省得每次回前台都刷 30 条。
    private static var lastSignature: String?

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    // MARK: - 排期

    /// 按当前设置重排未来一个月的提醒。
    /// - Parameter completedToday: 今天是否已经全部签完（签完就不排今天那条）。
    static func reschedule(completedToday: Bool) async {
        let signature = "\(MissedReminder.enabled)|\(MissedReminder.hour):\(MissedReminder.minute)|\(completedToday)|\(dayFormatter.string(from: Date()))"
        if signature == lastSignature { return }
        lastSignature = signature

        let center = UNUserNotificationCenter.current()
        await cancelScheduled()

        guard MissedReminder.enabled else { return }
        guard await MissedReminder.requestAuthorizationIfNeeded() else {
            LogStore.warn("reminder", "通知权限没开，无法预约每日提醒")
            return
        }

        let calendar = Calendar.current
        let now = Date()
        var scheduled = 0

        for offset in 0..<horizonDays {
            guard let day = calendar.date(byAdding: .day, value: offset, to: now) else { continue }
            if offset == 0 && completedToday { continue }

            var components = calendar.dateComponents([.year, .month, .day], from: day)
            components.hour = MissedReminder.hour
            components.minute = MissedReminder.minute
            components.second = 0
            guard let fireAt = calendar.date(from: components), fireAt > now else { continue }

            let content = UNMutableNotificationContent()
            content.title = "今天还没签到"
            content.body = offset == 0
                ? "到点了，打开盒签看看还有谁没签完。下拉可以刷新最新状态。"
                : "别忘了今天的签到，打开盒签一键执行。"
            content.sound = .default
            content.threadIdentifier = "daily-checkin"

            let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
            let request = UNNotificationRequest(
                identifier: prefix + dayFormatter.string(from: day),
                content: content,
                trigger: trigger
            )
            do {
                try await center.add(request)
                scheduled += 1
            } catch {
                LogStore.warn("reminder", "预约 \(dayFormatter.string(from: day)) 失败：\(error.localizedDescription)")
            }
        }
        LogStore.info("reminder", "已预约 \(scheduled) 天的提醒，今天\(completedToday ? "已完成不排" : "会提醒")")
    }

    // MARK: - 取消

    /// 取消今天那一条：今天已经签完了，别到点还响。
    static func cancelToday() async {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [prefix + dayFormatter.string(from: Date())])
        center.removeDeliveredNotifications(withIdentifiers: [prefix + dayFormatter.string(from: Date())])
        LogStore.info("reminder", "今天已签完，取消今天的提醒")
    }

    /// 取消全部预约（关掉提醒、或改用别的入口时）。
    static func cancelScheduled() async {
        lastSignature = nil
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests()
        let ids = pending.map(\.identifier).filter { $0.hasPrefix(prefix) }
        guard !ids.isEmpty else { return }
        center.removePendingNotificationRequests(withIdentifiers: ids)
    }

    /// 还剩多少条预约（设置页展示用）。
    // MARK: - 今天是否已完成（离线判定）

    /// 只用本地已知信息判断，不打接口。
    /// 宁可多提醒一次，也不要在有账号没签完时把提醒关掉——所以只有明确全完成才返回 true。
    static func completedTodayLocally() -> Bool {
        for account in AccountStore.enabled() {
            let total = TaskPrefs.taskTotal(account: account.id)
            guard total > 0 else { continue }
            let done = DailyCache.heyboxDone(account.id)
                .filter { $0 == .sign || TaskPrefs.isEnabled($0, account: account.id) }
                .count
            if done < total { return false }
        }

        for account in PlatformAccountStore.enabled() {
            // 分母和今天页同口径：剔掉资格检测判的「不适用」槽，再剔掉今天记录里标了 skip 的槽。
            let notEligible = DailyCache.platformEligibility(account.id)?.notEligibleSlots ?? []
            let today = PlatformRecordStore.today(account: account.id)
            let doneSlots = Set(
                (today?.tasks ?? [:])
                    .filter { $0.value == PlatformTaskState.finish.rawValue }
                    .map { $0.key }
            )
            let paused = TaskPauseStore.pausedSlots(accountId: account.id, platform: account.platform)
                .subtracting(doneSlots)
            var slots = TaskPauseStore.countableSlots(
                PlatformTaskPrefs.enabledSlots(account.platform, account: account.id)
                    .subtracting(notEligible),
                excluding: paused
            )
            if let today {
                slots = today.countedSlots(slots)
            }
            guard !slots.isEmpty else { continue }
            let cached = DailyCache.platformDone(account.id).intersection(slots).count
            let local = PlatformRecordStore.today(account: account.id)?.doneCount(in: slots) ?? 0
            if max(cached, local) < slots.count { return false }
        }
        return true
    }
}
