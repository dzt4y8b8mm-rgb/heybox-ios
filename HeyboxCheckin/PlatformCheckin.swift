import Foundation

// MARK: - 任务范围

/// 每个平台账号跑哪些任务。默认按平台的 defaultOffSlots 算（B 站分享、米游社崩坏3 默认关）；
/// 「账号」页进详情页可以逐项开关，动过之后以保存的选择为准。
/// 首页点进去是只读的，只看得到状态。关掉的项不计入完成度分母。
enum PlatformTaskPrefs {

    static func key(_ account: String) -> String { "platform-tasks-\(account)" }

    static func enabledSlots(_ platform: PlatformKind, account: String) -> Set<String> {
        if let saved = UserDefaults.standard.array(forKey: key(account)) as? [String] {
            // 只认这个平台还存在的槽，平台增减任务时不会留下幽灵项。
            return Set(saved).intersection(Set(platform.taskSlots))
        }
        return Set(platform.taskSlots).subtracting(platform.defaultOffSlots)
    }

    static func setEnabled(_ platform: PlatformKind, account: String, slot: String, _ on: Bool) {
        var slots = enabledSlots(platform, account: account)
        if on { slots.insert(slot) } else { slots.remove(slot) }
        UserDefaults.standard.set(Array(slots), forKey: key(account))
    }

    /// 这个平台一共有几项任务（界面列表用，和是否参与无关）。
    static func allSlots(_ platform: PlatformKind) -> [String] { platform.taskSlots }

    static func isEnabled(_ platform: PlatformKind, account: String, slot: String) -> Bool {
        enabledSlots(platform, account: account).contains(slot)
    }

    static func remove(_ account: String) {
        UserDefaults.standard.removeObject(forKey: key(account))
    }
}

// MARK: - 执行调度

/// 非小黑盒平台的执行入口：串行跑，一个账号失败不影响其他账号。
/// 刻意不加 @MainActor：快捷指令在后台运行时主线程被节流，网络请求会一起卡住。
enum PlatformCheckinService {

