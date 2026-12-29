import Foundation
import UserNotifications

/// 「到点还没签完」提醒。
///
/// iOS 不允许 App 自己在后台准点醒来，所以真正按时的触发只有两条路：
/// 1. 快捷指令的个人自动化在设定时间运行「检查未完成签到」；
/// 2. App 被打开（回到前台）时补一次，已过点且今天还没提醒过才发。
/// 两个入口共用一个检查函数，避免口径不一致。
enum MissedReminder {

    private static let enabledKey = "reminder-enabled"
    private static let hourKey = "reminder-hour"
    private static let minuteKey = "reminder-minute"
    private static let lastNotifiedKey = "reminder-last-notified"

    struct Missed {
        var label: String
        var detail: String
    }

    // MARK: - 设置

    static var enabled: Bool {
        get { UserDefaults.standard.bool(forKey: enabledKey) }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }

    static var hour: Int {
        get { UserDefaults.standard.object(forKey: hourKey) as? Int ?? 22 }
        set { UserDefaults.standard.set(newValue, forKey: hourKey) }
    }

    static var minute: Int {
        get { UserDefaults.standard.object(forKey: minuteKey) as? Int ?? 0 }
        set { UserDefaults.standard.set(newValue, forKey: minuteKey) }
    }

    static var timeText: String { String(format: "%02d:%02d", hour, minute) }

    static var timeDate: Date {
        get {
            var components = DateComponents()
            components.hour = hour
            components.minute = minute
            return Calendar.current.date(from: components) ?? Date()
        }
        set {
            let parts = Calendar.current.dateComponents([.hour, .minute], from: newValue)
            hour = parts.hour ?? 22
            minute = parts.minute ?? 0
        }
    }

    // MARK: - 检查

    /// 只查状态，不签到。小黑盒以服务端任务列表为准；其它平台没有「只读」的完成度接口，
    /// 用今天本地记录算——没跑过就是没完成，这正是要提醒的情况。
    static func check() async -> [Missed] {
        var missed: [Missed] = []

        for account in AccountStore.enabled() {
            let probe = await AccountProbe.refresh(account.config)
            if probe.status == .expired {
                missed.append(Missed(label: "小黑盒｜\(account.displayName)", detail: "登录已失效，要重新登录"))
                continue
            }
            if probe.status != .ok {
                missed.append(Missed(label: "小黑盒｜\(account.displayName)", detail: "状态读取失败"))
                continue
            }
            let total = TaskPrefs.taskTotal(account: account.id)
            let done = probe.done.filter { $0 == .sign || TaskPrefs.isEnabled($0, account: account.id) }.count
            if done < total {
                missed.append(Missed(label: "小黑盒｜\(account.displayName)", detail: "还差 \(total - done) 项"))
            }
        }

        for account in PlatformAccountStore.enabled() {
            // 分母剔除今天「不适用」的槽（资格检测判的 + 记录里跳过的）和暂停中的槽，
            // 否则永远提示差一项。
            let notEligible = DailyCache.platformEligibility(account.id)?.notEligibleSlots ?? []
            let today = PlatformRecordStore.today(account: account.id)
            let doneSlots = Set(
                (today?.tasks ?? [:])
                    .filter { $0.value == PlatformTaskState.finish.rawValue }
                    .map { $0.key }
            )
            let paused = TaskPauseStore.pausedSlots(accountId: account.id, platform: account.platform)
                .subtracting(doneSlots)
            let slots = TaskPauseStore.countableSlots(
                PlatformTaskPrefs.enabledSlots(account.platform, account: account.id)
                    .subtracting(notEligible),
                excluding: paused
            )
            guard !slots.isEmpty else { continue }
            let p = today?.progress(in: slots) ?? (done: 0, total: slots.count)
            if p.done < p.total {
                let label = "\(account.platform.label)｜\(account.display)"
                let detail = p.done == 0 ? "今天还没执行" : "还差 \(p.total - p.done) 项"
                missed.append(Missed(label: label, detail: detail))
            }
        }

        return missed
    }

