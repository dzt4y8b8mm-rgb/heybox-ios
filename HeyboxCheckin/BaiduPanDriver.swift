import Foundation
import CryptoKit

/// 百度网盘协议层：照上游 `BaiduPanClient.kt` 1:1 搬。
///
/// 登录和贴吧共用百度账号（`wappass` 通行证），凭据只有 `BDUSS`；签到没有签名、没有设备指纹，
/// 三个通道都是普通 GET：
///
/// - 会员成长值：`/rest/2.0/membership/level?method=signinlist|signin`（超级会员每天 14 点）
/// - 每日答题：`/act/v2/membergrowv2/getdailyquestion|answerquestion`（答案直接在题目里，3 点）
/// - PC 积分签到：`/coins/pc/signinlist|signin`（普通账号也能用）
///
/// 上游这份实现是 2026-12-28 刚合并的，注释里写明**尚未用真实账号验证**；
/// 首次真机执行以日志里的 `error_code` / `errno` 为准，跑通之前不宣称已支持。
struct BaiduPanDriver: PlatformDriver {

    static let platform: PlatformKind = .baidupan

    static let api = "https://pan.baidu.com"
    static let webQuery = "app_id=250528&web=1&clienttype=5&clientinfo=wap"

    static let uaMobile = "Mozilla/5.0 (Linux; Android 11; Pixel 5) AppleWebKit/537.36 "
        + "(KHTML, like Gecko) Chrome/90.0.4430.91 Mobile Safari/537.36"

    /// PC 客户端 8.8.8 的 UA：积分签到通道认这个身份。
    static let uaPC = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
        + "(KHTML, like Gecko) baidunetdisk/8.8.8 Chrome/108.0.5359.215 "
        + "Electron/22.3.27 Safari/537.36;netdisk;8.8.8.101;PC;PC-Windows;"
        + "10.0.26200;WindowsBaiduYunGuanJia"

    static let growthReferer = "https://pan.baidu.com/wap/svip/growth/task"
    static let pcReferer = "https://pan.baidu.com/operation/activitys/goldcoin"

    /// 已签到的业务码。
    static let growthRepeatCode = 421001
    /// 普通账号没有成长值任务。
    static let growthNotAllowedCode = 421003
    static let answerRepeatCode = 9502

    static let keyBDUSS = "BDUSS"

    static let sessionWords = [
        "账户已过期", "重新登陆", "请先登录", "未登录", "登录已失效", "登录失效",
        "invalid bduss", "not login", "login expired",
    ]
    static let alreadyWords = ["已签到", "重复签到", "已经签到", "repeat"]
    static let answeredWords = ["已答题", "已回答", "重复答题", "exceeded", "超限"]

    // MARK: - 账号标识

    /// 和贴吧同一个口径：`BDUSS` 明文不落进账号列表，用哈希当 id。
    static func accountId(for cookies: [String: String]) -> String? {
        let bduss = cookies[keyBDUSS] ?? ""
        guard !bduss.isEmpty else { return nil }
        let digest = SHA256.hash(data: Data(bduss.utf8))
        return String(digest.map { String(format: "%02x", $0) }.joined().prefix(16))
    }

    // MARK: - 信封

    /// 百度同一套系统里 `error_code` / `errno` 混着用，`data` / `result` 也是。
    struct Envelope {
        var code: Int?
        var message: String
        var data: [String: Any]?

        var ok: Bool { code == 0 }
        var loginExpired: Bool {
            code == -6 || BaiduPanDriver.sessionWords.contains { message.range(of: $0, options: .caseInsensitive) != nil }
        }
        var already: Bool {
            code == BaiduPanDriver.growthRepeatCode
                || BaiduPanDriver.alreadyWords.contains { message.range(of: $0, options: .caseInsensitive) != nil }
        }
    }