    /// 跑所有启用的平台账号，返回一行一条的摘要（没有账号时返回空串）。
    ///
    /// 自动路径（「今天」页一键执行）在这里接三层：风控暂停拦截、网络失败重试、
    /// 断网聚合中止。快捷指令不走这里（它有自己的时间预算，见 `QuickCheckin`）。
    static func runAll(
        onAccount: ((String) -> Void)? = nil,
        onAccountEnd: ((String) -> Void)? = nil,
        onStep: (@Sendable (String, String, TaskStatus) -> Void)? = nil,
        /// 某个账号因为「已经在跑」被跳过时回调（App 内用它弹窗；快捷指令忽略）。
        onSkipped: ((String, String) -> Void)? = nil,
        /// 命中风控或人机验证：需要用户手动处理一次（App 内弹窗）。
        onNeedsManual: ((String, String) -> Void)? = nil,
        /// 账号列表可注入，测试用（默认读启用的账号）。
        accounts overrideAccounts: [PlatformAccount]? = nil,
        /// 断网预检可注入，测试用。
        preflight: @Sendable () async -> Bool = { await NetworkGate.preflightCached() }
    ) async -> String {
        let accounts = overrideAccounts ?? PlatformAccountStore.enabled()
        guard !accounts.isEmpty else { return "" }
        // 断网预检：不通就整批不跑，也不写任何失败记录。
        guard await preflight() else {
            LogStore.warn("平台", "预检判定断网，整批不执行")
            return NetworkGate.offlineText
        }
        var lines: [String] = []
        var gate = NetworkGate.Aggregator()
        for (index, account) in accounts.enumerated() {
            guard let driver = PlatformRegistry.driver(for: account.platform) else { continue }

            // 风控 / 人机验证暂停中：自动路径不发请求，免得越打越重。
            if RiskGuard.isPaused(account.id) {
                let text = RiskGuard.pausedText(account.id)
                LogStore.info("平台", "跳过 \(account.platform.label)｜\(LogStore.maskId(account.accountId))：\(text)")
                lines.append("\(account.platform.label)｜\(LogStore.maskId(account.accountId))：\(text)")
                onAccountEnd?(account.id)
                continue
            }
            onAccount?(account.id)

            // 一键执行只补没做完的：今天已经记成完成（完成状态只增不减）的槽不再打请求。
            // 今天「不适用」的槽（没开会员 / 没绑角色）自动跳过，不占分母也不打请求。
            let notEligible = DailyCache.platformEligibility(account.id)?.notEligibleSlots ?? []
            let wanted = PlatformTaskPrefs.enabledSlots(account.platform, account: account.id)
                .subtracting(notEligible)
            let finished = Set(
                (PlatformRecordStore.today(account: account.id)?.tasks ?? [:])
                    .filter { $0.value == PlatformTaskState.finish.rawValue }
                    .map(\.key)
            )
            // 风控 / 人机验证暂停中的槽：自动执行跳过（暂停期过了自动恢复；手动执行仍可试一次）。
            let paused = TaskPauseStore.pausedSlots(account: account)
                .subtracting(finished)
            let options = wanted.subtracting(finished).subtracting(paused)
            if options.isEmpty {
                if wanted.subtracting(finished).isEmpty {
                    LogStore.info("平台", "跳过 \(account.platform.label)｜\(LogStore.maskId(account.accountId))：今日已完成")
                    lines.append("\(account.platform.label)｜\(LogStore.maskId(account.accountId))：今日已完成，跳过")
                } else {
                    LogStore.info("平台", "跳过 \(account.platform.label)｜\(LogStore.maskId(account.accountId))：任务暂停中")
                    lines.append("\(account.platform.label)｜\(LogStore.maskId(account.accountId))：有暂停中的任务，本次跳过")
                }
                onAccountEnd?(account.id)
                continue
            }

            // 同账号已经被另一条路占着（App 内点了执行、快捷指令同时在跑）：这轮跳过它。
            let key = InflightKey.platform(account.id)
            guard Inflight.claim(key) else {
                LogStore.info("平台", "跳过 \(account.platform.label)｜\(LogStore.maskId(account.accountId))：正在执行")
                onSkipped?(account.id, "\(account.platform.label)｜\(account.display)")
                lines.append("\(account.platform.label)｜\(LogStore.maskId(account.accountId))：这个账号正在执行，已跳过本次重复触发")
                onAccountEnd?(account.id)
                continue
            }
            defer { Inflight.release(key) }
            let started = Date()
            LogStore.info("平台", "开始 \(account.platform.label)｜\(LogStore.maskId(account.accountId)) 槽=\(options.sorted())")
            // 先把要跑的槽标成「等待」，跑到哪一项再改哪一项
            for slot in options.sorted() { onStep?(account.id, slot, .pending) }
            var phases: [String: TaskStatus] = [:]
            // 每次 attempt 拿到轮换后的新凭据就立刻写回并用于下一次重试（不再等整个重试循环结束）。
            var current = account
            // 一键执行算「自动」：B 站分享在风控暂停期内会被跳过（与上游一致）。
            let result = await RunOrigin.$manual.withValue(false) {
                await RetryRunner.run(
                    policy: .standard,
                    failureKind: { $0.errorKind },
                    hasProgress: { $0.tasks.values.contains(.finish) },
                    attempt: {
                        let attemptResult = await driver.runDaily(current, options: options) { slot, status in
                            phases[slot] = status
                            onStep?(account.id, slot, status)
                        }
                        if let cookies = attemptResult.refreshedCookies {
                            if PlatformAccountStore.setCookies(account.id, cookies) {
                                current.cookies = cookies
                            } else {
                                LogStore.error("平台", "\(account.platform.label)｜\(LogStore.maskId(account.accountId)) 新凭据写回失败")
                            }
                        }
                        return attemptResult
                    }
                )
            }
            // 兜底：清掉没进终态的槽的转圈，但绝不能标成 .done——界面会把 .done 画成绿勾。
            for slot in options.sorted() where !Self.isTerminal(phases[slot]) {
                onStep?(account.id, slot, .pending)
            }
            // 被取消（快捷指令超时 / 用户离开）的运行不能再写记录、改状态。
            if Task.isCancelled {
                LogStore.info("平台", "\(account.platform.label)｜\(LogStore.maskId(account.accountId)) 已取消，不记本次结果")
                onAccountEnd?(account.id)
                break
            }
            // 走的是 driver 直调，不会返回 skipped；这里保留判断，防止以后改成调 run() 时漏掉。
            if !result.skipped {
                PlatformRecordStore.merge(result, account: account.id)
                ManualActionStore.merge(account: account.id, result: result)
                TaskPauseStore.reconcile(account: account.id, result: result)
            }
            Self.notePause(result: result, account: account, onNeedsManual: onNeedsManual)
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            LogStore.info("平台", "结束 \(account.platform.label)｜\(LogStore.maskId(account.accountId)) \(ms)ms success=\(result.success) tasks=\(Self.describe(result.tasks)) 摘要=\(result.summary.replacingOccurrences(of: "\n", with: " / "))")
            lines.append(Self.summaryLine(account: account, result: result))
            onAccountEnd?(account.id)

            // 断网聚合：连着两个账号都是网络类失败且一个都没跑成，判定全局断网，中止剩余。
            if gate.record(success: result.success, kind: result.errorKind) {
                let rest = accounts[(index + 1)...]
                for account in rest { onAccountEnd?(account.id) }
                lines.append(NetworkGate.abortedText(remaining: rest.count))
                LogStore.warn("平台", "判定全局断网，中止剩余 \(rest.count) 个账号")
                break
            }
        }
        return lines.joined(separator: "\n")
    }