    // MARK: - 通知

    /// 有未完成就发一条本地通知，返回给快捷指令/界面显示的文案。
    @discardableResult
    static func notifyIfNeeded(force: Bool = false) async -> String {
        guard enabled || force else { return "提醒没开启" }
        let items = await check()
        markCheckedToday()
        if items.isEmpty {
            await MissedActivityController.end()
            await ReminderScheduler.cancelToday()
            return "全部签到完成"
        }
        // 还有没签完的，把今天的预约补回去（万一之前被撤掉了）。
        await ReminderScheduler.reschedule(completedToday: false)
        await showActivity(items)
        await post(items)
        return "还有 \(items.count) 个账号未完成，已提醒：\n"
            + items.map { "· \($0.label)：\($0.detail)" }.joined(separator: "\n")
    }

    /// App 回到前台时补一次：已过设定时间、今天还没提醒过、确实有未完成才发。
    static func autoCheckIfDue() async {
        guard enabled else { return }
        let now = Calendar.current.dateComponents([.hour, .minute], from: Date())
        let nowMinutes = (now.hour ?? 0) * 60 + (now.minute ?? 0)
        guard nowMinutes >= hour * 60 + minute else { return }
        guard UserDefaults.standard.string(forKey: lastNotifiedKey) != todayString() else { return }

        let items = await check()
        markCheckedToday()
        guard !items.isEmpty else {
            await MissedActivityController.end()
            await ReminderScheduler.cancelToday()
            return
        }
        await showActivity(items)
        // 准点那条已经由系统预约弹过，这里不再补发通知，避免同一天响两次。
        await ReminderScheduler.reschedule(completedToday: false)
    }

    /// 现在是不是「到了或过了设定的提醒时间」。
    /// 实时活动只在到点之后才挂：白天随手进一次 App 不该在锁屏弹「还差几个」。
    static var isDueNow: Bool {
        guard enabled else { return false }
        let now = Calendar.current.dateComponents([.hour, .minute], from: Date())
        let nowMinutes = (now.hour ?? 0) * 60 + (now.minute ?? 0)
        return nowMinutes >= hour * 60 + minute
    }

    /// 把未完成项推到锁屏 / 灵动岛的实时活动上（通知权限没开也能显示）。
    /// 没到设定时间就不挂，避免随时打开 App 都在锁屏留一条。
    static func showActivity(_ items: [Missed], force: Bool = false) async {
        guard force || isDueNow else { return }
        let total = AccountStore.enabled().count + PlatformAccountStore.enabled().count
        let lines = items.map { "\($0.label)：\($0.detail)" }
        await MissedActivityController.show(remaining: items.count, total: total, items: lines)
    }

    private static func post(_ items: [Missed]) async {
        guard await requestAuthorizationIfNeeded() else {
            LogStore.warn("reminder", "通知权限没开，跳过提醒")
            return
        }
        let center = UNUserNotificationCenter.current()
        let content = UNMutableNotificationContent()
        content.title = "还有 \(items.count) 个账号没签到"
        content.body = items.prefix(5)
            .map { "\($0.label)：\($0.detail)" }
            .joined(separator: "\n")
        content.sound = .default
        content.threadIdentifier = "missed-checkin"

        let request = UNNotificationRequest(
            identifier: "missed-\(Int(Date().timeIntervalSince1970))",
            content: content,
            trigger: nil
        )
        try? await center.add(request)
        LogStore.warn("reminder", "未完成 \(items.count) 个账号，已发通知")
    }

    /// 提前要一次通知权限，省得设置完才弹。
    static func requestAuthorizationIfNeeded() async -> Bool {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        if settings.authorizationStatus == .notDetermined {
            return (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        }
        return settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional
    }

    // MARK: - 日期标记

    private static func todayString() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: Date())
    }

    private static func markCheckedToday() {
        UserDefaults.standard.set(todayString(), forKey: lastNotifiedKey)
    }
}
