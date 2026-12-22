import Foundation

/// 快捷指令的一键执行：跑「所有启用」的账号——小黑盒 + 已经移植的其他平台。
///
/// 输出刻意做得简短：全成就一句话；有漏的才逐个列出来。
/// 快捷指令的通知栏只放得下几行，逐账号罗列成功项没有意义。
enum QuickCheckin {

    struct Failure {
        var label: String
        var reason: String
    }

    /// 跑一遍所有启用的账号，返回给快捷指令显示的文案。
    static func runAllEnabled() async -> String {
        var total = 0
        var failures: [Failure] = []

        // 1) 小黑盒：一个账号一次，串行。
        let heyboxAccounts = AccountStore.enabled()
        for account in heyboxAccounts {
            total += 1
            let outcome = await CheckinService.run(accountId: account.id)
            RecordStore.merge(outcome: outcome, account: account.id)
            if let reason = heyboxReason(outcome) {
                failures.append(Failure(label: "小黑盒｜\(account.displayName)", reason: reason))
            }
        }

        // 2) 其他平台：同样只跑启用的。
        let platformAccounts = PlatformAccountStore.enabled()
        for account in platformAccounts {
            total += 1
            let result = await PlatformCheckinService.run(account)
            if let reason = platformReason(result, account: account) {
                failures.append(Failure(label: "\(account.platform.label)｜\(account.display)", reason: reason))
            }
        }

        LogStore.info("quick", "一键执行结束：\(total) 个账号，未完成 \(failures.count) 个")

        if total == 0 {
            return "没有启用的账号，先到「账号」页添加或启用"
        }
        if failures.isEmpty {
            await MissedActivityController.end()
            return "全部签到完成"
        }

        // 有漏的：只列没完成的账号和原因；提醒开关开着就同时在锁屏挂一条实时活动。
        let lines = failures.map { "· \($0.label)：\($0.reason)" }
        if MissedReminder.enabled {
            await MissedActivityController.show(
                remaining: failures.count,
                total: total,
                items: failures.map { "\($0.label)：\($0.reason)" }
            )
        }
        return "未完成 \(failures.count) 个：\n" + lines.joined(separator: "\n")
    }

    /// 全部完成返回 nil；否则返回一句原因。
    /// 用户主动关掉的任务只算 skipped，不算失败。
    private static func heyboxReason(_ outcome: CheckinOutcome) -> String? {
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