    /// 一行摘要：`平台｜掩码 ID：summary`，再补「网络未连接」与「待核对」两件事。
    ///
    /// 网络类的 guidance 必须出现在结果里（用户原话：别让我猜为什么没跑成）；
    /// 待核对（`verify`）要说清是哪一项没核对上，否则用户以为全好了。
    static func summaryLine(account: PlatformAccount, result: PlatformRunResult) -> String {
        var text = "\(account.platform.label)｜\(LogStore.maskId(account.accountId))：\(result.summary)"
        if result.errorKind == .network {
            text += "（\(FailureKind.network.guidance)）"
        }
        if !result.verifyNotes.isEmpty {
            text += "（待核对：\(result.verifyNotes.joined(separator: "、"))，下次执行再查）"
        }
        return text
    }

    /// 风控 / 人机验证：记当日暂停并叫用户手动处理；成功一次就清掉暂停。
    static func notePause(
        result: PlatformRunResult,
        account: PlatformAccount,
        onNeedsManual: ((String, String) -> Void)? = nil
    ) {
        if let kind = result.errorKind, kind.shouldPause || kind == .captcha {
            RiskGuard.pause(account.id, reason: kind == .captcha ? .captcha : .riskBlocked)
            LogStore.warn("平台", "\(account.platform.label)｜\(LogStore.maskId(account.accountId)) 记暂停：\(kind.rawValue)")
            onNeedsManual?(account.id, kind.guidance)
        } else if result.success {
            RiskGuard.clear(account.id)
        }
    }

