import Foundation

// MARK: - 状态

enum TaskStatus: String, Sendable {
    case pending
    case running
    case done
    case failed
    case skipped
}

struct CheckinStep: Sendable {
    let kind: TaskKind
    let status: TaskStatus
    let note: String
}

/// 一次完整执行的结果，界面与快捷指令共用。
struct CheckinOutcome {
    var ok: Bool
    var message: String
    var coin: Int64 = 0
    var exp: Int64 = 0
    var streak: Int64 = 0
    var results: [TaskKind: TaskStatus] = [:]
    var notes: [TaskKind: String] = [:]
    /// 这次根本没跑：同一个账号已经有一份执行在跑，被 `Inflight` 挡下了。
    /// 调用方看到它**不能记失败、不能 merge 记录**，否则一次重复点会把当天记录写坏。
    var skipped: Bool = false
    /// 失败分类，见 `FailureKind`。nil 表示不是失败。与 `PlatformRunResult.errorKind` 同一套口径，
    /// 小黑盒不能因为不走 `PlatformRunResult` 就漏在分类之外。
    var errorKind: FailureKind? = nil
    /// 断网预检没过：这次根本没发请求。**不是失败**——不写记录、不进分母、不挂实时活动。
    var offline: Bool = false

    static func notConnected() -> CheckinOutcome {
        var outcome = CheckinOutcome(ok: false, message: NetworkGate.offlineText)
        outcome.offline = true
        return outcome
    }

    static func failure(_ text: String, kind: FailureKind) -> CheckinOutcome {
        var outcome = CheckinOutcome(ok: false, message: text)
        outcome.errorKind = kind
        return outcome
    }

    static func failure(_ text: String) -> CheckinOutcome {
        failure(text, kind: .unknown)
    }

    static func alreadyRunning(_ display: String) -> CheckinOutcome {
        var outcome = CheckinOutcome(ok: true, message: "这个账号正在执行，已跳过本次重复触发")
        outcome.skipped = true
        return outcome
    }
}

// MARK: - 服务

/// 小黑盒「每日任务」执行器：签到 + 分享帖子 + 分享游戏 + 分享评论。
/// 只做小黑盒，不做 App 内定时（定时交给快捷指令的个人自动化）。
enum CheckinService {

    /// 服务端的 signed_date 是「北京时间第几天」。
    static func beijingDay(_ now: Date = Date()) -> Int64 {
        Int64(floor((now.timeIntervalSince1970 + 8 * 3600) / 86400))
    }

