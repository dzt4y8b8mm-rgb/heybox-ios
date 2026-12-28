import Foundation
import CryptoKit

/// 网易云音乐协议层：照上游 `NeteaseClient.kt` 的网页端部分搬。
///
/// 网页登录拿 `MUSIC_U`（登录态）与 `__csrf`；每日签到走网页端
/// `GET /api/point/dailyTask?type=1`，再单独去云贝中心领一次云贝。
/// 黑胶乐签那套 weapi 加密接口（`weapi/vip-center-bff/...`）本版没移植，
/// 见 README「已知限制」。
struct NeteaseDriver: PlatformDriver {

    static let platform: PlatformKind = .netease

    static let dailyTaskURL = "https://music.163.com/api/point/dailyTask"
    static let accountURL = "https://music.163.com/api/nuser/account/get"
    static let yunbeiSignURL = "https://music.163.com/api/pointmall/user/sign"

    static let ua = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
        + "(KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"

    static let headers = [
        "User-Agent": ua,
        "Referer": "https://music.163.com/",
        "Accept": "application/json, text/plain, */*",
    ]

    struct UserInfo {
        var id: String
        var nickname: String?
    }

    // MARK: - 登录能力

    /// 上游支持扫码，但网易云扫码最近常被风控拦（8821），iOS 只做网页登录这一条稳的路。
    func generateQR() async throws -> (url: String, key: String) {
        throw PlatformError.message("网易云只支持网页登录")
    }

    func pollQR(key: String) async throws -> QrPoll {
        throw PlatformError.message("网易云只支持网页登录")
    }

    /// 账号 id：Cookie 里的 `userId`/`MUSIC_U` 派生。真实数字 id 由后台补一次。
    static func accountId(for cookies: [String: String]) -> String? {
        if let id = cookies["userId"], !id.isEmpty, id != "0" { return id }
        if let music = cookies["MUSIC_U"], !music.isEmpty {
            return AccountHash.short("netease:\(music)")
        }
        return nil
    }

    // MARK: - 账号

    static func account(_ cookies: [String: String]) async -> UserInfo? {
        do {
            let response = try await PlatformHTTP.postForm(
                accountURL,
                form: [:],
                cookies: cookies,
                headers: headers
            )
            guard let json = response.json else { return nil }
            guard let account = json["account"] as? [String: Any] else { return nil }
            guard let id = JsonText.string(account, "id"), id != "0" else { return nil }
            let nickname = JsonText.string(json["profile"] as? [String: Any] ?? [:], "nickname")
            return UserInfo(id: id, nickname: nickname)
        } catch {
            LogStore.warn("netease", "读取账号失败：\(error.localizedDescription)")
            return nil
        }
    }

