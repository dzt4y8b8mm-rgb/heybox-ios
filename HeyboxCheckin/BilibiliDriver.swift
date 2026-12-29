import Foundation
import CryptoKit

/// B 站协议层：扫码登录 + 观看 / 漫画签到 / 大会员权益 / 分享。
///
/// 登录走扫码：`passport.bilibili.com` 生成二维码，手机用 B 站 App 扫，
/// 轮询拿到 SESSDATA / bili_jct / DedeUserID 就够跑日常了。
/// 不做投币——网页端投币一律要人机验证，不是请求格式能解决的。
struct BilibiliDriver: PlatformDriver {

    static let platform: PlatformKind = .bilibili

    /// 用 iPhone Safari 的 UA：设备就是 iPhone，别冒充桌面 Chrome 被风控盯上。
    static let ua = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) "
        + "AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"

    private static let qrGenerate = "https://passport.bilibili.com/x/passport-login/web/qrcode/generate"
    private static let qrPoll = "https://passport.bilibili.com/x/passport-login/web/qrcode/poll"
    private static let navURL = "https://api.bilibili.com/x/web-interface/nav"
    private static let expLog = "https://api.bilibili.com/x/member/web/exp/log?jsonp=jsonp"
    private static let fingerSpi = "https://api.bilibili.com/x/frontend/finger/spi"
    private static let ticketURL = "https://api.bilibili.com/bapis/bilibili.api.ticket.v1.Ticket/GenWebTicket"
    private static let ticketKey = "XgwSnGZ1p"
    private static let heartbeatURL = "https://api.bilibili.com/x/click-interface/web/heartbeat"
    private static let historyReport = "https://api.bilibili.com/x/v2/history/report"
    private static let rcmdURL = "https://api.bilibili.com/x/web-interface/index/top/rcmd?ps=1&fresh_type=3"
    private static let mangaClockIn = "https://manga.bilibili.com/twirp/activity.v1.Activity/ClockIn"
    private static let vipReceive = "https://api.bilibili.com/x/vip/privilege/receive"
    private static let shareAdd = "https://api.bilibili.com/x/web-interface/share/add"

    private var webHeaders: [String: String] {
        ["User-Agent": Self.ua, "Referer": "https://www.bilibili.com/"]
    }

    // MARK: - 登录

    func generateQR() async throws -> (url: String, key: String) {
        let response = try await PlatformHTTP.get(
            Self.qrGenerate,
            headers: ["User-Agent": Self.ua, "Referer": "https://passport.bilibili.com/login"]
        )
        guard response.int("code") == 0 else {
            throw PlatformError.message("二维码接口返回 \(response.int("code"))")
        }
        let data = response.data()
        let url = data["url"] as? String ?? ""
        let key = data["qrcode_key"] as? String ?? ""
        guard !url.isEmpty, !key.isEmpty else {
            throw PlatformError.message("二维码接口返回不完整")
        }
        return (url, key)
    }

    func pollQR(key: String) async throws -> QrPoll {
        let response = try await PlatformHTTP.get(
            "\(Self.qrPoll)?qrcode_key=\(key)",
            headers: ["User-Agent": Self.ua, "Referer": "https://passport.bilibili.com/login"]
        )
        guard response.status == 200 else {
            return .failed("二维码接口返回 \(response.status)")
        }
        let data = response.data()
        let code = (data["code"] as? NSNumber)?.intValue ?? -1
        switch code {
        case 0:
            // 优先用 Set-Cookie；拿不到时从 data.url 的 query 补齐（B 站成功时两处都有）
            var merged = response.cookies
            for (k, v) in Self.cookiesFromURL(data["url"] as? String ?? "") {
                merged[k] = v
            }
            guard let mid = merged["DedeUserID"], !mid.isEmpty,
                  let sess = merged["SESSDATA"], !sess.isEmpty else {
                return .failed("登录成功但没拿到 Cookie")
            }
            let name = await runCatchingString { try await Self.nav(cookies: merged).uname }
            return .success(cookies: merged.filter { !$0.value.isEmpty }, accountId: mid, displayName: name)
        case 86101:
            return .waiting
        case 86090:
            return .scanned
        case 86038:
            return .expired
        default:
            let message = data["message"] as? String ?? "扫码失败"
            return .failed(message.isEmpty ? "扫码失败" : message)
        }
    }

    /// 登录成功时 data.url 的 query 里带着同一批 Cookie。
    static func cookiesFromURL(_ url: String) -> [String: String] {
        guard let query = url.split(separator: "?", maxSplits: 1).last, url.contains("?") else { return [:] }
        var out: [String: String] = [:]
        for part in query.split(separator: "&") {
            let pair = part.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard pair.count == 2, !pair[0].isEmpty else { continue }
            let name = String(pair[0])
            let value = String(pair[1]).removingPercentEncoding ?? String(pair[1])
            if !value.isEmpty { out[name] = value }
        }
        return out
    }

    // MARK: - 账号信息

    struct Nav {
        var uname: String = ""
        var mid: Int64 = 0
        var money: Int64 = 0
        var level: Int64 = 0
        var isLogin: Bool = false
        var isVip: Bool = false
        /// 大会员类型：0 无、1 月度、2 年度及以上（nav 的 vip.type）。
        var vipType: Int = 0
        /// nav 的 vip.label.text，如「年度大会员」；type 缺失时兜底判年度。
        var vipLabel: String = ""
        var exp: Int64 = 0

        /// 大会员权益只有年度及以上大会员能领：光看 status==1 会把月度会员当成可领。
        var isAnnualVip: Bool {
            guard isVip else { return false }
            if vipType >= 2 { return true }
            return vipLabel.contains("年度")
        }
    }

    static func nav(cookies: [String: String]) async throws -> Nav {
        let response = try await PlatformHTTP.get(Self.navURL, cookies: cookies, headers: [
            "User-Agent": ua, "Referer": "https://www.bilibili.com/"
        ])
        return navInfo(from: response.data())
    }

    /// 解析 nav 响应（纯逻辑，单测覆盖字段口径）。
    static func navInfo(from data: [String: Any]) -> Nav {
        var nav = Nav()
        nav.uname = data["uname"] as? String ?? ""
        nav.mid = (data["mid"] as? NSNumber)?.int64Value ?? 0
        nav.money = (data["money"] as? NSNumber)?.int64Value ?? 0
        nav.isLogin = (data["isLogin"] as? NSNumber)?.boolValue ?? false
        let levelInfo = data["level_info"] as? [String: Any] ?? [:]
        nav.level = (levelInfo["current_level"] as? NSNumber)?.int64Value ?? 0
        nav.exp = (levelInfo["current_exp"] as? NSNumber)?.int64Value ?? 0
        let vip = data["vip"] as? [String: Any] ?? [:]
        nav.isVip = (vip["status"] as? NSNumber)?.intValue == 1
        nav.vipType = (vip["type"] as? NSNumber)?.intValue ?? 0
        let label = vip["label"] as? [String: Any] ?? [:]
        nav.vipLabel = label["text"] as? String ?? ""
        return nav
    }

    // MARK: - 资格检测（年度大会员）

    /// 只读资格检测：大会员权益只有年度及以上大会员能领（月度领取会失败），
    /// 非年度标「不适用」、置灰、不占分母。读不到 nav（断网 / 风控 / 登录过期）不算「不适用」。
    static func eligibility(_ cookies: [String: String]) async -> EligibilityReport {
        guard let profile = try? await BilibiliDriver.nav(cookies: cookies), profile.isLogin else {
            return EligibilityReport()
        }
        return vipEligibility(isLogin: profile.isLogin, isVip: profile.isVip,
                              vipType: profile.vipType, vipLabel: profile.vipLabel)
    }

    /// 大会员权益资格口径（纯逻辑，单测覆盖）。
    static func vipEligibility(isLogin: Bool, isVip: Bool, vipType: Int, vipLabel: String) -> EligibilityReport {
        guard isLogin else { return EligibilityReport() }
        var report = EligibilityReport()
        let annual = isVip && (vipType >= 2 || vipLabel.contains("年度"))
        if annual {
            report.slots["vip"] = .eligible
            report.rows = [EligibilityRow(
                id: "vip", label: "大会员", bound: true,
                detail: "已开通年度大会员：大会员权益可领"
            )]
        } else if isVip {
            report.slots["vip"] = .notEligible(reason: "需要年度大会员")
            report.rows = [EligibilityRow(
                id: "vip", label: "大会员", bound: false,
                detail: "当前不是年度大会员：大会员权益不适用"
            )]
        } else {
            report.slots["vip"] = .notEligible(reason: "需要大会员")
            report.rows = [EligibilityRow(
                id: "vip", label: "大会员", bound: false,
                detail: "未开通：大会员权益不适用"
            )]
        }
        return report
    }

    // MARK: - 设备指纹与票据

    private static let browserCookieKeys: Set<String> = ["buvid3", "buvid4", "buvid_fp", "_uuid", "b_nut"]

    /// 补齐 B 站认设备用的几样 Cookie：没有它们，写接口更容易被风控判定成机器人。
    /// 只补缺的，补不到就留空——假值比没有更糟。
    static func ensureBrowserCookies(_ cookies: [String: String], forceNew: Bool = false) async -> [String: String] {
        var out = cookies
        let missing = browserCookieKeys.subtracting(cookies.keys)
        if !forceNew && missing.isEmpty { return out }

        if forceNew || missing.contains("buvid3") || missing.contains("buvid4") {
            if let spi = try? await PlatformHTTP.get(fingerSpi, headers: ["User-Agent": ua]),
               let b3 = spi.data()["b_3"] as? String,
               let b4 = spi.data()["b_4"] as? String {
                let fresh = forceNew || missing.contains("buvid4")
                if (fresh || missing.contains("buvid3")), !b3.isEmpty { out["buvid3"] = b3 }
                if fresh, !b4.isEmpty { out["buvid4"] = b4 }
            }
        }
        if forceNew || missing.contains("b_nut") {
            out["b_nut"] = String(Int(Date().timeIntervalSince1970))
        }
        if forceNew || missing.contains("_uuid") {
            out["_uuid"] = UUID().uuidString + String(Int(Date().timeIntervalSince1970)) + "infoc"
        }
        if forceNew || missing.contains("buvid_fp"), let b3 = out["buvid3"], !b3.isEmpty {
            out["buvid_fp"] = b3
        }
        return out.filter { !$0.value.isEmpty }
    }

    /// Web 端票据：3 天有效，能明显降低写操作被风控的概率。
    static func ensureTicket(_ cookies: [String: String]) async -> [String: String] {
        let now = Int(Date().timeIntervalSince1970)
        let expires = Int(cookies["bili_ticket_expires"] ?? "0") ?? 0
        if let ticket = cookies["bili_ticket"], !ticket.isEmpty, expires > now + 3600 {
            return cookies
        }
        let sign = hmacHex(key: ticketKey, message: "ts\(now)")
        let csrf = PlatformHTTP.formEncode(cookies["bili_jct"] ?? "")
        let url = "\(ticketURL)?key_id=ec02&hexsign=\(sign)&context%5Bts%5D=\(now)&csrf=\(csrf)"
        guard let response = try? await PlatformHTTP.postForm(
            url, form: [:], cookies: cookies,
            headers: ["User-Agent": ua, "Referer": "https://www.bilibili.com/"]
        ) else { return cookies }
        let data = response.data()
        guard let ticket = data["ticket"] as? String, !ticket.isEmpty else {
            return cookies
        }
        let ttl = (data["ttl"] as? NSNumber)?.intValue ?? 259_200
        var out = cookies
        out["bili_ticket"] = ticket
        out["bili_ticket_expires"] = String(now + ttl)
        return out
    }

    static func hmacHex(key: String, message: String) -> String {
        let symmetric = SymmetricKey(data: Data(key.utf8))
        let mac = HMAC<SHA256>.authenticationCode(for: Data(message.utf8), using: symmetric)
        return mac.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - 今日进度

    struct TodayProgress {
        var exp: Int64 = 0
        var watched = false
        var shared = false
    }

    /// B 站的经验流水就是账号自己的账本：今天哪几件事做过了，它写得很清楚。
    /// 读不到返回 nil（读不到不等于没做过，这时一律照常做）。
    static func todayProgress(_ cookies: [String: String]) async -> TodayProgress? {
        guard let response = try? await PlatformHTTP.get(expLog, cookies: cookies, headers: [
            "User-Agent": ua, "Referer": "https://www.bilibili.com/"
        ]), response.int("code") == 0 else { return nil }
        guard let list = response.data()["list"] as? [[String: Any]] else { return nil }
        let today = shanghaiDay()
        var progress = TodayProgress()
        for item in list {
            let time = item["time"] as? String ?? ""
            guard time.hasPrefix(today) else { continue }
            progress.exp += (item["delta"] as? NSNumber)?.int64Value ?? 0
            let reason = item["reason"] as? String ?? ""
            if reason.contains("观看") { progress.watched = true }
            if reason.contains("分享") { progress.shared = true }
        }
        return progress
    }

    static func todayExp(_ cookies: [String: String]) async -> Int64 {
        await todayProgress(cookies)?.exp ?? 0
    }

    /// 经验日志的时间是东八区，别用手机本地时区，出国会错一天。
    static func shanghaiDay() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: Date())
    }

    // MARK: - 执行

    private struct WatchTarget {
        var aid: Int64
        var cid: Int64
        var bvid: String
        var duration: Int64
    }

    func runDaily(
        _ account: PlatformAccount,
        options: Set<String>,
        onStep: (@Sendable (String, TaskStatus) -> Void)?
    ) async -> PlatformRunResult {
        var cookies = await Self.ensureBrowserCookies(account.cookies)
        cookies = await Self.ensureTicket(cookies)
        /// 请求成功但没核对到账的项（`verify` 类）：观看/分享未结算。
        var verifyNotes: [String] = []

        let nav: Nav
        do {
            nav = try await Self.nav(cookies: cookies)
        } catch {
            // 这里原来用 `try?` 把错误吞了，等于所有失败都写死成「网络异常」。现在按真实错误分类。
            return .failure("连不上 B 站", kind: Self.failureKind(error))
        }
        guard nav.isLogin else {
            return .failure("登录已过期，请重新扫码登录", kind: .sessionExpired)
        }
        let csrf = cookies["bili_jct"] ?? ""
        guard !csrf.isEmpty else {
            return .failure("缺少 bili_jct，请重新扫码登录", kind: .sessionExpired)
        }

        var tasks: [String: PlatformTaskState] = [:]
        var notes: [String] = []
        // 本轮是否真的发起了观看 / 分享上报（没取到视频、暂停中的槽都不算）。
        var watchAttempted = false
        var shareAttempted = false

        let needVideo = options.contains("watch") || options.contains("share")
        let target = needVideo ? await Self.pickVideo(cookies) : nil
        let progress = await Self.todayProgress(cookies)
        // 本轮对账 / 经验核对优先复用已读到的进度，避免重复请求。
        var latestProgress = progress

        // 观看
        if options.contains("watch") {
            if progress?.watched == true {
                onStep?("watch", .done)
                tasks["watch"] = .finish
            } else if let target {
                onStep?("watch", .running)
                watchAttempted = true
                let ok = await Self.reportWatch(cookies, csrf: csrf, target: target, mid: nav.mid)
                tasks["watch"] = ok ? .finish : .executed
                onStep?("watch", ok ? .done : .failed)
                if !ok { notes.append("观看未结算") }
            } else {
                tasks["watch"] = .executed
                onStep?("watch", .failed)
                notes.append("没取到视频，观看已跳过")
            }
        } else {
            tasks["watch"] = .waiting
        }

        // 漫画签到
        if options.contains("manga") {
            onStep?("manga", .running)
            switch await Self.mangaClockIn(cookies, uid: nav.mid) {
            case .done, .already:
                tasks["manga"] = .finish
                onStep?("manga", .done)
            case .failed:
                tasks["manga"] = .executed
                onStep?("manga", .failed)
                notes.append("漫画签到失败")
            }
        } else {
            tasks["manga"] = .waiting
        }

        // 大会员
        if options.contains("vip") {
            if !nav.isAnnualVip {
                // 没开通大会员 / 只是月度大会员：大会员权益只有年度及以上能领，这一项今天不存在，
                // 标成 skip（不适用）让完成度分母把它剔掉，别跑一次再记成失败。
                tasks["vip"] = .skip
                onStep?("vip", .skipped)
                TaskPauseStore.clear(account: account.id, slot: "vip")
                notes.append(nav.isVip ? "大会员权益需要年度大会员" : "大会员权益未生效")
            } else if !RunOrigin.isManual,
                      let pause = TaskPauseStore.entry(account: account.id, slot: "vip") {
                // 上次领大会员权益被风控拦了：暂停期内自动执行不再硬撞，手动执行仍可试一次。
                tasks["vip"] = .paused
                onStep?("vip", .failed)
                notes.append("大会员权益暂停中（\(pause.reason)），\(TaskPauseStore.remainingText(untilMs: pause.until))")
            } else {
                onStep?("vip", .running)
                let outcome = await Self.vipReceive(cookies, csrf: csrf)
                switch outcome {
                case .ok:
                    tasks["vip"] = .finish
                    onStep?("vip", .done)
                    TaskPauseStore.clear(account: account.id, slot: "vip")
                case .blocked(let why):
                    tasks["vip"] = .paused
                    onStep?("vip", .failed)
                    TaskPauseStore.pause(
                        account: account.id, slot: "vip", reason: "被 B 站风控拦截",
                        until: Date().addingTimeInterval(7 * 86_400)
                    )
                    notes.append("大会员权益\(why)，已暂停 7 天（自动执行会跳过）")
                case .notEligible(let why):
                    tasks["vip"] = .skip
                    onStep?("vip", .skipped)
                    TaskPauseStore.clear(account: account.id, slot: "vip")
                    notes.append("大会员权益不适用（\(why)）")
                case .failed(let why):
                    tasks["vip"] = .executed
                    onStep?("vip", .failed)
                    notes.append("大会员权益失败" + (why.isEmpty ? "" : "：\(why)"))
                }
            }
        } else {
            // 未启用只表示这次没跑，不标「不适用」。
            tasks["vip"] = .waiting
        }

        // 分享
        if options.contains("share") {
            if progress?.shared == true {
                onStep?("share", .done)
                tasks["share"] = .finish
            } else if !RunOrigin.isManual,
                      let pause = TaskPauseStore.entry(account: account.id, slot: "share") {
                // 上次被 B 站风控拦了：暂停期内自动执行不再硬撞，免得账号标记更重。
                // 用户自己点执行时照常试一次（与上游一致）。
                // 「风控暂停」不是「不适用」：记 paused，不占完成度分母，但任务行仍标暂停中。
                tasks["share"] = .paused
                onStep?("share", .failed)
                notes.append("分享暂停中（\(pause.reason)），\(TaskPauseStore.remainingText(untilMs: pause.until))")
            } else if let target {
                onStep?("share", .running)
                // 扫码登录的 buvid3 服务端没有设备档案，分享会直接 -403；先补一次，长期复用。
                await Self.ensureDeviceProfile(account: account, cookies: cookies)
                shareAttempted = true
                let outcome = await Self.shareVideo(cookies, csrf: csrf, aid: target.aid, bvid: target.bvid)
                if outcome.ok {
                    tasks["share"] = .finish
                    onStep?("share", .done)
                    TaskPauseStore.clear(account: account.id, slot: "share")
                    if outcome.alreadyShared { notes.append("B 站回「重复分享」，按今日已分享处理") }
                } else if outcome.blocked {
                    // 「账号异常」有两种含义：真被风控，或今天其实已经分享过。
                    // 用 B 站自己的经验流水再判一次，能区分就不误伤。
                    let after = await Self.todayProgress(cookies)
                    if let after { latestProgress = after }
                    if after?.shared == true {
                        tasks["share"] = .finish
                        onStep?("share", .done)
                        TaskPauseStore.clear(account: account.id, slot: "share")
                        notes.append("B 站回「账号异常」，但今日经验里分享已完成")
                    } else {
                        // 风控拦截不是不适用：记 paused（暂停中，不占分母），并停 7 天。
                        tasks["share"] = .paused
                        onStep?("share", .failed)
                        BiliShareGuard.pause(account.id)
                        notes.append("分享被 B 站风控拦截，已暂停 7 天（自动执行会跳过分享）")
                    }
                } else {
                    tasks["share"] = .executed
                    onStep?("share", .failed)
                    notes.append("分享失败" + (outcome.message.map { "：\($0)" } ?? ""))
                }
            } else {
                tasks["share"] = .executed
                onStep?("share", .failed)
                notes.append("没取到视频，分享已跳过")
            }
        } else {
            // 没启用分享：只是没跑，不记 skip（skip 是「不适用」，会被剔出分母）。
            tasks["share"] = .waiting
        }

        // 执行后回读服务端：B 站的经验流水是异步入账的，上报成功不代表立刻能查到。
        // 之前只在执行前读一次，于是刚做完的任务被记成"已执行"、界面不算完成，
        // 用户要再按一次执行才会变绿——表现就是"按一次只完成一个"。
        // 只对「本轮实际执行且尚未 finish」的槽轮询：运行前已完成、未启用或暂停中的槽不再空转等待。
        let watchPending = watchAttempted && tasks["watch"] == .executed
        let sharePending = shareAttempted && tasks["share"] == .executed
        if watchPending || sharePending {
            for _ in 0..<CheckinPace.progressRounds {
                await CheckinPace.wait(1.5)
                guard let after = await Self.todayProgress(cookies) else { continue }
                latestProgress = after
                if after.watched, watchPending, tasks["watch"] != .finish {
                    tasks["watch"] = .finish
                    onStep?("watch", .done)
                    LogStore.info("bilibili", "对账：观看已结算")
                }
                if after.shared, sharePending, tasks["share"] != .finish {
                    tasks["share"] = .finish
                    onStep?("share", .done)
                    LogStore.info("bilibili", "对账：分享已结算")
                }
                let watchOK = !watchPending || tasks["watch"] == .finish
                let shareOK = !sharePending || tasks["share"] == .finish
                if watchOK && shareOK { break }
            }
            notes.removeAll { $0 == "观看未结算" || $0.hasPrefix("分享失败") }
            // 未结算 = 请求发出去了但平台还没给回执，归 `verify`（待核对），不是失败。
            if watchPending, tasks["watch"] != .finish {
                notes.append("观看未结算")
                verifyNotes.append("观看")
            }
            if sharePending, tasks["share"] != .finish {
                notes.append("分享未结算")
                verifyNotes.append("分享")
            }
        }

        // 核对经验：服务端异步结算，立刻读常是 0，等两次再读。
        // 本轮对账时已经读到经验流水就直接复用，不再重复请求 todayExp。
        var exp: Int64
        if let latest = latestProgress {
            exp = latest.exp
        } else {
            exp = await Self.todayExp(cookies)
        }
        let ran = (watchAttempted && tasks["watch"] == .finish)
            || (shareAttempted && tasks["share"] == .finish)
        if exp <= 0 && ran {
            for _ in 0..<CheckinPace.expCheckRounds where exp <= 0 {
                await CheckinPace.wait(5)
                exp = max(exp, await Self.todayExp(cookies))
            }
        }

        var summary = "经验 +\(exp)"
        if ran && exp <= 0 { summary += " · 经验未入账" }
        if !notes.isEmpty { summary += "\n" + notes.joined(separator: "；") }

        // 选中的槽一个都没做成、且有槽真失败（executed）→ 整次 success=false；
        // 全 skip（没开大会员这类不适用）或没请求槽不算失败。
        let success = Self.overallSuccess(tasks: tasks, options: options)
        return PlatformRunResult(
            success: success,
            summary: summary,
            tasks: tasks,
            rewards: ["exp": exp],
            balance: nav.money > 0 ? nav.money : nil,
            refreshedCookies: cookies == account.cookies ? nil : cookies,
            verifyNotes: verifyNotes
        )
    }

    // MARK: - 各任务

    /// 整次执行算不算成功（纯逻辑，单测覆盖）：
    /// - 选中的槽里只要有一个 finish（含部分成功）就算成功；
    /// - 没有 finish 但全是 skip / paused（不适用 / 风控暂停）也不算失败；
    /// - 有槽真失败（executed）且一个都没成 → 全失败，success=false。
    static func overallSuccess(tasks: [String: PlatformTaskState], options: Set<String>) -> Bool {
        let requested = options.compactMap { tasks[$0] }
        return requested.contains(.finish) || !requested.contains(.executed)
    }

    private static func pickVideo(_ cookies: [String: String]) async -> WatchTarget? {
        guard let response = try? await PlatformHTTP.get(rcmdURL, cookies: cookies, headers: [
            "User-Agent": ua, "Referer": "https://www.bilibili.com/"
        ]), let items = response.data()["item"] as? [[String: Any]],
              let first = items.first else { return nil }
        let aid = (first["id"] as? NSNumber)?.int64Value ?? 0
        let cid = (first["cid"] as? NSNumber)?.int64Value ?? 0
        guard aid > 0, cid > 0 else { return nil }
        return WatchTarget(
            aid: aid, cid: cid,
            bvid: first["bvid"] as? String ?? "",
            duration: (first["duration"] as? NSNumber)?.int64Value ?? 0
        )
    }

    private static func reportWatch(_ cookies: [String: String], csrf: String, target: WatchTarget, mid: Int64) async -> Bool {
        let start = Int(Date().timeIntervalSince1970)
        _ = await heartbeat(cookies, csrf: csrf, target: target, mid: mid, played: 0, start: start)
        let maxPlayed = max(1, min(Int(target.duration > 0 ? target.duration : 15), 15))
        let played = Int.random(in: 1...maxPlayed)
        let ok = await heartbeat(cookies, csrf: csrf, target: target, mid: mid, played: played, start: start)
        _ = try? await PlatformHTTP.postForm(
            historyReport,
            form: ["aid": String(target.aid), "cid": String(target.cid), "progres": "300", "csrf": csrf],
            cookies: cookies, headers: ["User-Agent": ua, "Referer": "https://www.bilibili.com/"]
        )
        return ok
    }

    private static func heartbeat(
        _ cookies: [String: String], csrf: String, target: WatchTarget,
        mid: Int64, played: Int, start: Int
    ) async -> Bool {
        guard let response = try? await PlatformHTTP.postForm(
            "\(heartbeatURL)?aid=\(target.aid)&played_time=\(played)",
            form: [
                "aid": String(target.aid),
                "bvid": target.bvid,
                "cid": String(target.cid),
                "mid": String(mid),
                "csrf": csrf,
                "played_time": String(played),
                "real_played_time": String(played),
                "realtime": String(played),
                "start_ts": String(start),
                "type": "3",
                "dt": "2",
                "play_type": "3"
            ],
            cookies: cookies, headers: ["User-Agent": ua, "Referer": "https://www.bilibili.com/"]
        ) else { return false }
        return response.int("code") == 0
    }

    enum MangaResult { case done, already, failed }

    static func mangaClockIn(_ cookies: [String: String], uid: Int64) async -> MangaResult {
        guard let response = try? await PlatformHTTP.postForm(
            mangaClockIn,
            form: ["platform": "android", "uid": String(uid)],
            cookies: cookies, headers: ["User-Agent": ua]
        ) else { return .failed }
        let code = response.string("code")
        let msg = response.string("msg")
        if code == "0" { return .done }
        if msg.contains("duplicate") || msg.contains("重复") { return .already }
        return .failed
    }

    enum VipOutcome: Equatable {
        case ok
        /// 被风控拦了（HTTP 403/412、code -403/-412 或文案带账号异常 / 风控）。
        case blocked(String)
        /// 资格不足（非年度大会员，B 站回 6034010 / 文案带年度大会员）：标不适用，不记失败。
        case notEligible(String)
        case failed(String)
    }

    /// 领大会员权益。以前只返回 Bool，把风控码吞成了普通失败，结果真机被风控拦了
    /// 既看不出原因也没记暂停；现在把风控明确分出来。
    static func vipReceive(_ cookies: [String: String], csrf: String) async -> VipOutcome {
        guard let response = try? await PlatformHTTP.postForm(
            vipReceive, form: ["type": "1", "csrf": csrf],
            cookies: cookies, headers: ["User-Agent": ua, "Referer": "https://www.bilibili.com/"]
        ) else { return .failed("网络异常") }
        return vipOutcome(
            status: response.status,
            isJSON: response.json != nil,
            code: response.int("code"),
            message: response.string("message")
        )
    }

    /// 大会员权益响应分类（纯逻辑，单测覆盖）：风控与普通失败分开。
    static func vipOutcome(status: Int, isJSON: Bool, code: Int, message: String) -> VipOutcome {
        if status == 403 || status == 412 {
            return .blocked("被 B 站风控拦截（HTTP \(status)）")
        }
        guard isJSON else { return .failed("返回异常") }
        switch code {
        case 0:
            return .ok
        case 6034010:
            // 上游注释：没会员去领权益会回 6034010「会员状态异常」；现在按不适用处理，不记失败。
            return .notEligible("需要年度大会员")
        case -403, -412:
            return .blocked("账号异常")
        default:
            if message.contains("年度大会员") || message.contains("仅年") {
                return .notEligible("需要年度大会员")
            }
            if message.contains("账号异常") || message.contains("风控") {
                return .blocked(message.isEmpty ? "账号异常" : message)
            }
            return .failed(message.isEmpty ? "code \(code)" : String(message.prefix(24)))
        }
    }

    /// 返回 B 站原始 code：0 = 成功，-403 = 重复分享 / 风控拒绝（今天多半已经分享过）。
    struct ShareOutcome {
        var ok = false
        /// B 站回「重复分享」（71000）：按今日已分享处理，不算失败。
        var alreadyShared = false
        /// 被风控拦了（403/412 或 -403/-412 或「账号异常」）：不能马上重试。
        var blocked = false
        var message: String?

        init(ok: Bool = false, alreadyShared: Bool = false, blocked: Bool = false, message: String? = nil) {
            self.ok = ok
            self.alreadyShared = alreadyShared
            self.blocked = blocked
            self.message = message
        }
    }

    /// 分享视频。Referer 必须是视频页，首页 Referer 和真实分享差得太远。
    static func shareVideo(_ cookies: [String: String], csrf: String, aid: Int64, bvid: String) async -> ShareOutcome {
        let referer = bvid.isEmpty ? "https://www.bilibili.com/" : "https://www.bilibili.com/video/\(bvid)"
        guard let response = try? await PlatformHTTP.postForm(
            shareAdd, form: ["aid": String(aid), "csrf": csrf],
            cookies: cookies,
            headers: ["User-Agent": ua, "Referer": referer, "Origin": "https://www.bilibili.com"]
        ) else { return ShareOutcome(message: "网络异常") }

        // 403/412 是 B 站的风控挑战页（HTML），不是 JSON；重试只会让标记更重。
        if response.status == 403 || response.status == 412 {
            return ShareOutcome(blocked: true, message: "被 B 站风控拦截（HTTP \(response.status)）")
        }
        guard response.json != nil else { return ShareOutcome(message: "返回异常") }
        let code = response.int("code")
        let message = response.string("message")
        switch code {
        case 0:
            return ShareOutcome(ok: true)
        case 71000:
            return ShareOutcome(ok: true, alreadyShared: true)
        case -403, -412:
            return ShareOutcome(blocked: true, message: "账号异常")
        default:
            if message.contains("账号异常") { return ShareOutcome(blocked: true, message: message) }
            return ShareOutcome(message: message.isEmpty ? "code \(code)" : String(message.prefix(24)))
        }
    }

    /// 给当前的 buvid3 补一份 B 站服务端的设备档案。
    ///
    /// 扫码登录只拿得到 passport 的凭据，buvid3 是后来从 finger/spi 拿的，
    /// B 站没有它的档案；分享这类写接口会直接 -403。上报一次就长期复用，
    /// 只在 buvid3 变了（重登 / 换指纹）后重新做。
    static func ensureDeviceProfile(account: PlatformAccount, cookies: [String: String]) async {
        guard let buvid3 = cookies["buvid3"], !buvid3.isEmpty else { return }
        if BiliShareGuard.gaiaDone(account.id, buvid3: buvid3) { return }

        let uuid = cookies["_uuid"].flatMap { $0.isEmpty ? nil : $0 }
            ?? (UUID().uuidString + String(Int(Date().timeIntervalSince1970)) + "infoc")
        let payload = BilibiliGaia.payload(userAgent: ua, deviceUUID: uuid)
        // 只带设备指纹这一撮，别把登录票据也塞进去。
        var deviceCookies: [String: String] = [:]
        for key in ["buvid3", "buvid4", "buvid_fp", "b_nut", "_uuid"] {
            if let value = cookies[key], !value.isEmpty { deviceCookies[key] = value }
        }
        let body: String
        if let data = try? JSONSerialization.data(withJSONObject: ["payload": payload]),
           let text = String(data: data, encoding: .utf8) {
            body = text
        } else {
            return
        }
        guard let response = try? await PlatformHTTP.postJSON(
            BilibiliGaia.reportURL, body: body, cookies: deviceCookies,
            headers: [
                "User-Agent": ua,
                "Referer": "https://www.bilibili.com/",
                "Origin": "https://www.bilibili.com",
                "Accept": "application/json, text/plain, */*",
                "Content-Type": "application/json",
            ]
        ) else { return }
        if response.int("code") == 0 {
            BiliShareGuard.markGaia(account.id, buvid3: buvid3)
        }
    }
}

/// 跑一个抛错的异步闭包，失败返回 nil。
func runCatchingString(_ work: () async throws -> String) async -> String? {
    (try? await work())
}

// MARK: - 失败分类

extension BilibiliDriver {
    /// 异常 → 失败分类（纯逻辑，单测覆盖）。
    ///
    /// 硬规则：网络层异常一律 `.network`，绝不 `.sessionExpired`——B 站扫码登录很频繁，
    /// 断网被判过期会让用户白白重扫一次。
    static func failureKind(_ error: Error) -> FailureKind {
        // PlatformHTTP 不抛 HTTP 状态错误（状态码由调用方判），能到这里的只有 URL 层异常
        // 与 PlatformError。URL 层一律网络，其余不猜。
        FailureKind.from(error)
    }

    /// 分享结果的分类：风控（403/412/账号异常）与「已经分享过」必须分开。
    static func shareFailureKind(blocked: Bool) -> FailureKind {
        blocked ? .riskBlocked : .unknown
    }
}