    /// 不传 accountId 时用列表里第一个账号（只有调试入口会这么做）。
    ///
    /// `preflight` 可注入：单账号执行也要先确认有网，否则断网会走成普通失败、
    /// 还会把当天记录写坏。命中预检失败时返回 `offline`，不占 in-flight、不记账。
    static func run(
        accountId: String? = nil,
        preflight: @Sendable () async -> Bool = { await NetworkGate.preflightCached() },
        onStep: (@Sendable (CheckinStep) -> Void)? = nil
    ) async -> CheckinOutcome {
        let picked = accountId.flatMap { AccountStore.find($0)?.config } ?? AccountStore.all().first?.config
        guard let config = picked else {
            return .failure("还没有添加账号，请先在「账号」页登录一次")
        }
        guard await preflight() else {
            LogStore.info("checkin", "网络未连接，这次没有执行")
            return .notConnected()
        }
        let client = HeyboxClient(config: config)
        let account = config.session.heyboxId
        // 同账号已经有执行在跑：直接返回，不排队、不记账。
        let key = InflightKey.heybox(account)
        guard Inflight.claim(key) else {
            LogStore.info("checkin", "\(LogStore.maskId(account)) 正在执行，跳过本次重复触发")
            return .alreadyRunning(account)
        }
        defer { Inflight.release(key) }
        let startedAt = Date()
        LogStore.info("checkin", "\(LogStore.maskId(account)) 开始执行")

        func emit(_ kind: TaskKind, _ status: TaskStatus, _ note: String) {
            onStep?(CheckinStep(kind: kind, status: status, note: note))
        }

        var outcome = CheckinOutcome(ok: true, message: "")

        do {
            // 1. 先看任务列表，已完成的直接跳过（重复执行不会重复上报）。
            // 这里不再用 try? 吞错：登录过期 / 限流 / 断网要带着分类抛给外层，
            // 否则界面拿不到 errorKind，重登入口与分类提示都出不来。
            let root = try await client.tasks()
            let initial = try TaskParser.snapshot(root, account: account)

            for kind in TaskKind.allCases {
                if initial.isFinished(kind.taskId) {
                    outcome.results[kind] = .done
                    outcome.notes[kind] = "之前已完成"
                } else {
                    outcome.results[kind] = .pending
                }
            }

            // 2. 每日签到。今天已经签过就不再打接口，直接按已完成算。
            if outcome.results[.sign] == .done {
                emit(.sign, .done, "之前已完成")
            } else {
                emit(.sign, .running, "正在签到")
                let signResult = try await runSign(client: client)
                outcome.results[.sign] = signResult.status
                outcome.notes[.sign] = signResult.note
                outcome.coin = signResult.coin
                outcome.exp = signResult.exp
                outcome.streak = signResult.streak
                if signResult.status == .failed { outcome.errorKind = outcome.errorKind ?? .unknown }
                emit(.sign, signResult.status, signResult.note)
            }

            // 3. 三个分享任务。分享游戏与分享评论共用一份推荐列表。
            let cache = GameCache(client: client)
            shareLoop: for kind in TaskKind.runOrder where kind != .sign {
                if outcome.results[kind] == .done {
                    emit(kind, .done, "之前已完成")
                    continue
                }
                // 账号二级页里关掉的任务直接跳过，不占请求。
                if !TaskPrefs.isEnabled(kind, account: account) {
                    outcome.results[kind] = .skipped
                    outcome.notes[kind] = "已关闭"
                    emit(kind, .skipped, "已关闭")
                    continue
                }
                emit(kind, .running, "正在准备素材")
                do {
                    let content = try await selectShare(kind, client: client, cache: cache)
                    emit(kind, .running, "正在上报 \(content.summary)")
                    try await sendShareEvents(content: content, client: client)

                    let confirmed = await waitForFinish(kind: kind, client: client, account: account)
                    if confirmed {
                        outcome.results[kind] = .done
                        outcome.notes[kind] = content.summary
                        emit(kind, .done, "已完成（\(content.summary)）")
                    } else {
                        outcome.results[kind] = .failed
                        outcome.notes[kind] = "上报成功但没等到完成状态"
                        emit(kind, .failed, "上报成功但没等到完成状态")
                    }
                } catch {
                    let failureKind = HeyboxError.failureKind(of: error)
                    outcome.errorKind = outcome.errorKind ?? failureKind
                    // 登录失效 / 人机验证：后面的分享也不用试了，带着分类交给外层统一报。
                    if failureKind == .sessionExpired || failureKind == .captcha { throw error }
                    let text = error.localizedDescription
                    outcome.results[kind] = .failed
                    outcome.notes[kind] = text
                    emit(kind, .failed, text)

                    // 撞限流时后面的分享也没戏，直接收手。
                    if failureKind == .rateLimited {
                        for rest in TaskKind.runOrder where rest != .sign {
                            guard outcome.results[rest] == .pending else { continue }
                            outcome.results[rest] = .failed
                            outcome.notes[rest] = "前一步被限流，本次跳过"
                            emit(rest, .failed, "前一步被限流，本次跳过")
                        }
                        break shareLoop
                    }
                }
            }

            // 4. 收尾只补查签到状态，不再重拉任务列表（连打会被限流）。
            if let state = try? await client.signState() {
                let reward = parseReward(state)
                if reward.coin != 0 || reward.exp != 0 {
                    outcome.coin = reward.coin
                    outcome.exp = reward.exp
                    if reward.streak > 0 { outcome.streak = reward.streak }
                }
            }

            // 有任何一项失败/没跑到就不算整体成功；界面据此决定是展示结果还是走错误处理。
            outcome.ok = outcome.errorKind == nil && !TaskKind.allCases.contains { kind in
                let state = outcome.results[kind] ?? .pending
                return state == .failed || state == .pending
            }
            outcome.message = summaryText(outcome)
            let ms = Int(Date().timeIntervalSince(startedAt) * 1000)
            let brief = TaskKind.allCases.map { kind -> String in
                let state = outcome.results[kind] ?? .pending
                let note = outcome.notes[kind] ?? ""
                return note.isEmpty ? "\(kind.rawValue)=\(state.rawValue)" : "\(kind.rawValue)=\(state.rawValue)(\(note))"
            }.joined(separator: ", ")
            LogStore.info("checkin", "\(LogStore.maskId(account)) 结束 \(ms)ms \(brief)")
            return outcome
        } catch let error as HeyboxError {
            LogStore.error("checkin", "\(LogStore.maskId(account)) 中断：\(error.localizedDescription)")
            // 分类由 `HeyboxError.failureKind` 唯一决定，文案只管给人看，不再参与判因。
            // 注意：这里原来「登录已过期」没带 `expired: true`，等于过期了却不给重登入口，
            // 全靠探测那条路兜；现在归类到 `.sessionExpired`，重登入口稳定出现。
            switch error {
            case .sessionExpired:
                return .failure("登录已过期，请在 App 里重新登录", kind: error.failureKind)
            case .deviceTokenInvalid:
                return .failure("设备令牌失效，请在 App 里重新登录", kind: error.failureKind)
            default:
                return .failure(error.localizedDescription, kind: error.failureKind)
            }
        } catch {
            return .failure(error.localizedDescription, kind: FailureKind.from(error))
        }
    }

