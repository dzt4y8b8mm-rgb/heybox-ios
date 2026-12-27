import Foundation

/// 快捷指令的一键执行：跑「所有启用」的账号——小黑盒 + 已经移植的其他平台。
///
/// 两条硬约束决定了这里的写法：
/// 1. iOS 给快捷指令（AppIntent）的执行时间是有上限的，超了系统直接报 timeout；
/// 2. 账号越多、任务越全，串行跑一定超。
/// 所以账号之间并发跑，谁慢谁自己超时，整条指令总能按时返回。
///
/// 输出刻意做得简短：全成就一句话；有漏的才逐个列出来。
enum QuickCheckin {

    struct Failure: Sendable {
        var label: String
        var reason: String
    }

    /// 单个账号最多等多久。超过就先算未完成，不让它拖死整条指令。
    private static let perAccountSeconds: UInt64 = 20

    /// 跑一遍所有启用的账号，返回给快捷指令显示的文案。
    static func runAllEnabled() async -> String {
        let heyboxAccounts = AccountStore.enabled()
        let platformAccounts = PlatformAccountStore.enabled()
        let total = heyboxAccounts.count + platformAccounts.count

        guard total > 0 else {
            return "没有启用的账号，先到「账号」页添加或启用"
        }
        LogStore.info("quick", "===== 快捷指令开始 · \(total) 个账号 · fast=\(CheckinPace.fast) =====")

        let failures = await execute(heybox: heyboxAccounts, platforms: platformAccounts)
        return await report(failures, total: total, finalize: true)
    }

    /// 只跑用户挑中的账号（「签到指定账号」这个动作）。
    /// 一个动作跑一两个账号，在快捷指令里串几个动作，就不会整条超时。
    static func run(ids: [String]) async -> String {
        let heyboxAll = AccountStore.all()
        let platformAll = PlatformAccountStore.all()

        var heybox: [StoredAccount] = []
        var platforms: [PlatformAccount] = []
        var skipped: [Failure] = []
        var seen: Set<String> = []

        for id in ids where seen.insert(id).inserted {
            if let account = heyboxAll.first(where: { "heybox:\($0.id)" == id }) {
                if account.enabled {
                    heybox.append(account)
                } else {
                    skipped.append(Failure(label: "小黑盒｜\(account.alias)", reason: "已停用，跳过"))
                }
            } else if let account = platformAll.first(where: { $0.id == id }) {
                if account.enabled {
                    platforms.append(account)
                } else {
                    skipped.append(Failure(label: "\(account.platform.label)｜\(account.display)", reason: "已停用，跳过"))
                }
            } else {
                skipped.append(Failure(label: id, reason: "账号找不到了，可能已经删掉"))
            }
        }

        let total = heybox.count + platforms.count + skipped.count
        guard total > 0 else { return "没有选账号，先在动作里选要签到的账号" }
        LogStore.info("quick", "===== 指定账号签到 · \(total) 个 · fast=\(CheckinPace.fast) =====")

        let failures = await execute(heybox: heybox, platforms: platforms) + skipped
        return await report(failures, total: total, finalize: false)
    }

    /// 账号之间并发跑，谁慢谁自己超时，整条指令总能按时返回。
    private static func execute(heybox: [StoredAccount], platforms: [PlatformAccount]) async -> [Failure] {
        await withTaskGroup(of: Failure?.self, returning: [Failure].self) { group in
            for account in heybox {
                group.addTask { await runHeybox(account) }
            }
            for account in platforms {
                group.addTask { await runPlatform(account) }
            }
            var collected: [Failure] = []
            for await item in group {
                if let item { collected.append(item) }
            }
            return collected
        }
    }

    /// 把结果收成一句话。finalize 只有「跑全部」才为真：
    /// 只有整轮跑完，才有资格收掉锁屏实时活动和今天的提醒。
    private static func report(_ failures: [Failure], total: Int, finalize: Bool) async -> String {
        let ordered = failures.sorted { $0.label < $1.label }
        LogStore.info("quick", "执行结束：\(total) 个账号，未完成 \(ordered.count) 个")

        if ordered.isEmpty {
            if finalize {
                await MissedActivityController.end()
                await ReminderScheduler.cancelToday()
            }
            return total == 1 ? "这个账号签到完成" : "全部签到完成"
        }

        let lines = ordered.map { "· \($0.label)：\($0.reason)" }
        // 到点才在锁屏挂实时活动；白天跑完没完成只是记一笔，不打扰。
        if finalize && MissedReminder.isDueNow {
            await MissedActivityController.show(
                remaining: ordered.count,
                total: total,
                items: ordered.map { "\($0.label)：\($0.reason)" }
            )
        }
        return "未完成 \(ordered.count) 个：\n" + lines.joined(separator: "\n")
    }