    /// 单独跑一个账号。
    ///
    /// 手动路径：允许多试一次（即使这个账号处在风控暂停期内），所以默认带重试；
    /// 快捷指令调用时传 `.disabled`——那边每个账号只有 20 秒预算。
    ///
    /// `preflight` 可注入：单账号执行也先确认有网。命中就在**占 in-flight、写记录之前**返回，
    /// 不写失败记录、不进分母、不挂实时活动。
    static func run(
        _ account: PlatformAccount,
        options overrideOptions: Set<String>? = nil,
        retry: RetryPolicy = .standard,
        preflight: @Sendable () async -> Bool = { await NetworkGate.preflightCached() },
        onStep: (@Sendable (String, String, TaskStatus) -> Void)? = nil
    ) async -> PlatformRunResult {
        guard await preflight() else {
            LogStore.info("平台", "\(account.platform.label)｜\(LogStore.maskId(account.accountId)) 网络未连接，这次没有执行")
            return .notConnected()
        }
        // 同账号已经有执行在跑：直接返回，不排队、不记账。
        let key = InflightKey.platform(account.id)
        guard Inflight.claim(key) else {
            LogStore.info("平台", "\(account.platform.label)｜\(LogStore.maskId(account.accountId)) 正在执行，跳过本次重复触发")
            return .alreadyRunning()
        }
        defer { Inflight.release(key) }

        guard let driver = PlatformRegistry.driver(for: account.platform) else {
            LogStore.warn("平台", "\(account.platform.label) 还没移植")
            return .failure("这个平台还没移植")
        }
        // 用户自己点的执行：不剔「不适用」的槽——可能刚开了会员 / 刚绑了角色，
        // 以服务端这次的结果为准（自动路径才按资格检测跳过）。
        let options = overrideOptions ?? PlatformTaskPrefs.enabledSlots(account.platform, account: account.id)
        let started = Date()
        LogStore.info("平台", "开始 \(account.platform.label)｜\(LogStore.maskId(account.accountId)) 槽=\(options.sorted())")
        for slot in options.sorted() { onStep?(account.id, slot, .pending) }
        var phases: [String: TaskStatus] = [:]
        var current = account
        // 用户自己点的执行：B 站分享即使挨过风控也允许再试一次（与上游一致）。
        // 手动标记是任务局部的，不会影响同时进行的一键执行。
        let result = await RunOrigin.$manual.withValue(true) {
            await RetryRunner.run(
                policy: retry,
                failureKind: { $0.errorKind },
                hasProgress: { $0.tasks.values.contains(.finish) },
                attempt: {
                    let attemptResult = await driver.runDaily(current, options: options) { slot, status in
                        phases[slot] = status
                        onStep?(account.id, slot, status)
                    }
                    if let cookies = attemptResult.refreshedCookies {
                        if PlatformAccountStore.setCookies(account.id, cookies) {
                            current.cookies = cookies
                        } else {
                            LogStore.error("平台", "\(account.platform.label)｜\(LogStore.maskId(account.accountId)) 新凭据写回失败")
                        }
                    }
                    return attemptResult
                }
            )
        }
        // 兜底：驱动里提前 return 的路径（比如半路发现登录过期）会让某个槽停在
        // 「等待 / 转圈」上，界面就一直转。清成等待（空心圈），不能标 .done 画成绿勾。
        for slot in options.sorted() where !Self.isTerminal(phases[slot]) {
            onStep?(account.id, slot, .pending)
        }
        if Task.isCancelled {
            LogStore.info("平台", "\(account.platform.label)｜\(LogStore.maskId(account.accountId)) 已取消，不记本次结果")
            return result
        }
        PlatformRecordStore.merge(result, account: account.id)
        ManualActionStore.merge(account: account.id, result: result)
        TaskPauseStore.reconcile(account: account.id, result: result)
        Self.notePause(result: result, account: account)
        let ms = Int(Date().timeIntervalSince(started) * 1000)
        LogStore.info("平台", "结束 \(account.platform.label)｜\(LogStore.maskId(account.accountId)) \(ms)ms success=\(result.success) tasks=\(Self.describe(result.tasks)) 摘要=\(result.summary.replacingOccurrences(of: "\n", with: " / "))")
        return result
    }

    /// 这一步是不是已经有了终态（勾 / 叉 / 不适用）。
    static func isTerminal(_ status: TaskStatus?) -> Bool {
        switch status {
        case .done, .failed, .skipped: return true
        default: return false
        }
    }

    /// tasks 打平成 `watch=finish,manga=executed`，一眼能看出卡在哪一步。
    static func describe(_ tasks: [String: PlatformTaskState]) -> String {
        tasks.keys.sorted().map { "\($0)=\(tasks[$0]?.rawValue ?? "?")" }.joined(separator: ",")
    }

    /// 只读探测：登录态 + 能从服务端确认的任务（B 站有经验流水可对账）。
    /// 没有只读接口的平台只能返回登录态，完成度回退到本地记录。
    /// 探测同样占用账号的 Inflight：否则下拉刷新探测与手动/自动执行会同时拿同一张
    /// 旧 refresh_token 去续期，后返回的旧快照把新凭据覆盖掉。忙时返回 `.checking`，
    /// 调用方看到它不要覆盖界面状态。
    static func inspect(_ account: PlatformAccount) async -> Inspection {
        let key = InflightKey.platform(account.id)
        guard Inflight.claim(key) else { return Inspection(.checking) }
        defer { Inflight.release(key) }
        return await inspectLocked(account)
    }