    // MARK: - 签到

    private struct SignResult {
        var status: TaskStatus
        var note: String
        var coin: Int64 = 0
        var exp: Int64 = 0
        var streak: Int64 = 0
    }

    private static func runSign(client: HeyboxClient) async throws -> SignResult {
        if let state = try? await client.signState(), isSignedToday(state) {
            let reward = parseReward(state)
            return SignResult(
                status: .done,
                note: reward.suffix.isEmpty ? "今日已签到" : "今日已签到" + reward.suffix,
                coin: reward.coin,
                exp: reward.exp,
                streak: reward.streak
            )
        }

        // 签到提交失败（登录过期 / 风控 / 限流）向上抛，保留分类；不再统一降级成「签到请求没有成功」。
        let submitted = try await client.sign()
        var latest = parseReward(submitted)

        // 服务端到账有延迟，轮询几次确认，别把失败当成功报给用户。
        for wait in CheckinPace.signPollWaits {
            await CheckinPace.wait(wait)
            guard let state = try? await client.signState() else { continue }
            let reward = parseReward(state)
            if reward.coin != 0 || reward.exp != 0 { latest = reward }
            if isSignedToday(state) {
                return SignResult(
                    status: .done,
                    note: "签到成功" + latest.suffix,
                    coin: latest.coin,
                    exp: latest.exp,
                    streak: latest.streak
                )
            }
        }
        return SignResult(
            status: .failed,
            note: "签到已发出但没确认到账",
            coin: latest.coin,
            exp: latest.exp,
            streak: latest.streak
        )
    }

    // MARK: - 素材

    final class GameCache {
        private let client: HeyboxClient
        private var items: [(appId: String, hSrc: String)]?

        init(client: HeyboxClient) { self.client = client }

        func load() async throws -> [(appId: String, hSrc: String)] {
            if let items { return items }
            let list = try await client.recommendedGames()
            items = list
            return list
        }
    }

