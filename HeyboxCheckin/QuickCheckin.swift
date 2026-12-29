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

    /// 超时竞速的共享状态：谁先到（正常结果或超时）谁恢复 continuation，只恢复一次。
    private final class RaceBox<T>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<T, Never>?
        private var work: Task<Void, Never>?
        private var timer: Task<Void, Never>?
        private var finished = false

        func attach(_ continuation: CheckedContinuation<T, Never>) {
            lock.lock()
            self.continuation = continuation
            lock.unlock()
        }

        func setWork(_ task: Task<Void, Never>) {
            lock.lock()
            work = task
            let done = finished
            lock.unlock()
            if done { task.cancel() }
        }

        func setTimer(_ task: Task<Void, Never>) {
            lock.lock()
            timer = task
            let done = finished
            lock.unlock()
            if done { task.cancel() }
        }

        func finish(_ value: T) {
            lock.lock()
            guard !finished else {
                lock.unlock()
                return
            }
            finished = true
            let continuation = continuation
            self.continuation = nil
            let work = work
            let timer = timer
            lock.unlock()
            work?.cancel()
            timer?.cancel()
            continuation?.resume(returning: value)
        }
    }

    struct Failure: Sendable {
        var label: String
        var reason: String
        /// 这次没跑（同账号已经在执行、或处在风控暂停期）——不是失败：
        /// 不进「未完成」、不计分母、不触发锁屏实时活动，只在摘要里单独说一句。
        var isSkip: Bool = false
        /// 失败分类（`FailureKind`），nil 表示不是失败或没分类。
        /// 摘要层靠它把「断网导致的多个失败」合并成一条。
        var kind: FailureKind? = nil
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
        // 断网预检：不通就整批不跑。否则 13 个平台各报一次「网络异常」，用户看到一排错误。
        guard await NetworkGate.preflight() else {
            LogStore.warn("quick", "预检判定断网，整批不执行")
            return NetworkGate.offlineText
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
        guard await NetworkGate.preflight() else {
            LogStore.warn("quick", "预检判定断网，指定账号这一批不执行")
            return NetworkGate.offlineText
        }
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
        // 被 in-flight / 风控暂停挡下的账号不算未完成：它们没跑，也没失败。
        var unfinished = ordered.filter { !$0.isSkip }
        let skippedOnes = ordered.filter { $0.isSkip }
        // 断网：两个以上账号都是网络类失败时合并成一条，不再逐平台报错。
        // 快捷指令里账号是并发跑的，没有「连续几个」的概念，所以这里用数量阈值。
        var networkLine: String?
        let networkOnes = unfinished.filter { $0.kind == .network }
        if networkOnes.count >= 2 {
            networkLine = "网络未连接：\(networkOnes.count) 个账号没跑成，连上 Wi-Fi 或移动网络后再试一次"
            unfinished.removeAll { $0.kind == .network }
        }
        LogStore.info("quick", "执行结束：\(total) 个账号，未完成 \(unfinished.count) 个，断网 \(networkOnes.count) 个，跳过 \(skippedOnes.count) 个")

        if ordered.isEmpty {
            if finalize {
                await MissedActivityController.end()
                await ReminderScheduler.cancelToday()
            }
            return total == 1 ? "这个账号签到完成" : "全部签到完成"
        }

        var parts: [String] = []
        if let networkLine {
            parts.append(networkLine)
        }
        if !unfinished.isEmpty {
            parts.append("未完成 \(unfinished.count) 个：\n" + unfinished.map { "· \($0.label)：\($0.reason)" }.joined(separator: "\n"))
        }
        if !skippedOnes.isEmpty {
            // 跳过只是「这次没轮到它跑」，不当作失败，所以不进上面那段。
            // 跳过有两种原因：正在别处执行、风控/验证码暂停今日自动执行。
            parts.append("\(skippedOnes.count) 个这次没跑：\n" + skippedOnes.map { "· \($0.label)：\($0.reason)" }.joined(separator: "\n"))
        }

        // 到点才在锁屏挂实时活动；白天跑完没完成只是记一笔，不打扰。
        // 只有真的未完成才挂，跳过的账号不参与——它们可能马上就跑完了。
        if finalize && MissedReminder.isDueNow && !unfinished.isEmpty {
            await MissedActivityController.show(
                remaining: unfinished.count,
                total: total,
                items: unfinished.map { "\($0.label)：\($0.reason)" }
            )
        }
        // 有账号被跳过时先不收掉提醒：它还没跑完，收掉会让人以为全都好了。
        if finalize && finishedEverything(unfinished: unfinished, skipped: skippedOnes) {
            await MissedActivityController.end()
            await ReminderScheduler.cancelToday()
        }
        return parts.joined(separator: "\n")
    }

    /// 真的全部完成：没有未完成，也没有被跳过的。
    private static func finishedEverything(unfinished: [Failure], skipped: [Failure]) -> Bool {
        unfinished.isEmpty && skipped.isEmpty
    }

    // MARK: - 单账号

    private static func runHeybox(_ account: StoredAccount) async -> Failure? {
        let label = "小黑盒｜\(account.displayName)"
        // 批量入口已经整批预检过（见 runAllEnabled / run(ids:)），单账号这里不再探一次，
        // 否则每个账号多一次 HEAD、白吃 20 秒预算。
        let outcome = await heyboxWithTimeout {
            await CheckinService.run(accountId: account.id, preflight: { true })
        }
        // 「已经在跑」不算失败，也不能写记录；摘要里会单独说明。
        if outcome.skipped { return Failure(label: label, reason: outcome.message, isSkip: true) }
        // 断网预检没过同样不算失败：不写记录、不进分母、不挂实时活动。
        if outcome.offline { return Failure(label: label, reason: outcome.message, isSkip: true, kind: .network) }
        RecordStore.merge(outcome: outcome, account: account.id)
        if let reason = heyboxReason(outcome) {
            return Failure(label: label, reason: reason, kind: outcome.errorKind)
        }
        return nil
    }

    private static func runPlatform(_ account: PlatformAccount) async -> Failure? {
        let label = "\(account.platform.label)｜\(account.display)"
        // 风控 / 人机验证暂停中：快捷指令也不发请求，免得越打越重。
        if RiskGuard.isPaused(account.id) {
            return Failure(label: label, reason: RiskGuard.pausedText(account.id), isSkip: true)
        }
        // 只补没做完的槽：今天已完成的不再打请求，省时间也少一次风控机会。
        // 今天「不适用」的槽（没开会员 / 没绑角色）自动跳过，不占快捷指令的 20 秒预算。
        let notEligible = DailyCache.platformEligibility(account.id)?.notEligibleSlots ?? []
        let wanted = PlatformTaskPrefs.enabledSlots(account.platform, account: account.id)
            .subtracting(notEligible)
        let finished = Set(
            (PlatformRecordStore.today(account: account.id)?.tasks ?? [:])
                .filter { $0.value == PlatformTaskState.finish.rawValue }
                .map(\.key)
        )
        // 暂停中的槽（风控 / 人机验证）：快捷指令算自动执行，跳过不占 20 秒预算。
        let paused = TaskPauseStore.pausedSlots(account: account)
            .subtracting(finished)
        let options = wanted.subtracting(finished).subtracting(paused)
        guard !options.isEmpty else { return nil }
        // 快捷指令每个账号只有 20 秒预算，不重试（重试策略在编排层，这里显式关掉）。
        let result = await platformWithTimeout {
            await PlatformCheckinService.run(account, options: options, retry: .disabled, preflight: { true })
        }
        // 「已经在跑」不算失败，也不能写记录；断网预检没过同样不算失败（整批预检已经挡在前面）。
        if result.offline { return Failure(label: label, reason: result.summary, isSkip: true, kind: .network) }
        if result.skipped { return Failure(label: label, reason: result.summary, isSkip: true) }
        if let reason = platformReason(result, account: account) {
            return Failure(label: label, reason: reason, kind: result.errorKind)
        }
        return nil
    }

    /// 跑一个小黑盒账号并加超时守卫。
    /// 超时返回一条失败结果，并取消后台操作；正常完成返回真实结果。
    private static func heyboxWithTimeout(_ operation: @escaping () async -> CheckinOutcome) async -> CheckinOutcome {
        await withTimeout(.failure("执行超时（\(perAccountSeconds) 秒没跑完），下次到 App 里手动执行一次")) {
            await operation()
        }
    }

    /// 跑一个平台账号并加超时守卫。
    private static func platformWithTimeout(_ operation: @escaping () async -> PlatformRunResult) async -> PlatformRunResult {
        await withTimeout(.failure("执行超时（\(perAccountSeconds) 秒没跑完），下次到 App 里手动执行一次")) {
            await operation()
        }
    }

    /// 真正能封顶的等待：操作放进独立 Task，超时后立刻用超时结果唤醒调用方并取消操作。
    /// 不能用 `withTaskGroup` + `cancelAll()`——结构化并发退出作用域时会等所有子任务跑完，
    /// 操作不响应取消时根本封不了顶。
    private static func withTimeout<T>(_ timeout: @autoclosure @escaping () -> T,
                                       operation: @escaping () async -> T) async -> T {
        let box = RaceBox<T>()
        return await withCheckedContinuation { (continuation: CheckedContinuation<T, Never>) in
            box.attach(continuation)
            let work = Task {
                let value = await operation()
                box.finish(value)
            }
            box.setWork(work)
            let timer = Task {
                do {
                    try await Task.sleep(nanoseconds: perAccountSeconds * 1_000_000_000)
                } catch {
                    return
                }
                box.finish(timeout())
            }
            box.setTimer(timer)
        }
    }

    // MARK: - 判定

    /// 全部完成返回 nil；否则返回一句原因。
    /// 用户主动关掉的任务只算 skipped，不算失败。
    private static func heyboxReason(_ outcome: CheckinOutcome) -> String? {
        // 被 Inflight 挡下的那次什么都没跑，不能判成「任务未完成」。
        if outcome.skipped { return nil }
        // 断网预检没过：整批预检已经挡过，这里再兜一次，绝不写成失败。
        if outcome.offline { return nil }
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