    static func envelope(_ json: [String: Any]) -> Envelope {
        let code: Int?
        if let value = json["error_code"] as? NSNumber {
            code = value.intValue
        } else if let value = json["errno"] as? NSNumber {
            code = value.intValue
        } else if json["error_code"] == nil && json["errno"] == nil {
            code = 0
        } else {
            code = nil
        }
        let message = ["error_msg", "show_msg", "error", "errmsg"]
            .compactMap { json[$0] as? String }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty } ?? ""
        let data = (json["data"] as? [String: Any]) ?? (json["result"] as? [String: Any])
        return Envelope(code: code, message: message, data: data)
    }

    /// 百度的布尔值有时是 0/1 或 "true"/"false"，只认 Boolean 会把「已签」读成「没签」。
    static func flag(_ value: Any?) -> Bool {
        if let value = value as? Bool { return value }
        if let value = value as? NSNumber { return value.intValue != 0 }
        if let value = value as? String {
            return ["true", "1"].contains(value.trimmingCharacters(in: .whitespaces).lowercased())
        }
        return false
    }

    static func int64(_ value: Any?) -> Int64? {
        if let value = value as? NSNumber { return value.int64Value }
        if let value = value as? String { return Int64(value) }
        return nil
    }

    // MARK: - 请求头

    static func mobileHeaders(_ referer: String) -> [String: String] {
        [
            "User-Agent": uaMobile,
            "Accept": "application/json, text/plain, */*",
            "Accept-Language": "zh-CN,zh;q=0.9",
            "X-Requested-With": "XMLHttpRequest",
            "Referer": referer,
        ]
    }

    static func pcHeaders() -> [String: String] {
        [
            "User-Agent": uaPC,
            "Accept": "application/json, text/plain, */*",
            "X-Requested-With": "XMLHttpRequest",
            "Referer": pcReferer,
        ]
    }

    // MARK: - 失败分类

    enum PanError: LocalizedError {
        case notJSON
        case sessionExpired(String)
        case risk(String)
        case limited(String)

        var errorDescription: String? {
            switch self {
            case .notJSON: return "百度网盘返回的不是 JSON"
            case .sessionExpired(let text): return text
            case .risk(let text): return text
            case .limited(let text): return text
            }
        }
    }

    static func failureKind(_ error: Error) -> FailureKind {
        if let e = error as? PanError {
            switch e {
            case .sessionExpired: return .sessionExpired
            case .risk: return .riskBlocked
            case .limited: return .rateLimited
            case .notJSON: return .serverChanged
            }
        }
        return FailureKind.from(error)
    }

    static func sessionExpired() -> PlatformRunResult {
        PlatformRunResult.failure("百度网盘登录已过期，请重新登录", kind: .sessionExpired)
    }

    static func failure(from error: Error, prefix: String = "") -> PlatformRunResult {
        let kind = failureKind(error)
        if kind == .sessionExpired { return sessionExpired() }
        let text = error.localizedDescription
        let message = prefix.isEmpty ? text : "\(prefix)：\(text)"
        return PlatformRunResult.failure(message, kind: kind)
    }

    // MARK: - 协议

    static func growthStatus(_ cookies: [String: String]) async throws -> Envelope {
        let response = try await PlatformHTTP.get(
            "\(api)/rest/2.0/membership/level?\(webQuery)&method=signinlist",
            cookies: cookies,
            headers: mobileHeaders(growthReferer)
        )
        return envelope(try json(response))
    }

    struct GrowthSign {
        var code: Int?
        var message: String
        var points: Int64?
        var loginExpired: Bool
        var already: Bool
        var notAllowed: Bool

        var ok: Bool { code == 0 }
    }

    static func growthSign(_ cookies: [String: String]) async throws -> GrowthSign {
        let response = try await PlatformHTTP.get(
            "\(api)/rest/2.0/membership/level?\(webQuery)&method=signin",
            cookies: cookies,
            headers: mobileHeaders(growthReferer)
        )
        let json = try json(response)
        let env = envelope(json)
        let points = int64((json["result"] as? [String: Any])?["points"])
            ?? int64((json["data"] as? [String: Any])?["points"])
        return GrowthSign(
            code: env.code,
            message: env.message,
            points: (points ?? 0) > 0 ? points : nil,
            loginExpired: env.loginExpired,
            already: env.already,
            notAllowed: env.code == growthNotAllowedCode
                || env.message.range(of: "signin not allow", options: .caseInsensitive) != nil
        )
    }

    struct Question {
        var code: Int?
        var message: String
        var data: [String: Any]?

        var ok: Bool { code == 0 }
    }

    static func dailyQuestion(_ cookies: [String: String]) async throws -> Question {
        let response = try await PlatformHTTP.get(
            "\(api)/act/v2/membergrowv2/getdailyquestion?\(webQuery)",
            cookies: cookies,
            headers: mobileHeaders(growthReferer)
        )
        let json = try json(response)
        let env = envelope(json)
        return Question(code: env.code, message: env.message, data: env.data ?? json)
    }

    struct Answer {
        var code: Int?
        var message: String
        var score: Int64?

        var ok: Bool { code == 0 }
    }

    static func answerQuestion(_ cookies: [String: String], askId: Int64, answer: String) async throws -> Answer {
        let encoded = PlatformHTTP.formEncode(answer)
        let response = try await PlatformHTTP.get(
            "\(api)/act/v2/membergrowv2/answerquestion?\(webQuery)&ask_id=\(askId)&answer=\(encoded)",
            cookies: cookies,
            headers: mobileHeaders(growthReferer)
        )
        let json = try json(response)
        let env = envelope(json)
        let data = env.data ?? json
        let message = [env.message, (data["show_msg"] as? String) ?? ""].first { !$0.isEmpty } ?? ""
        let score = int64(data["score"])
        return Answer(code: env.code, message: message, score: (score ?? 0) > 0 ? score : nil)
    }

    static func pcStatus(_ cookies: [String: String]) async throws -> Envelope {
        let response = try await PlatformHTTP.get(
            "\(api)/coins/pc/signinlist?clienttype=8&win64=1&vip=2",
            cookies: cookies,
            headers: pcHeaders()
        )
        return envelope(try json(response))
    }

    struct PcSign {
        var code: Int?
        var message: String
        var loginExpired: Bool
        var already: Bool

        var ok: Bool { code == 0 }
    }

    static func pcSign(_ cookies: [String: String]) async throws -> PcSign {
        let response = try await PlatformHTTP.get(
            "\(api)/coins/pc/signin",
            cookies: cookies,
            headers: pcHeaders()
        )
        let env = envelope(try json(response))
        return PcSign(
            code: env.code,
            message: env.message,
            loginExpired: env.loginExpired,
            already: env.already || alreadyWords.contains {
                env.message.range(of: $0, options: .caseInsensitive) != nil
            }
        )
    }

    struct Member {
        var level: Int64?
        var value: Int64?
    }

    static func memberInfo(_ cookies: [String: String]) async -> Member? {
        do {
            let response = try await PlatformHTTP.get(
                "\(api)/rest/2.0/membership/user?\(webQuery)&method=query",
                cookies: cookies,
                headers: mobileHeaders(growthReferer)
            )
            let json = try json(response)
            let env = envelope(json)
            guard env.ok else { return nil }
            let data = env.data ?? json
            let levelInfo = (json["level_info"] as? [String: Any])
                ?? (data["level_info"] as? [String: Any])
                ?? data
            return Member(
                level: int64(levelInfo["current_level"]).flatMap { $0 > 0 ? $0 : nil },
                value: int64(levelInfo["current_value"]).flatMap { $0 > 0 ? $0 : nil }
            )
        } catch {
            return nil
        }
    }

    /// `PlatformHTTP` 不因非 2xx 抛错，状态码得在这里翻译：401 才是掉登录，
    /// 403 / 412 是风控（不要判用户重登），429 限流，5xx 当接口改版。
    static func json(_ response: PlatformHTTP.Response) throws -> [String: Any] {
        switch response.status {
        case 200...299:
            break
        case 401:
            throw PanError.sessionExpired("百度网盘登录已过期，请重新登录")
        case 403, 412:
            throw PanError.risk("百度网盘暂时拒绝了这次请求（\(response.status)），过会儿再试")
        case 429:
            throw PanError.limited("百度网盘请求太频繁（429），过会儿再试")
        case 500...:
            throw PanError.notJSON
        default:
            break
        }
        guard let value = response.json else { throw PanError.notJSON }
        return value
    }

    // MARK: - 账号资料

    /// 读昵称：`/api/user/getinfo` 回 `records[0].nick_name`。拿不到不影响登录，
    /// 账号 id 统一用 BDUSS 哈希。
    static func resolveProfile(_ cookies: [String: String]) async -> (name: String?, uid: String?)? {
        guard let bduss = cookies[keyBDUSS], !bduss.isEmpty else { return nil }
        guard let response = try? await PlatformHTTP.get(
            "\(api)/api/user/getinfo?need_selfinfo=1",
            cookies: cookies,
            headers: mobileHeaders("\(api)/")
        ), let json = response.json else { return nil }
        let code = int64(json["errno"])
        guard code == 0 else { return nil }
        let records = (json["records"] as? [[String: Any]])
            ?? ((json["data"] as? [String: Any])?["records"] as? [[String: Any]])
            ?? []
        guard let record = records.first else { return nil }
        let name = ["nick_name", "display_name", "priority_name"]
            .compactMap { (record[$0] as? String)?.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
        let uid = ["uk", "user_id", "uid"]
            .compactMap { int64(record[$0]) }
            .first { $0 > 0 }
            .map { "\($0)" }
        return (name, uid)
    }

    // MARK: - 探测

    static func probe(_ cookies: [String: String]) async -> AccountStatus {
        await probeOutcome(cookies).status
    }

    /// 登录态探测：读成长值签到状态。`error_code = -6` 或「账户已过期」才是掉登录；
    /// 普通账号没有成长值任务时，用所有人都有权限的积分通道再探一次，不逼用户重登。
    static func probeOutcome(_ cookies: [String: String]) async -> ProbeOutcome {
        guard let bduss = cookies[keyBDUSS], !bduss.isEmpty else {
            return ProbeOutcome(.expired)
        }
        do {
            let status = try await growthStatus(cookies)
            if status.loginExpired { return ProbeOutcome(.expired) }
            if status.ok { return ProbeOutcome(.ok) }
            return await probeByPoints(cookies, growthMessage: status.message)
        } catch {
            return ProbeOutcome(statusOf(error), refreshed: nil)
        }
    }

    static func probeByPoints(_ cookies: [String: String], growthMessage: String) async -> ProbeOutcome {
        do {
            let status = try await pcStatus(cookies)
            if status.loginExpired { return ProbeOutcome(.expired) }
            if status.ok { return ProbeOutcome(.ok) }
            let text = status.message.isEmpty ? growthMessage : status.message
            return ProbeOutcome(text.isEmpty ? .unknown : .failed(text))
        } catch {
            return ProbeOutcome(statusOf(error), refreshed: nil)
        }
    }

    /// 只读判断今天哪几槽已签：今日页的完成度靠这个对齐服务端，不靠本地记录猜。
    /// 读不到就当没签（交给执行去确认），不把「问不到」当成「已签」。
    static func todayDoneSlots(_ cookies: [String: String]) async -> Set<String> {
        var done: Set<String> = []
        if let growth = try? await growthStatus(cookies),
           growth.ok, flag(growth.data?["today_signed"]) {
            done.insert("growth")
        }
        if let points = try? await pcStatus(cookies),
           points.ok, flag(points.data?["signed_today"]) {
            done.insert("points")
        }
        if let question = try? await dailyQuestion(cookies),
           question.ok, let data = question.data, int64(data["answer_status"]) == 1 {
            done.insert("answer")
        }
        return done
    }

    /// 探测阶段的失败只区分「过期」和「暂时问不到」：403 不当过期。
    static func statusOf(_ error: Error) -> AccountStatus {
        if failureKind(error) == .sessionExpired {
            return .expired
        }
        return .failed(error.localizedDescription)
    }

    // MARK: - 资格检测（超级会员）

    /// 业务码 / 文案判「不是超级会员」：`10001 / not vip`、`421003 / signin not allow`。
    static func notVip(code: Int?, message: String) -> Bool {
        if code == growthNotAllowedCode || code == 10001 { return true }
        let text = message.lowercased()
        return text.contains("not vip") || text.contains("signin not allow")
    }

    /// 网页端模板变量接口的会员字段：`is_vip` / `is_svip` / `is_evip` 直接给会员身份
    /// （f4pan / urldb 同款用法；`fields` 要 URL 编码后带在 query 里）。
    static let templateVipFields = "[\"username\",\"loginstate\",\"is_vip\",\"is_svip\",\"is_evip\"]"

    /// 模板变量返回 → 是否超级会员。nil = 响应里没有会员身份字段（查不到，不判）。
    static func templateSuperVip(_ json: [String: Any]) -> Bool? {
        guard let result = json["result"] as? [String: Any],
              result["is_svip"] != nil || result["is_evip"] != nil else { return nil }
        return flag(result["is_svip"]) || flag(result["is_evip"])
    }

    /// 会员接口（`membership/user?method=query`）返回 → 是否超级会员。nil = 看不出来。
    /// `vip_type`：0 普通 / 1 普通会员 / 2 超级会员 / 3 至尊会员（多个开源脚本的口径）；
    /// 另兼容 Web 端的 `current_product.detail_cluster` 与 `product_infos`（detail_cluster + end_time）。
    static func memberSuperVip(_ json: [String: Any], now: Date = Date()) -> Bool? {
        let env = envelope(json)
        if env.loginExpired { return nil }
        if let code = env.code, code != 0 {
            return notVip(code: code, message: env.message) ? false : nil
        }
        let data = env.data ?? [:]
        for box in [data, json] {
            if let type = int64(box["vip_type"]) { return type >= 2 }
            if let product = box["current_product"] as? [String: Any],
               let cluster = product["detail_cluster"] as? String {
                return cluster.lowercased() == "svip"
            }
        }
        if let infos = (data["product_infos"] ?? json["product_infos"]) as? [[String: Any]] {
            let stamp = Int64(now.timeIntervalSince1970)
            return infos.contains { info in
                (info["detail_cluster"] as? String)?.lowercased() == "svip"
                    && (int64(info["end_time"]) ?? 0) > stamp
            }
        }
        return nil
    }

    /// 只读查一次「是不是超级会员」：先模板变量，再会员接口；两路都没结论返回 nil（不判「不适用」）。
    static func superVip(_ cookies: [String: String]) async -> Bool? {
        do {
            let response = try await PlatformHTTP.get(
                "\(api)/api/gettemplatevariable?channel=chunlei&web=1&app_id=250528&clienttype=0"
                    + "&fields=\(PlatformHTTP.formEncode(templateVipFields))",
                cookies: cookies,
                headers: mobileHeaders("https://pan.baidu.com/disk/home")
            )
            let json = try json(response)
            if int64(json["errno"]) != -6, let verdict = templateSuperVip(json) {
                return verdict
            }
        } catch {
            LogStore.warn("baidupan", "超会判定（模板变量）失败：\(error.localizedDescription)")
        }
        do {
            let response = try await PlatformHTTP.get(
                "\(api)/rest/2.0/membership/user?\(webQuery)&method=query",
                cookies: cookies,
                headers: mobileHeaders(growthReferer)
            )
            return memberSuperVip(try json(response))
        } catch {
            LogStore.warn("baidupan", "超会判定（会员接口）失败：\(error.localizedDescription)")
            return nil
        }
    }

    /// 只读资格检测：成长值签到是超级会员才有的任务（0.25.1 真机：非超会 signin 回 421003 signin not allow）。
    /// 0.26.0 拿 `signinlist` 的 `error_code == 0` 当「已开通」是错的——非超会的 signinlist 也回 0
    /// （上游「非会员成长值签到无权限跳过」夹具就是 `growth_status_unsigned`）；现在改用会员身份接口判。
    /// 每日答题不是超会门槛（0.25.1 真机同一非超会账号答题照常完成、2/2），按题目接口自己的回应判。
    /// 查不到（断网 / 登录过期 / 没见过的响应）一律不判「不适用」。
    static func eligibility(_ cookies: [String: String]) async -> EligibilityReport {
        var report = EligibilityReport()

        if let vip = await superVip(cookies) {
            report.slots["growth"] = vip ? .eligible : .notEligible(reason: "需要超级会员")
        } else {
            // 会员身份两个接口都没查成：退回成长值接口的业务码（10001 / not vip 才判不适用）
            do {
                let status = try await growthStatus(cookies)
                if status.loginExpired {
                    LogStore.warn("baidupan", "资格检测：登录已过期")
                    return report
                }
                if !status.ok, notVip(code: status.code, message: status.message) {
                    report.slots["growth"] = .notEligible(reason: "需要超级会员")
                }
            } catch {
                LogStore.warn("baidupan", "资格检测 growth 失败：\(error.localizedDescription)")
            }
        }

        // 每日答题：有题就能答；只有接口明说 not vip（10001）才判不适用
        do {
            let question = try await dailyQuestion(cookies)
            if question.code == -6 {
                // 登录过期：answer 留 unknown
            } else if question.ok {
                report.slots["answer"] = .eligible
            } else if notVip(code: question.code, message: question.message) {
                // 每日答题不是超级会员门槛（0.26.1 拍板）：接口说这个号不能答题，就按「不能答题」写，
                // 别再说「需要超级会员」。
                report.slots["answer"] = .notEligible(reason: "当前账号不能答题")
            }
        } catch {
            LogStore.warn("baidupan", "资格检测 answer 失败：\(error.localizedDescription)")
        }

        // 资格卡只摆没资格的：成长值不适用 → 一行说明原因
        if report.slots["growth"]?.isNotEligible == true {
            report.rows.append(EligibilityRow(
                id: "vip",
                label: "超级会员",
                bound: false,
                detail: "未开通：成长值签到不适用"
            ))
        }
        if report.slots["answer"]?.isNotEligible == true {
            report.rows.append(EligibilityRow(
                id: "answer",
                label: "每日答题",
                bound: false,
                detail: "当前账号不能答题"
            ))
        }
        return report
    }

    // MARK: - 日常

    func generateQR() async throws -> (url: String, key: String) {
        throw PlatformError.message("百度网盘走网页登录，不出二维码")
    }

    func pollQR(key: String) async throws -> QrPoll {
        throw PlatformError.message("百度网盘走网页登录，不出二维码")
    }

    func runDaily(
        _ account: PlatformAccount,
        options: Set<String>,
        onStep: (@Sendable (String, TaskStatus) -> Void)?
    ) async -> PlatformRunResult {
        let cookies = account.cookies
        guard let bduss = cookies[Self.keyBDUSS], !bduss.isEmpty else {
            return Self.sessionExpired()
        }
        LogStore.info("baidupan", "开始执行：\(LogStore.maskId(account.accountId))")

        var tasks: [String: PlatformTaskState] = [:]
        var rewards: [String: Int64] = [:]
        var lastError = ""
        var networkIncomplete = false
        var didSign = false
        var growthPoints: Int64?
        var answerPoints: Int64?
        var days: Int64?
        var pointsBalance: Int64?

        // 1. 会员成长值签到
        if options.contains("growth") {
            onStep?("growth", .running)
            do {
                let status = try await Self.growthStatus(cookies)
                if status.loginExpired {
                    onStep?("growth", .failed)
                    return Self.sessionExpired()
                }
                if status.ok {
                    days = Self.int64(status.data?["signed_cnt"]).flatMap { $0 > 0 ? $0 : nil }
                    if Self.flag(status.data?["today_signed"]) {
                        tasks["growth"] = .finish
                        onStep?("growth", .done)
                    } else {
                        let sign = try await Self.growthSign(cookies)
                        if sign.loginExpired {
                            onStep?("growth", .failed)
                            return Self.sessionExpired()
                        }
                        if sign.ok {
                            growthPoints = sign.points
                            days = (days ?? 0) + 1
                            tasks["growth"] = .finish
                            didSign = true
                            onStep?("growth", .done)
                        } else if sign.already {
                            tasks["growth"] = .finish
                            onStep?("growth", .done)
                        } else if sign.notAllowed {
                            // 普通账号没有超级会员成长值任务：不是失败，也不是待重试
                            tasks["growth"] = .skip
                            days = nil
                            onStep?("growth", .skipped)
                        } else {
                            tasks["growth"] = .executed
                            days = nil
                            lastError = sign.message.isEmpty ? "成长值签到失败" : sign.message
                            onStep?("growth", .failed)
                        }
                    }
                } else {
                    // 非超级会员：没有成长值任务，跳过，不是失败。
                    tasks["growth"] = .skip
                    onStep?("growth", .skipped)
                }
            } catch {
                let kind = Self.failureKind(error)
                if kind == .sessionExpired {
                    onStep?("growth", .failed)
                    return Self.sessionExpired()
                }
                if kind == .network { networkIncomplete = true }
                if kind == .riskBlocked || kind == .captcha {
                    tasks["growth"] = .paused
                    TaskPauseStore.pauseUntilEndOfDay(
                        account: account.id, slot: "growth",
                        reason: kind == .captcha ? "需要人机验证" : "被风控拦截",
                        guidance: "\(error.localizedDescription)；手动点「执行」仍可试一次"
                    )
                } else {
                    tasks["growth"] = .executed
                }
                lastError = error.localizedDescription
                onStep?("growth", .failed)
            }
        } else {
            // 未启用的槽：不发请求、不上报，也不写终态。
            tasks["growth"] = .waiting
        }

        // 2. 每日答题
        if options.contains("answer") {
            onStep?("answer", .running)
            do {
                let question = try await Self.dailyQuestion(cookies)
                if question.code == -6 {
                    onStep?("answer", .failed)
                    return Self.sessionExpired()
                }
                if question.ok, let data = question.data {
                    let answered = Self.int64(data["answer_status"]) == 1
                    let askId = Self.int64(data["ask_id"]) ?? 0
                    let answer = (data["answer"].flatMap { $0 as? NSNumber }).map { "\($0)" }
                        ?? (data["answer"] as? String)
                    if answered {
                        tasks["answer"] = .finish
                        onStep?("answer", .done)
                    } else if askId > 0, let answer, !answer.isEmpty {
                        let result = try await Self.answerQuestion(cookies, askId: askId, answer: answer)
                        if result.code == -6 {
                            onStep?("answer", .failed)
                            return Self.sessionExpired()
                        }
                        if result.ok {
                            answerPoints = result.score
                            tasks["answer"] = .finish
                            onStep?("answer", .done)
                        } else if result.code == Self.answerRepeatCode
                                    || Self.answeredWords.contains(where: {
                                        result.message.range(of: $0, options: .caseInsensitive) != nil
                                    }) {
                            tasks["answer"] = .finish
                            onStep?("answer", .done)
                        } else {
                            tasks["answer"] = .executed
                            lastError = result.message.isEmpty ? "每日答题失败" : result.message
                            onStep?("answer", .failed)
                        }
                    } else {
                        tasks["answer"] = .skip
                        onStep?("answer", .skipped)
                    }
                } else {
                    tasks["answer"] = .skip
                    onStep?("answer", .skipped)
                }
            } catch {
                let kind = Self.failureKind(error)
                if kind == .sessionExpired {
                    onStep?("answer", .failed)
                    return Self.sessionExpired()
                }
                if kind == .network { networkIncomplete = true }
                if kind == .riskBlocked || kind == .captcha {
                    tasks["answer"] = .paused
                    TaskPauseStore.pauseUntilEndOfDay(
                        account: account.id, slot: "answer",
                        reason: kind == .captcha ? "需要人机验证" : "被风控拦截",
                        guidance: "\(error.localizedDescription)；手动点「执行」仍可试一次"
                    )
                } else {
                    tasks["answer"] = .executed
                }
                lastError = error.localizedDescription
                onStep?("answer", .failed)
            }
        } else {
            // 未启用的槽：不发请求、不上报，也不写终态。
            tasks["answer"] = .waiting
        }

        // 3. PC 积分签到
        if options.contains("points") {
            onStep?("points", .running)
            do {
                let status = try await Self.pcStatus(cookies)
                if status.loginExpired {
                    onStep?("points", .failed)
                    return Self.sessionExpired()
                }
                if status.ok {
                    pointsBalance = Self.int64(status.data?["points_balance"]).flatMap { $0 > 0 ? $0 : nil }
                    if Self.flag(status.data?["signed_today"]) {
                        tasks["points"] = .finish
                        onStep?("points", .done)
                    } else {
                        let sign = try await Self.pcSign(cookies)
                        if sign.loginExpired {
                            onStep?("points", .failed)
                            return Self.sessionExpired()
                        }
                        if sign.ok {
                            tasks["points"] = .finish
                            didSign = true
                            onStep?("points", .done)
                            // 签到前读到的余额是旧值，回读一次才反映本次奖励
                            if let fresh = try? await Self.pcStatus(cookies),
                               let balance = Self.int64(fresh.data?["points_balance"]), balance > 0 {
                                pointsBalance = balance
                            }
                        } else if sign.already {
                            tasks["points"] = .finish
                            onStep?("points", .done)
                        } else {
                            tasks["points"] = .executed
                            lastError = sign.message.isEmpty ? "积分签到失败" : sign.message
                            onStep?("points", .failed)
                        }
                    }
                } else {
                    tasks["points"] = .executed
                    lastError = status.message.isEmpty ? "积分签到状态读取失败" : status.message
                    onStep?("points", .failed)
                }
            } catch {
                let kind = Self.failureKind(error)
                if kind == .sessionExpired {
                    onStep?("points", .failed)
                    return Self.sessionExpired()
                }
                if kind == .network { networkIncomplete = true }
                if kind == .riskBlocked || kind == .captcha {
                    tasks["points"] = .paused
                    TaskPauseStore.pauseUntilEndOfDay(
                        account: account.id, slot: "points",
                        reason: kind == .captcha ? "需要人机验证" : "被风控拦截",
                        guidance: "\(error.localizedDescription)；手动点「执行」仍可试一次"
                    )
                } else {
                    tasks["points"] = .executed
                }
                lastError = error.localizedDescription
                onStep?("points", .failed)
            }
        } else {
            // 未启用的槽：不发请求、不上报，也不写终态。
            tasks["points"] = .waiting
        }

        // 4. 会员信息：只用于展示，失败不影响签到
        let member = await Self.memberInfo(cookies)

        let anyDone = tasks["growth"] == .finish || tasks["answer"] == .finish || tasks["points"] == .finish
        guard anyDone else {
            let message = lastError.isEmpty ? "百度网盘签到失败" : lastError
            if tasks.values.contains(.paused) && !networkIncomplete {
                return PlatformRunResult(
                    success: false,
                    summary: message,
                    tasks: tasks,
                    error: message,
                    errorKind: .unknown
                )
            }
            return PlatformRunResult.failure(
                message,
                kind: networkIncomplete ? .network : .unknown
            )
        }

        let gained = (growthPoints ?? 0) + (answerPoints ?? 0)
        if gained > 0 { rewards["growth"] = gained }
        if let days { rewards["days"] = days }
        if let pointsBalance { rewards["points"] = pointsBalance }
        if let level = member?.level { rewards["level"] = level }
        if let value = member?.value { rewards["growth_value"] = value }
        rewards["signed"] = 1

        var parts: [String] = ["百度网盘", didSign ? "签到成功" : "今日已签到"]
        if gained > 0 { parts.append("成长值 +\(gained)") }
        if let days { parts.append("连签 \(days) 天") }
        if let pointsBalance { parts.append("积分 \(pointsBalance)") }
        if tasks["points"] == .finish && pointsBalance == nil { parts.append("积分已签") }
        if tasks["points"] == .paused { parts.append("（积分签到暂停中）") }
        else if tasks["growth"] == .paused { parts.append("（成长值签到暂停中）") }
        else if tasks["answer"] == .paused { parts.append("（每日答题暂停中）") }
        else if tasks["points"] == .executed { parts.append("（积分签到待重试）") }
        else if tasks["growth"] == .executed { parts.append("（成长值签到待重试）") }

        var labels: [String: String] = [:]
        if let level = member?.level { labels["level"] = "会员等级" }
        if let value = member?.value { labels["growth_value"] = "成长值" }

        return PlatformRunResult(
            success: true,
            summary: parts.joined(separator: " · "),
            tasks: tasks,
            rewards: rewards,
            labels: labels,
            balance: pointsBalance,
            error: nil
        )
    }
}