    private static func selectShare(
        _ kind: TaskKind,
        client: HeyboxClient,
        cache: GameCache
    ) async throws -> ShareContent {
        switch kind {
        case .sharePost:
            let posts = try await client.feeds()
            // 每天分享同一条帖子是最明显的机器特征，候选里随机挑。
            guard let post = posts.shuffled().first else {
                throw HeyboxError.response("没有找到可分享的帖子")
            }
            return .link(linkId: post.linkId, hSrc: post.hSrc)

        case .shareGame:
            let games = try await cache.load()
            guard let game = Array(games.prefix(10)).shuffled().first else {
                throw HeyboxError.response("没有找到可分享的游戏")
            }
            return .gameDetail(appId: game.appId, hSrc: game.hSrc)

        case .shareComment:
            let games = try await cache.load()
            guard !games.isEmpty else {
                throw HeyboxError.response("没有找到可分享的游戏")
            }
            // 只试前 3 个：每个游戏多打一次评论接口，就是在给限流递刀。
            for game in Array(games.prefix(3)).shuffled() {
                let comments: [(userid: String, linkId: String)]
                do {
                    comments = try await client.gameComments(appId: game.appId)
                } catch {
                    if error.localizedDescription.contains("频繁") {
                        throw HeyboxError.response("游戏评价接口请求过于频繁，稍后再试")
                    }
                    throw error
                }
                guard let review = Array(comments.prefix(8)).shuffled().first else {
                    await CheckinPace.randomWait(0.8...1.5)
                    continue
                }
                if let linkId = try? await client.commentShareLinkId(appId: game.appId, userid: review.userid) {
                    return .gameComment(linkId: linkId)
                }
            }
            throw HeyboxError.response("没有找到可分享的游戏评价")

        case .sign:
            throw HeyboxError.input("签到不是分享任务")
        }
    }

    /// show / tap / success 三连上报，间隔与上游一致（随机，避免固定节奏）。
    private static func sendShareEvents(content: ShareContent, client: HeyboxClient) async throws {
        let sessionId = UUID().uuidString
        for action in ["show", "tap", "success"] {
            let json = try TaskParser.shareEventJson(
                action: action,
                content: content,
                sessionId: sessionId,
                timeSec: Int64(Date().timeIntervalSince1970)
            )
            try await client.report(sessionId: sessionId, eventsJson: json)

            switch action {
            case "show":
                await CheckinPace.randomWait(1.2...3.7)
            case "tap":
                await CheckinPace.randomWait(3.0...7.0)
            default:
                break
            }
        }
    }

    /// 上报后等服务端把任务置为 finish。上游给到 20 秒，
    /// App 内 4 轮共 18 秒；快捷指令模式压到 2 轮，否则几个任务累加就会超时。
    private static func waitForFinish(
        kind: TaskKind,
        client: HeyboxClient,
        account: String
    ) async -> Bool {
        for delay in CheckinPace.finishPollWaits {
            let jitter = Double.random(in: 0...0.6)
            await CheckinPace.wait(delay + jitter)
            guard let root = try? await client.tasks(),
                  let snapshot = try? TaskParser.snapshot(root, account: account) else { continue }
            if snapshot.isFinished(kind.taskId) { return true }
        }
        return false
    }