    private static func inspectLocked(_ account: PlatformAccount) async -> Inspection {
        switch account.platform {
        case .mihoyo:
            let probe = await MiHoYoDriver.probe(account.cookies)
            return Inspection(probe)
        case .kuro:
            let probe = await KuroDriver.probe(account.cookies)
            return Inspection(probe)
        case .tieba:
            let probe = await TiebaDriver.probe(account.cookies)
            return Inspection(probe)
        case .weibo:
            let probe = await WeiboDriver.probe(account.cookies)
            return Inspection(probe)
        case .sonkwo:
            // 会刷新 token 的平台走 outcome 版本，新凭据要交回调用方写进账号
            let outcome = await SonkwoDriver.probeOutcome(account.cookies)
            return Inspection(outcome.status, refreshed: outcome.refreshed)
        case .smzdm:
            let probe = await SmzdmDriver.probe(account.cookies)
            return Inspection(probe)
        case .skland:
            let outcome = await SklandDriver.probeOutcome(account.cookies)
            return Inspection(outcome.status, refreshed: outcome.refreshed)
        case .netease:
            let probe = await NeteaseDriver.probe(account.cookies)
            return Inspection(probe)
        case .cloud189:
            let outcome = await Cloud189Driver.probeOutcome(account.cookies)
            return Inspection(outcome.status, refreshed: outcome.refreshed)
        case .quark:
            // 夸克只有服务端记录：探测通过就再读一次 cap_sign，判断今天签没签，今日页才对得上。
            let outcome = await QuarkDriver.probeOutcome(account.cookies)
            guard outcome.status == .ok else {
                return Inspection(outcome.status, refreshed: outcome.refreshed)
            }
            let jar = outcome.refreshed ?? account.cookies
            if let creds = QuarkDriver.credentials(from: jar),
               let info = try? await QuarkDriver.fetchInfo(creds) {
                return Inspection(.ok, done: info.signedToday ? ["sign"] : [], refreshed: outcome.refreshed)
            }
            return Inspection(outcome.status, refreshed: outcome.refreshed)
        case .vivo:
            // vivo 的签到接口同一天再调一次只回「已签到」，所以完成态只能靠探测拿。
            let probe = await VivoDriver.probe(account.cookies)
            return Inspection(probe)
        case .workbuddy:
            // 只读状态接口就能看出今天签没签，探测顺带把续期后的凭据交回调用方。
            let outcome = await WorkBuddyDriver.probeOutcome(account.cookies)
            guard outcome.status == .ok else {
                return Inspection(outcome.status, refreshed: outcome.refreshed)
            }
            let jar = outcome.refreshed ?? account.cookies
            if let status = await WorkBuddyDriver.fetchStatusQuietly(jar),
               case .active(let checkedIn, _, _, _) = status {
                return Inspection(.ok, done: checkedIn ? ["checkin"] : [], refreshed: outcome.refreshed)
            }
            return Inspection(.ok, refreshed: outcome.refreshed)
        case .qidian:
            // 起点有只读的签到详情接口，探测通过后顺带读出今天签没签。
            let outcome = await QidianDriver.probeOutcome(account.cookies)
            guard outcome.status == .ok,
                  let info = QidianDriver.loginInfo(account.cookies),
                  let detail = try? await QidianDriver.checkinDetail(info) else {
                return Inspection(outcome.status, refreshed: outcome.refreshed)
            }
            let done: Set<String> = (detail.todayStatus ?? 0) != 0 ? ["checkin"] : []
            return Inspection(.ok, done: done, refreshed: outcome.refreshed)
        case .baidupan:
            // 三条通道都有只读状态接口：先探登录态，再读出今天哪几槽已签，今日页直接对得上服务端。
            let outcome = await BaiduPanDriver.probeOutcome(account.cookies)
            guard outcome.status == .ok else {
                return Inspection(outcome.status, refreshed: outcome.refreshed)
            }
            let jar = outcome.refreshed ?? account.cookies
            let done = await BaiduPanDriver.todayDoneSlots(jar)
            return Inspection(.ok, done: done, refreshed: outcome.refreshed)
        case .zaimanhua:
            // 再漫画的签到接口同一天再调一次只回「已签到」（errno 1），完成态同样只能靠探测登录。
            // 任务列表里 id=8 的 status 哪一档算「已签」上游也没实测，这里不猜，只判登录态。
            let probe = await ZaimanhuaDriver.probe(account.cookies)
            return Inspection(probe)
        case .oppo:
            // OPPO 商城只读接口能看登录态（isLogin），但读不到「今天签没签」：
            // getSignInDetail 要先知道当月活动的 activityId，上游也没拿它当状态接口，这里只判登录。
            let probe = await OppoDriver.probe(account.cookies)
            return Inspection(probe)
        case .bilibili:
            guard let nav = try? await BilibiliDriver.nav(cookies: account.cookies) else {
                return Inspection(.failed("网络异常"))
            }
            guard nav.isLogin else { return Inspection(.expired) }
            var done: Set<String> = []
            if let progress = await BilibiliDriver.todayProgress(account.cookies) {
                if progress.watched { done.insert("watch") }
                if progress.shared { done.insert("share") }
            }
            return Inspection(.ok, done: done)
        default:
            return Inspection(.unknown)
        }
    }