    // MARK: - 单账号

    private static func runHeybox(_ account: StoredAccount) async -> Failure? {
        let label = "小黑盒｜\(account.displayName)"
        let outcome = await heyboxWithTimeout {
            await CheckinService.run(accountId: account.id)
        }
        guard let outcome else { return nil }
        // 「已经在跑」不算失败，也不能写记录；摘要里会单独说明。
        if outcome.skipped { return Failure(label: label, reason: outcome.message) }
        RecordStore.merge(outcome: outcome, account: account.id)
        if let reason = heyboxReason(outcome) {
            return Failure(label: label, reason: reason)
        }
        return nil
    }

    private static func runPlatform(_ account: PlatformAccount) async -> Failure? {
        let label = "\(account.platform.label)｜\(account.display)"
        // 只补没做完的槽：今天已完成的不再打请求，省时间也少一次风控机会。
        let wanted = PlatformTaskPrefs.enabledSlots(account.platform, account: account.id)
        let finished = Set(
            (PlatformRecordStore.today(account: account.id)?.tasks ?? [:])
                .filter { $0.value == PlatformTaskState.finish.rawValue }
                .map(\.key)
        )
        let options = wanted.subtracting(finished)
        guard !options.isEmpty else { return nil }
        let result = await platformWithTimeout {
            await PlatformCheckinService.run(account, options: options)
        }
        guard let result else { return nil }
        // 「已经在跑」不算失败，也不能写记录。
        if result.skipped { return Failure(label: label, reason: result.summary) }
        if let reason = platformReason(result, account: account) {
            return Failure(label: label, reason: reason)
        }
        return nil
    }

    /// 跑一个小黑盒账号并加超时守卫。
    /// 超时返回一条失败结果；正常完成返回真实结果。
    private static func heyboxWithTimeout(_ operation: @escaping () async -> CheckinOutcome) async -> CheckinOutcome? {
        await withTaskGroup(of: CheckinOutcome.self) { group in
            group.addTask { await operation() }
            group.addTask {
                try? await Task.sleep(nanoseconds: perAccountSeconds * 1_000_000_000)
                return .failure("执行超时（\(perAccountSeconds) 秒没跑完），下次到 App 里手动执行一次")
            }
            let first = await group.next() ?? .failure("执行失败")
            group.cancelAll()
            return first
        }
    }

    /// 跑一个平台账号并加超时守卫。
    private static func platformWithTimeout(_ operation: @escaping () async -> PlatformRunResult) async -> PlatformRunResult? {
        await withTaskGroup(of: PlatformRunResult.self) { group in
            group.addTask { await operation() }
            group.addTask {
                try? await Task.sleep(nanoseconds: perAccountSeconds * 1_000_000_000)
                return .failure("执行超时（\(perAccountSeconds) 秒没跑完），下次到 App 里手动执行一次")
            }
            let first = await group.next() ?? .failure("执行失败")
            group.cancelAll()
            return first
        }
    }

    // MARK: - 判定

    /// 全部完成返回 nil；否则返回一句原因。
    /// 用户主动关掉的任务只算 skipped，不算失败。
    private static func heyboxReason(_ outcome: CheckinOutcome) -> String? {
        // 被 Inflight 挡下的那次什么都没跑，不能判成「任务未完成」。
        if outcome.skipped { return nil }
        guard outcome.ok else {
            return outcome.message.isEmpty ? "执行失败" : outcome.message
        }
        var parts: [String] = []
        for kind in TaskKind.allCases {
            switch outcome.results[kind] ?? .pending {
            case .failed, .pending:
                let note = outcome.notes[kind] ?? ""
                parts.append(note.isEmpty ? "\(kind.title)未完成" : "\(kind.title)：\(note)")
            default:
                continue
            }
        }
        return parts.isEmpty ? nil : parts.joined(separator: "，")
    }

    private static func platformReason(_ result: PlatformRunResult, account: PlatformAccount) -> String? {
        if result.skipped { return nil }
        if !result.success {
            return result.error ?? (result.summary.isEmpty ? "执行失败" : result.summary)
        }
        let slots = PlatformTaskPrefs.enabledSlots(account.platform, account: account.id)
        var parts: [String] = []
        for slot in account.platform.taskSlots where slots.contains(slot) {
            let state = result.tasks[slot] ?? .waiting
            if state == .executed {
                parts.append("\(account.platform.taskTitles[slot] ?? slot)未完成")
            }
        }
        return parts.isEmpty ? nil : parts.joined(separator: "，")
    }
}