    /// 快捷指令用：把所有账号依次跑一遍，返回逐账号的结果。
    static func runAll(
        onAccountStart: ((String) -> Void)? = nil,
        onAccountEnd: ((String) -> Void)? = nil,
        onStep: (@Sendable (String, CheckinStep) -> Void)? = nil,
        /// 某个账号因为「已经在跑」被跳过时回调（App 内用它弹窗；快捷指令忽略）。
        onSkipped: ((String, String) -> Void)? = nil,
        /// 执行前断网预检：不通就整批不跑，不把每个账号都记成失败（测试可注入）。
        preflight: @Sendable () async -> Bool = { await NetworkGate.preflightCached() }
    ) async -> String {
        let all = AccountStore.all()
        guard !all.isEmpty else {
            return "还没有添加账号，请先在 App 的「账号」页登录一次"
        }

        // 只跑「启用」的账号；全停用时给一句明确的话，不要沉默。
        let accounts = all.filter { $0.enabled }
        let skipped = all.count - accounts.count
        guard !accounts.isEmpty else {
            LogStore.warn("runAll", "全部账号已停用，跳过执行")
            return "所有账号都已停用，本次没有执行；到「账号」页左滑可以重新启用"
        }

        // 断网预检：不通就整批不跑。断网是全局问题，不该刷一排「网络异常」。
        guard await preflight() else {
            LogStore.warn("runAll", "预检判定断网，整批不执行")
            return NetworkGate.offlineText
        }

        LogStore.info("runAll", "===== 开始一键执行 · \(accounts.count) 个启用账号，跳过 \(skipped) =====")
        var lines: [String] = []
        for account in accounts {
            onAccountStart?(account.id)
            let outcome = await run(accountId: account.id) { step in
                onStep?(account.id, step)
            }
            if outcome.skipped {
                // 被挡下的这次没真跑，不能往当天记录里写东西。
                onSkipped?(account.id, account.displayName)
                onAccountEnd?(account.id)
                lines.append("小黑盒｜\(account.displayName)：\(outcome.message)")
                continue
            }
            if outcome.offline {
                // 批处理中途断网：预检没过，不是失败，同样不能写当天记录。
                onAccountEnd?(account.id)
                lines.append("小黑盒｜\(account.displayName)：\(outcome.message)")
                continue
            }
            RecordStore.merge(outcome: outcome, account: account.id)
            onAccountEnd?(account.id)
            LogStore.info("runAll", "\(LogStore.maskId(account.id)) → \(outcome.message)")
            lines.append("小黑盒｜\(account.displayName)：\(outcome.message)")
        }
        if skipped > 0 {
            lines.append("（另有 \(skipped) 个账号已停用，未执行）")
        }
        let joined = lines.joined(separator: "\n")
        LogStore.info("runAll", "===== 一键执行结束 =====")
        return joined
    }

    // MARK: - 文案

    private static func summaryText(_ outcome: CheckinOutcome) -> String {
        var parts: [String] = []
        let signNote = outcome.notes[.sign] ?? ""
        parts.append(signNote.isEmpty ? (outcome.results[.sign] == .done ? "签到完成" : "签到未完成") : signNote)

        for kind in [TaskKind.sharePost, .shareComment, .shareGame] {
            switch outcome.results[kind] ?? .pending {
            case .done:
                parts.append("\(kind.title)✓")
            case .failed:
                parts.append("\(kind.title)✗")
            default:
                parts.append("\(kind.title)未做")
            }
        }
        return parts.joined(separator: "，")
    }

    // MARK: - 签到状态解析

    struct Reward {
        var coin: Int64 = 0
        var exp: Int64 = 0
        var streak: Int64 = 0

        var suffix: String {
            var parts: [String] = []
            if coin != 0 { parts.append("+\(coin) H 币") }
            if exp != 0 { parts.append("+\(exp) 经验") }
            if streak > 1 { parts.append("连签 \(streak) 天") }
            return parts.isEmpty ? "" : "（" + parts.joined(separator: "，") + "）"
        }
    }

    static func isSignedToday(_ result: [String: Any]) -> Bool {
        let state = result["state"] as? String ?? ""
        guard state == "ok" || state == "ignore" else { return false }
        guard let signedDate = TaskParser.int64(result["signed_date"]) else { return false }
        return signedDate == beijingDay()
    }

    /// 奖励可能平铺在 result 顶层，也可能塞在 popup.data 里（服务端灰度过两版）。
    static func parseReward(_ result: [String: Any]) -> Reward {
        let popup = (result["popup"] as? [String: Any])?["data"] as? [String: Any]
        func value(_ key: String) -> Int64? {
            if let v = TaskParser.int64(result[key]) { return v }
            if let popup, let v = TaskParser.int64(popup[key]) { return v }
            return nil
        }
        return Reward(
            coin: value("sign_in_coin") ?? value("coin") ?? 0,
            exp: value("sign_in_exp") ?? value("exp") ?? 0,
            streak: value("sign_in_streak") ?? value("streak") ?? 0
        )
    }
}