    static func probe(_ cookies: [String: String]) async -> AccountStatus {
        guard cookies["MUSIC_U"]?.isEmpty == false else { return .expired }
        do {
            let response = try await PlatformHTTP.postForm(
                accountURL,
                form: [:],
                cookies: cookies,
                headers: headers
            )
            guard let json = response.json else { return .unknown }
            if let account = json["account"] as? [String: Any],
               let id = JsonText.string(account, "id"), id != "0" {
                return .ok
            }
            let code = JsonText.int(json, "code") ?? -1
            let message = JsonText.string(json, "message") ?? JsonText.string(json, "msg") ?? ""
            // 301 / -462 是明确的登录失效码；文案只认这几种固定说法。
            // 原来这里是 `message.contains("登录")`，太宽——「登录频繁」这类也会被判过期。
            let sessionMarkers = ["登录已失效", "登录失效", "请重新登录", "未登录", "登录过期"]
            if code == 301 || code == -462 || sessionMarkers.contains(where: { message.contains($0) }) {
                return .expired
            }
            return .unknown
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    // MARK: - 日常

    func runDaily(
        _ account: PlatformAccount,
        options: Set<String>,
        onStep: (@Sendable (String, TaskStatus) -> Void)?
    ) async -> PlatformRunResult {
        var jar = account.cookies
        guard jar["MUSIC_U"]?.isEmpty == false else {
            return PlatformRunResult.failure("网易云登录已过期，请重新登录", kind: .sessionExpired)
        }
        var refreshed: [String: String]?

        var tasks: [String: PlatformTaskState] = [:]
        var rewards: [String: Int64] = [:]
        var parts: [String] = []

        // 一、网页端成长值签到：安卓端的 type=0 已经停用，type=1 才是网页端。
        if options.contains("sign") {
            onStep?("sign", .running)
            do {
                let response = try await PlatformHTTP.get(
                    "\(Self.dailyTaskURL)?type=1",
                    cookies: jar,
                    headers: Self.headers
                )
                if !response.cookies.isEmpty {
                    for (key, value) in response.cookies { jar[key] = value }
                }
                let json = response.json ?? [:]
                let code = JsonText.int(json, "code") ?? 0
                let point = JsonText.int(json, "point") ?? 0
                if code == 200, point > 0 {
                    tasks["sign"] = .finish
                    rewards["point"] = point
                    parts.append("成长值 +\(point)")
                    LogStore.info("netease", "成长值签到成功 +\(point)")
                } else if code == -2 {
                    tasks["sign"] = .finish
                    parts.append("今天已签")
                } else if code == 301 {
                    tasks["sign"] = .executed
                    if !response.cookies.isEmpty { refreshed = jar }
                    return PlatformRunResult.failure("网易云登录已过期，请重新登录", kind: .sessionExpired)
                } else if code == 200 {
                    // 服务端关掉入口时也给 200，只拿 msg 说「暂不支持」：必须看到 point 才算签上
                    let note = JsonText.string(json, "msg") ?? "没有返回成长值"
                    tasks["sign"] = .executed
                    parts.append("成长值签到失败：\(note)")
                } else {
                    tasks["sign"] = .executed
                    parts.append("成长值签到失败（code \(code)）")
                }
            } catch {
                onStep?("sign", .failed)
                return PlatformRunResult(success: false, summary: "", tasks: ["sign": .executed],
                                         rewards: [:], labels: [:], balance: nil,
                                         error: "签到失败：\(error.localizedDescription)")
            }
            onStep?("sign", tasks["sign"] == .finish ? .done : .failed)
            try? await Task.sleep(nanoseconds: 600_000_000)
        }

        // 二、云贝中心签到：和成长值不是一个入口，失败也不影响上面那笔。
        if options.contains("yunbei") {
            onStep?("yunbei", .running)
            do {
                let response = try await PlatformHTTP.postForm(
                    Self.yunbeiSignURL,
                    form: [:],
                    cookies: jar,
                    headers: Self.headers
                )
                if !response.cookies.isEmpty {
                    for (key, value) in response.cookies { jar[key] = value }
                }
                let json = response.json ?? [:]
                let code = JsonText.int(json, "code") ?? -1
                let data = json["data"] as? [String: Any] ?? [:]
                let amount = JsonText.int(data, "yunbeiNum") ?? 0
                if code == 200 {
                    tasks["yunbei"] = .finish
                    if amount > 0 { rewards["yunbei"] = amount }
                    parts.append(amount > 0 ? "云贝 +\(amount)" : "云贝已领")
                } else if let msg = JsonText.string(json, "msg"), msg.contains("已") {
                    tasks["yunbei"] = .finish
                    parts.append("云贝已领")
                } else {
                    tasks["yunbei"] = .executed
                    parts.append("云贝签到失败（code \(code)）")
                }
                onStep?("yunbei", tasks["yunbei"] == .finish ? .done : .failed)
            } catch {
                LogStore.warn("netease", "云贝签到异常：\(error.localizedDescription)")
                tasks["yunbei"] = .executed
                parts.append("云贝签到失败")
                onStep?("yunbei", .failed)
            }
        }

        // 三、黑胶乐签：另一套成长值体系。开了开关才跑；非会员也能签，只有领成长值才看会员。
        if options.contains("vip") {
            onStep?("vip", .running)
            let vip = await Self.signVipDaily(jar)
            tasks["vip"] = vip.state == .finish ? .finish : .executed
            if vip.amount > 0 { rewards["vip_points"] = vip.amount }
            if vip.amount > 0 {
                parts.append("黑胶 +\(vip.amount)")
            } else if let why = vip.failed {
                parts.append("黑胶签到失败")
                LogStore.warn("netease", "黑胶乐签没签成：\(why)")
            } else if vip.state == .finish {
                parts.append(vip.already ? "黑胶今日已签" : "黑胶乐签已签")
            }
            onStep?("vip", vip.state == .finish ? .done : .failed)
        }

        if !jar.isEmpty, jar != account.cookies { refreshed = jar }
        let anySuccess = tasks.values.contains(.finish)
        let summary = "网易云 " + parts.joined(separator: " · ")
        return PlatformRunResult(success: anySuccess,
                                 summary: summary,
                                 tasks: tasks,
                                 rewards: rewards,
                                 labels: [:],
                                 balance: nil,
                                 error: anySuccess ? nil : summary,
                                 refreshedCookies: refreshed)
    }
}

// MARK: - 黑胶乐签

extension NeteaseDriver {

    /// 黑胶乐签的几条 weapi 路径，都挂在主站 `music.163.com` 上。
    static let vipBasicPath = "vipnewcenter/app/level/growhpoint/basic"
    static let vipSignPath = "vip-center-bff/task/sign"
    static let vipCheckinDetailPath = "vipnewcenter/app/level/user/checkin/history/detail"
    static let vipSignStatePath = "vipnewcenter/app/minidesk/music/sign/pc"
    static let vipRewardAllPath = "vipnewcenter/app/level/task/reward/getall"

    /// 黑胶乐签的结果。
    struct VipResult {
        /// 这一次实际到账的成长值（0 表示没领到 / 不该领）。
        var amount: Int64 = 0
        /// 没签成时的一句话。
        var failed: String?
        /// 今天早就签过了。
        var already: Bool = false
        /// .waiting 没跑；.finish 签上了；.executed 签了没确认 / 失败。
        var state: PlatformTaskState = .waiting
    }

    /// 签完拉当日详情的请求体：带今天的时间（毫秒）、问类型 1。
    static func vipCheckinDetailPayload(now: Date, csrf: String) -> String {
        let ms = Int64((now.timeIntervalSince1970 * 1000).rounded())
        return "{\"signDayTime\":\"\(ms)\",\"type\":\"1\",\"csrf_token\":\"\(escapeJson(csrf))\"}"
    }

    /// JSON 字符串里的转义：只处理引号和反斜杠。
    static func escapeJson(_ value: String) -> String {
        value.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    /// 乐签卡片里读今天签没签：`today` 标了就看它，没标（未登录时就不标）按「N日」文字认。
    static func vipSigned(in list: [[String: Any]], today: Int) -> Bool? {
        var byDate: Bool?
        for item in list {
            if boolValue(item["today"]) { return boolValue(item["sign"]) }
            if (item["dayText"] as? String) == "\(today)日" { byDate = boolValue(item["sign"]) }
        }
        return byDate
    }

    /// 黑胶乐签：日常的音乐打卡，单独一套成长值体系。
    ///
    /// 照桌面端的流程走，一共四步，少一步都不算签上：
    /// 1. 问会员状态（`data.userLevel`）——会员身份只决定能不能领成长值，乐签本身非会员也能签；
    /// 2. 查今天签没签，签过的不再动；
    /// 3. 签到（`data == true` 才是签上了，光 `code == 200` 不算），签完拉一次当日详情——
    ///    桌面端签完就是这么做的，缺了这一步乐签不生效；
    /// 4. 回查第 2 步确认；是会员再一键领成长值（乐签的成长值不是签完自动到账的）。
    static func signVipDaily(_ cookies: [String: String]) async -> VipResult {
        let csrf = cookies["__csrf"] ?? ""
        guard !csrf.isEmpty else { return VipResult(failed: "缺少 csrf", state: .executed) }
        let authed = "{\"csrf_token\":\"\(escapeJson(csrf))\"}"

        guard let basic = await weapiPost(vipBasicPath, payload: authed, cookies: cookies) else {
            return VipResult(failed: "接口异常", state: .executed)
        }
        guard JsonText.int(basic, "code") == 200 else {
            return VipResult(failed: apiMessage(basic, "会员状态查询失败"), state: .executed)
        }
        // 会员状态在 data.userLevel 下面，不在 data 下面；没有 userLevel 也照签，只是领不了成长值
        let level = (basic["data"] as? [String: Any])?["userLevel"] as? [String: Any] ?? [:]
        let isVip = !level.isEmpty
            && JsonText.int(level, "latestVipStatus") == 1
            && ((JsonText.int(level, "vipType") ?? 0) > 0 || (JsonText.int(level, "latestVipType") ?? 0) > 0)

        if await vipSignedToday(cookies: cookies, csrf: csrf) == true {
            return VipResult(state: .finish, already: true)
        }

        guard let sign = await weapiPost(vipSignPath, payload: authed, cookies: cookies) else {
            return VipResult(failed: "接口异常", state: .executed)
        }
        guard JsonText.int(sign, "code") == 200 else {
            return VipResult(failed: apiMessage(sign, "签到失败"), state: .executed)
        }
        let accepted = boolValue(sign["data"])
        if accepted {
            _ = await weapiPost(
                vipCheckinDetailPath,
                payload: vipCheckinDetailPayload(now: Date(), csrf: csrf),
                cookies: cookies
            )
        }

        // 回查状态才算数：单看签到接口的返回不可靠
        guard await vipSignedToday(cookies: cookies, csrf: csrf) == true else {
            return VipResult(failed: accepted ? "签到未确认" : apiMessage(sign, "签到未完成"), state: .executed)
        }

        // 成长值要另外领，而且只有会员有；满级没得领
        var points: Int64 = 0
        if accepted, isVip, !boolValue(level["maxLevel"]) {
            let before = JsonText.int(level, "growthPoint") ?? 0
            points = await claimVipPoints(cookies: cookies, payload: authed, before: before)
        }
        return VipResult(amount: points, state: .finish, already: !accepted)
    }

    /// 一键领成长值，返回这一趟实际到账多少。
    /// 领取接口只回成功与否，给几分得自己量：领之前和领之后的成长值相减。
    /// 账号里其它已完成的任务会一起领掉，所以可能比乐签本身给的多。
    static func claimVipPoints(cookies: [String: String], payload: String, before: Int64) async -> Int64 {
        guard let claim = await weapiPost(vipRewardAllPath, payload: payload, cookies: cookies) else { return 0 }
        guard JsonText.int(claim, "code") == 200,
              boolValue((claim["data"] as? [String: Any])?["result"]) else { return 0 }
        guard let after = await weapiPost(vipBasicPath, payload: payload, cookies: cookies) else { return 0 }
        let level = (after["data"] as? [String: Any])?["userLevel"] as? [String: Any] ?? [:]
        let now = JsonText.int(level, "growthPoint") ?? before
        return max(0, now - before)
    }

    /// 今天是否已经签过乐签；查不到返回 nil（不能当「签过了」）。
    static func vipSignedToday(cookies: [String: String], csrf: String) async -> Bool? {
        let payload = "{\"type\":\"1\",\"csrf_token\":\"\(escapeJson(csrf))\"}"
        guard let card = await weapiPost(vipSignStatePath, payload: payload, cookies: cookies) else { return nil }
        guard JsonText.int(card, "code") == 200 else { return nil }
        guard let list = (card["data"] as? [String: Any])?["signInfoList"] as? [[String: Any]] else { return nil }
        return vipSigned(in: list, today: Calendar.current.component(.day, from: Date()))
    }

    /// 走 weapi 加密发一个 POST；返回解析好的 JSON，失败返回 nil。
    static func weapiPost(_ path: String, payload: String, cookies: [String: String]) async -> [String: Any]? {
        let form = NeteaseWeApi.encrypt(payload)
        guard !(form["params"] ?? "").isEmpty, !(form["encSecKey"] ?? "").isEmpty else {
            LogStore.warn("netease", "weapi 加密失败")
            return nil
        }
        do {
            let response = try await PlatformHTTP.postForm(
                "https://music.163.com/weapi/\(path)",
                form: form,
                cookies: cookies,
                headers: headers
            )
            return response.json
        } catch {
            LogStore.warn("netease", "weapi \(path) 请求失败：\(error.localizedDescription)")
            return nil
        }
    }

    /// 接口没按预期返回时的一句话：优先用服务端给的说明。
    static func apiMessage(_ json: [String: Any], _ fallback: String) -> String {
        let message = (json["message"] as? String) ?? ""
        if !message.isEmpty { return message }
        let msg = (json["msg"] as? String) ?? ""
        return msg.isEmpty ? fallback : msg
    }

    /// 百度的 0/1、字符串 "true" 都认。
    static func boolValue(_ value: Any?) -> Bool {
        if let value = value as? Bool { return value }
        if let value = value as? NSNumber { return value.intValue != 0 }
        if let value = value as? String {
            return ["true", "1"].contains(value.trimmingCharacters(in: .whitespaces).lowercased())
        }
        return false
    }
}

// MARK: - 失败分类

extension NeteaseDriver {
    /// 异常 → 失败分类（纯逻辑，单测覆盖）。签到链路的过期是 code 301 / -462 判出来的，
    /// 这里只兜底层异常：URL 层算网络，其余不猜。
    static func failureKind(_ error: Error) -> FailureKind {
        FailureKind.from(error)
    }
}