    /// 探测登录态（B 站直接打 nav，代价很小）。与执行共用 Inflight，忙时返回 `.checking`。
    static func status(_ account: PlatformAccount) async -> AccountStatus {
        let key = InflightKey.platform(account.id)
        guard Inflight.claim(key) else { return .checking }
        defer { Inflight.release(key) }
        return await statusLocked(account)
    }

    private static func statusLocked(_ account: PlatformAccount) async -> AccountStatus {
        switch account.platform {
        case .mihoyo:
            return await MiHoYoDriver.probe(account.cookies)
        case .bilibili:
            guard let nav = try? await BilibiliDriver.nav(cookies: account.cookies) else {
                return .failed("网络异常")
            }
            return nav.isLogin ? .ok : .expired
        case .kuro:
            return await KuroDriver.probe(account.cookies)
        case .tieba:
            return await TiebaDriver.probe(account.cookies)
        case .weibo:
            return await WeiboDriver.probe(account.cookies)
        case .sonkwo:
            // 这四条都会在探测时换新凭据：换到就写回，丢掉等于把账号玩死
            let outcome = await SonkwoDriver.probeOutcome(account.cookies)
            if let fresh = outcome.refreshed { PlatformAccountStore.setCookies(account.id, fresh) }
            return outcome.status
        case .smzdm:
            return await SmzdmDriver.probe(account.cookies)
        case .skland:
            let outcome = await SklandDriver.probeOutcome(account.cookies)
            if let fresh = outcome.refreshed { PlatformAccountStore.setCookies(account.id, fresh) }
            return outcome.status
        case .netease:
            return await NeteaseDriver.probe(account.cookies)
        case .cloud189:
            let outcome = await Cloud189Driver.probeOutcome(account.cookies)
            if let fresh = outcome.refreshed { PlatformAccountStore.setCookies(account.id, fresh) }
            return outcome.status
        case .quark:
            let outcome = await QuarkDriver.probeOutcome(account.cookies)
            if let fresh = outcome.refreshed { PlatformAccountStore.setCookies(account.id, fresh) }
            return outcome.status
        case .vivo:
            return await VivoDriver.probe(account.cookies)
        case .zaimanhua:
            return await ZaimanhuaDriver.probe(account.cookies)
        case .baidupan:
            return await BaiduPanDriver.probe(account.cookies)
        case .qidian:
            return await QidianDriver.probe(account.cookies)
        case .workbuddy:
            let outcome = await WorkBuddyDriver.probeOutcome(account.cookies)
            if let fresh = outcome.refreshed { PlatformAccountStore.setCookies(account.id, fresh) }
            return outcome.status
        case .oppo:
            return await OppoDriver.probe(account.cookies)
        default:
            return .unknown
        }
    }
}

// MARK: - 资格检测（会员 / 绑定）

extension PlatformCheckinService {

    /// 只读的资格检测：没开会员 / 没绑角色 / 企业号这类「今天做不了」的槽，
    /// 在跑之前先标出来（行上「不适用」、开关置灰、不进分母、自动跳过）。
    ///
    /// 查不到（断网 / 风控 / 缺 ltoken / 接口改版）一律不写 notEligible —— 不判「不适用」，
    /// 和以前一样照旧跑、照旧进分母。和 `PlatformKind.hasEligibilityCheck` 一一对应。
    static func eligibility(_ account: PlatformAccount) async -> EligibilityReport {
        // 与执行 / 探测共用 Inflight：资格检测里的换 cred、查角色同样不能和签到并发。
        let key = InflightKey.platform(account.id)
        guard Inflight.claim(key) else { return EligibilityReport() }
        defer { Inflight.release(key) }
        return await eligibilityLocked(account)
    }

    private static func eligibilityLocked(_ account: PlatformAccount) async -> EligibilityReport {
        let cookies = account.cookies
        switch account.platform {
        case .mihoyo:
            let result = await MiHoYoDriver.roleBindings(cookies)
            var report = EligibilityReport()
            report.needsStoken = result.needsStoken
            for r in result.reports {
                report.rows.append(EligibilityRow(
                    id: r.game.rawValue,
                    label: r.game.label,
                    bound: r.bound,
                    detail: r.detail
                ))
                if r.failed {
                    report.slots[r.game.rawValue] = .unknown
                } else {
                    report.slots[r.game.rawValue] = r.bound ? .eligible : .notEligible(reason: "未绑定角色")
                }
            }
            return report

        case .kuro:
            var report = EligibilityReport()
            do {
                let reports = try await KuroDriver.roleBindings(cookies)
                for r in reports {
                    report.rows.append(EligibilityRow(
                        id: r.game.slot,
                        label: r.game.label,
                        bound: r.bound,
                        detail: r.detail
                    ))
                    report.slots[r.game.slot] = r.bound ? .eligible : .notEligible(reason: "未绑定角色")
                }
            } catch {
                // 查不到不等于没绑：留空 → 这些槽算 unknown，不判不适用
                LogStore.warn("kuro", "资格检测失败：\(error.localizedDescription)")
            }
            return report

        case .skland:
            var report = EligibilityReport()
            do {
                let reports = try await SklandDriver.roleBindings(cookies)
                for r in reports {
                    report.rows.append(EligibilityRow(
                        id: r.game.rawValue,
                        label: r.game.label,
                        bound: r.bound,
                        detail: r.detail
                    ))
                    report.slots[r.game.rawValue] = r.bound ? .eligible : .notEligible(reason: "未绑定角色")
                }
            } catch {
                LogStore.warn("skland", "资格检测失败：\(error.localizedDescription)")
            }
            return report

        case .baidupan:
            return await BaiduPanDriver.eligibility(cookies)
        case .bilibili:
            return await BilibiliDriver.eligibility(cookies)

        case .tieba:
            var report = EligibilityReport()
            do {
                let reports = try await TiebaDriver.bindings(cookies)
                if let r = reports.first {
                    report.rows.append(EligibilityRow(
                        id: "sign",
                        label: "关注贴吧",
                        bound: r.bound,
                        detail: r.detail
                    ))
                    report.slots["sign"] = r.bound ? .eligible : .notEligible(reason: "没有关注贴吧")
                }
            } catch {
                LogStore.warn("tieba", "资格检测失败：\(error.localizedDescription)")
            }
            return report

        case .workbuddy:
            return await WorkBuddyDriver.eligibility(cookies)

        case .netease:
            return await NeteaseDriver.eligibility(cookies)

        case .weibo:
            // 微博每日任务是签到自己关注的超话：一个都没关注就「不适用」。
            // 空列表也可能是游客态（掉登录），先确认登录有效才下结论，别把掉登录说成没关注。
            var report = EligibilityReport()
            do {
                let topics = try await WeiboDriver.topics(cookies)
                if topics.isEmpty {
                    try await WeiboDriver.verifyLogin(cookies)
                    report.rows.append(EligibilityRow(
                        id: "topics",
                        label: "关注超话",
                        bound: false,
                        detail: "没有关注超话，超话签到不适用"
                    ))
                    report.slots["topics"] = .notEligible(reason: "没有关注超话")
                } else {
                    report.rows.append(EligibilityRow(
                        id: "topics",
                        label: "关注超话",
                        bound: true,
                        detail: "关注了 \(topics.count) 个超话"
                    ))
                    report.slots["topics"] = .eligible
                }
            } catch {
                LogStore.warn("weibo", "资格检测失败：\(error.localizedDescription)")
            }
            return report

        default:
            return EligibilityReport()
        }
    }
}
