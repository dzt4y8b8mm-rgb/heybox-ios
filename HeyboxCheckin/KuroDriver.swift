import Foundation
import CryptoKit

/// 库街区协议层：短信验证码登录（H5 通道）+ 鸣潮 / 战双 的月度签到。
///
/// 和上游 Android 版一致：登录态是 H5 登录接口换回来的 `token`，
/// 之后每个请求都带 `token` 头 + `source: h5`。
/// 签到是鸣潮的月度活动，先 `initSignInV2` 看今天签没签，没签再按月份提交 `signInV2`。
/// 不做 App 端签名（上游也没做）。
struct KuroDriver: PlatformDriver {

    static let platform: PlatformKind = .kuro

    static let api = "https://api.kurobbs.com"

    /// 上游同款 UA：接口按 h5 通道走，UA 里带库街区客户端标识。
    static let ua = "Mozilla/5.0 (Linux; Android 13; 2211133C Build/TKQ1.220905.001; wv) "
        + "AppleWebKit/537.36 (KHTML, like Gecko) Version/4.0 "
        + "Chrome/114.0.5735.131 Mobile Safari/537.36 Kuro/1.0.9 KuroGameBox/1.0.9"

    struct Game {
        /// 任务槽 id，和 PlatformKind.taskSlots 里的一致。
        let slot: String
        let label: String
        let gameId: String
        /// 服务端没带 goodsName 时的兜底单位。
        let unit: String
    }

    /// 能签的两款游戏；gameId 由接口侧定义，别自己编。
    static let games: [Game] = [
        Game(slot: "wuthering", label: "鸣潮", gameId: "3", unit: "星声"),
        Game(slot: "pgr", label: "战双", gameId: "2", unit: "螺母"),
    ]

    // MARK: - 错误

    enum KuroError: LocalizedError {
        case message(String)
        case sessionExpired

        var errorDescription: String? {
            switch self {
            case .message(let text): return text
            case .sessionExpired: return "登录已过期，请重新登录库街区"
            }
        }
    }

    private static let codeLoginExpired = [220, 230]
    private static let codeAlready = 1511
    private static let codeActivityEnded = 1505

    // MARK: - 登录

    enum SmsResult {
        case sent
        case needCaptcha
        case failed(String)
    }

    struct LoginPayload {
        var cookies: [String: String]
        var accountId: String
        var displayName: String?
    }

    private static var authHeaders: [String: String] {
        [
            "Content-Type": "application/x-www-form-urlencoded;charset=UTF-8",
            "source": "h5",
            "User-Agent": ua,
            "Referer": "https://www.kurobbs.com/",
        ]
    }

    private static func code(of json: [String: Any]) -> Int {
        (json["code"] as? NSNumber)?.intValue ?? -1
    }

    /// String 或数字都当字符串读：接口里 userId / roleId 这两种类型都出现过。
    private static func text(_ value: Any?) -> String {
        switch value {
        case let text as String: return text
        case let number as NSNumber: return number.stringValue
        default: return ""
        }
    }

    /// 第一步：发短信验证码。
    static func requestSms(phone: String) async -> SmsResult {
        do {
            let response = try await PlatformHTTP.postForm(
                "\(api)/user/getSmsCodeForH5",
                form: ["mobile": phone, "geeTestData": ""],
                headers: authHeaders
            )
            let json = response.jsonObject
            let success = (json["success"] as? Bool) ?? true
            guard code(of: json) == 200, success else {
                let message = text(json["msg"])
                return .failed(message.isEmpty ? "发送验证码失败" : message)
            }
            if let data = json["data"] as? [String: Any], (data["geeTest"] as? Bool) == true {
                return .needCaptcha
            }
            return .sent
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    /// 第二步：用验证码换 token。
    static func login(phone: String, code smsCode: String) async throws -> LoginPayload {
        let response = try await PlatformHTTP.postForm(
            "\(api)/user/loginForH5",
            form: ["mobile": phone, "code": smsCode],
            headers: authHeaders
        )
        let json = response.jsonObject
        let success = (json["success"] as? Bool) ?? true
        guard code(of: json) == 200, success else {
            let message = text(json["msg"])
            throw KuroError.message(message.isEmpty ? "验证码不正确或已过期" : message)
        }
        guard let data = json["data"] as? [String: Any] else {
            throw KuroError.message("库街区登录返回不完整")
        }
        let token = text(data["token"])
        guard !token.isEmpty else {
            throw KuroError.message("库街区没有返回登录令牌")
        }
        let userId = text(data["userId"])
        var cookies: [String: String] = ["token": token]
        if !userId.isEmpty { cookies["user_id"] = userId }
        // 网页端会带这个头，没有真实值时给一个随机值，不伪造 devcode。
        cookies["distinct_id"] = UUID().uuidString

        let fallbackId = Self.md5Prefix(token)
        let name = text(data["userName"])
        return LoginPayload(
            cookies: cookies,
            accountId: userId.isEmpty ? fallbackId : userId,
            displayName: name.isEmpty ? nil : name
        )
    }

    private static func md5Prefix(_ text: String) -> String {
        Insecure.MD5.hash(data: Data(text.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
            .prefix(16)
            .description
    }

    // MARK: - 扫码（库街区没有这条通道）

    func generateQR() async throws -> (url: String, key: String) {
        throw KuroError.message("库街区用短信验证码登录，没有扫码通道")
    }

    func pollQR(key: String) async throws -> QrPoll {
        .failed("库街区没有扫码登录")
    }

    // MARK: - 日常

    func runDaily(
        _ account: PlatformAccount,
        options: Set<String>,
        onStep: (@Sendable (String, TaskStatus) -> Void)?
    ) async -> PlatformRunResult {
        let cookies = account.cookies
        let token = cookies["token"] ?? ""
        guard !token.isEmpty else {
            return .failure("缺少库街区登录令牌，请重新登录", kind: .sessionExpired)
        }
        let userId = cookies["user_id"] ?? ""
        let devCode = cookies["devcode"] ?? ""
        let distinct = cookies["distinct_id"] ?? ""

        let picked = Self.games.filter { options.contains($0.slot) }
        guard !picked.isEmpty else {
            return .failure("没有选择要签到的游戏", kind: .notApplicable)
        }

        var tasks: [String: PlatformTaskState] = [:]
        var notes: [String] = []
        var rewards: [String: Int64] = [:]
        var labels: [String: String] = [:]
        var signed = 0
        var goodsTotal = Int64(0)
        var anySuccess = false
        var networkError = false

        for game in picked {
            // 上次这个游戏人机验证 / 风控暂停了：自动执行跳过，手动点「执行」仍可试一次。
            if !RunOrigin.isManual,
               let pause = TaskPauseStore.entry(account: account.id, slot: game.slot) {
                tasks[game.slot] = .paused
                onStep?(game.slot, .failed)
                notes.append("\(game.label) 暂停中（\(pause.reason)），\(TaskPauseStore.remainingText(untilMs: pause.until))")
                continue
            }
            onStep?(game.slot, .running)
            do {
                switch try await Self.signGame(
                    game,
                    token: token,
                    userId: userId,
                    devCode: devCode,
                    distinct: distinct
                ) {
                case .done(let already, let summary, let goods, let label):
                    tasks[game.slot] = .finish
                    onStep?(game.slot, .done)
                    TaskPauseStore.clear(account: account.id, slot: game.slot)
                    signed += 1
                    anySuccess = true
                    notes.append(summary)
                    goodsTotal += goods
                    if goods > 0 { rewards["goods_\(game.slot)"] = goods }
                    // 奖励名按当天接口返回的真实材料名，不写死「星声 / 螺母」。
                    if !label.isEmpty { labels["goods_\(game.slot)"] = label }
                    _ = already
                case .noRole:
                    // 没绑角色 = 这项今天跑不了，不算失败、也不算进分母。
                    tasks[game.slot] = .skip
                    onStep?(game.slot, .skipped)
                    notes.append("\(game.label) 无角色")
                }
            } catch KuroError.sessionExpired {
                return .failure("登录已过期，请重新登录库街区", kind: .sessionExpired)
            } catch let error as KuroError {
                onStep?(game.slot, .failed)
                let text = error.errorDescription ?? "\(game.label) 失败"
                notes.append(text)
                // 人机验证 / 风控：按槽记暂停到当天结束（自动执行跳过、开关置灰、不进分母），
                // 不再写旧的手动处理卡片——和 B 站 / 米游社统一口径。
                let kind = Self.failureKind(error)
                if kind == .captcha || kind == .riskBlocked {
                    tasks[game.slot] = .paused
                    TaskPauseStore.pauseUntilEndOfDay(
                        account: account.id, slot: game.slot,
                        reason: kind == .captcha ? "需要人机验证" : "被风控拦截",
                        guidance: "\(text)；手动点「执行」仍可试一次"
                    )
                } else {
                    tasks[game.slot] = .executed
                }
            } catch {
                networkError = true
                tasks[game.slot] = .executed
                onStep?(game.slot, .failed)
                notes.append("\(game.label) 网络异常")
            }
        }

        if signed > 0 { rewards["signed"] = Int64(signed) }
        if goodsTotal > 0 { rewards["goods"] = goodsTotal }
        // 全 skip（没绑角色）/ 全暂停都不是失败：保留 tasks 让分母剔掉，别记成失败。
        let allUnavailable = !tasks.isEmpty && tasks.values.allSatisfy { $0 == .skip || $0 == .paused }
        guard anySuccess || allUnavailable else {
            if networkError {
                return .failure("签到失败：网络异常，连不上库街区", kind: .network)
            }
            let message = notes.isEmpty ? "签到失败" : notes.joined(separator: " · ")
            // 有槽暂停时保留 tasks，别让失败分支把暂停状态吞掉。
            if tasks.values.contains(.paused) {
                return PlatformRunResult(
                    success: false,
                    summary: message,
                    tasks: tasks,
                    error: message,
                    errorKind: .unknown
                )
            }
            return .failure(message, kind: .unknown)
        }
        return PlatformRunResult(
            success: true,
            summary: notes.joined(separator: " · "),
            tasks: tasks,
            rewards: rewards,
            labels: labels
        )
    }

    private enum GameOutcome {
        /// label：当天奖励的真实名字与数量（如「星声 ×32」「螺母 ×1500」），多个奖励用「、」连接。
        case done(already: Bool, summary: String, goods: Int64, label: String)
        case noRole
    }

    /// 签一个游戏：读角色 → 看今天签没签 → 没签就提交。
    private static func signGame(
        _ game: Game,
        token: String,
        userId: String,
        devCode: String,
        distinct: String
    ) async throws -> GameOutcome {
        LogStore.info(
            "kuro",
            "\(game.label) 设备信息 devCode=\(devCode.isEmpty ? "空" : "\(devCode.count)位") distinct_id=\(distinct.isEmpty ? "空" : "\(distinct.count)位")"
        )
        let roles = try await roleList(
            game,
            token: token,
            devCode: devCode,
            distinct: distinct
        )
        let mine = roles.filter { item in
            let gid = text(item["gameId"])
            return gid.isEmpty || gid == game.gameId
        }
        let role = mine.first { ($0["isDefault"] as? Bool) == true } ?? mine.first
        LogStore.info(
            "kuro",
            "\(game.label) 角色 \(mine.count) 个，选中 roleId=\(LogStore.maskId(text(role?["roleId"]))) serverId=\(text(role?["serverId"]))"
        )

        let serverId = text(role?["serverId"])
        let roleId = text(role?["roleId"])
        let boundUserId = text(role?["userId"]).isEmpty ? userId : text(role?["userId"])
        guard !serverId.isEmpty, !roleId.isEmpty, !boundUserId.isEmpty else {
            return .noRole
        }

        let base = [
            "gameId": game.gameId,
            "serverId": serverId,
            "roleId": roleId,
            "userId": boundUserId,
        ]

        let before = try await send(
            "/encourage/signIn/initSignInV2",
            form: base,
            token: token,
            devCode: devCode,
            distinct: distinct
        )
        try checkCode(before)
        guard let info = before["data"] as? [String: Any] else {
            throw KuroError.message("库街区没有返回\(game.label)签到状态，稍后再试")
        }
        if (info["isSigIn"] as? Bool) == true {
            return .done(
                already: true,
                summary: "\(game.label) 今日已签到",
                goods: 0,
                label: Self.rewardLabel(info["todayList"] as? [[String: Any]] ?? [])
            )
        }
        guard info["isSigIn"] != nil else {
            throw KuroError.message("库街区没有返回\(game.label)签到状态，稍后再试")
        }

        var form = base
        form["reqMonth"] = month(of: info)

        let signed = try await send(
            "/encourage/signIn/v2",
            form: form,
            token: token,
            devCode: devCode,
            distinct: distinct
        )
        if code(of: signed) == codeAlready {
            return .done(already: true, summary: "\(game.label) 今日已签到", goods: 0, label: "")
        }
        try checkCode(signed)

        let data = signed["data"] as? [String: Any]
        let todayList = data?["todayList"] as? [[String: Any]] ?? []
        let goods = todayList.reduce(Int64(0)) { sum, item in
            sum + ((item["goodsNum"] as? NSNumber)?.int64Value ?? 0)
        }
        let goodsName = todayList.compactMap { item -> String? in
            let name = text(item["goodsName"])
            return name.isEmpty ? nil : name
        }.first ?? game.unit
        let rewardLabel = Self.rewardLabel(todayList)
        let codeText = code(of: signed)
        let msgText = text(signed["msg"])
        LogStore.info("kuro", "\(game.label) signIn/v2 code=\(codeText) msg=\(msgText) 奖励条数=\(todayList.count)")

        // 库街区有时返回 200 却不入账（设备信息不全、角色未绑定等情况）。签完立刻回查一次状态，
        // 没变成已签到就当失败，不能再给用户一个假的「签到成功」。
        let after = try await send(
            "/encourage/signIn/initSignInV2",
            form: base,
            token: token,
            devCode: devCode,
            distinct: distinct
        )
        try checkCode(after)
        let signedAfter = (after["data"] as? [String: Any])?["isSigIn"] as? Bool
        LogStore.info("kuro", "\(game.label) 签到后复核 isSigIn=\(String(describing: signedAfter))")
        guard signedAfter == true else {
            throw KuroError.message(
                "库街区返回“成功”但今天\(game.label)仍是未签到。多半是网页登录读到的设备信息不全，请在账号里重新用网页登录一次再试。"
            )
        }
        let summary = goods > 0 ? "\(game.label) \(goodsName) ×\(goods)" : "\(game.label) 签到成功"
        return .done(already: false, summary: summary, goods: goods, label: rewardLabel)
    }

    /// 一个游戏下的绑定情况：有没有绑角色、绑了谁。
    struct BindingReport {
        let game: Game
        let roles: [(name: String, server: String, roleId: String)]
        var bound: Bool { !roles.isEmpty }
        /// 卡片上显示的一行说明。
        var detail: String {
            guard let first = roles.first else {
                return "未绑定\(game.label)角色，签到会跳过"
            }
            let server = first.server.isEmpty ? "" : "·\(first.server)"
            let extra = roles.count > 1 ? " 等 \(roles.count) 个" : ""
            return "\(first.name.isEmpty ? game.label : first.name)\(server)\(extra)"
        }
    }

    /// 把 `data` 拆成角色数组（接口有时把数组再包一层 `data`）。
    private static func roleArray(_ json: [String: Any]) -> [[String: Any]] {
        if let list = json["data"] as? [[String: Any]] { return list }
        if let nested = (json["data"] as? [String: Any])?["data"] as? [[String: Any]] { return nested }
        return []
    }

    /// 取某个游戏已绑定的角色。
    ///
    /// 先打 `/gamer/role/list`（上游 `KuroClient` 用的就是它）。如果它返回空数组，
    /// 再打 `/user/role/findRoleList` —— 库街区 App「我的 → 绑定游戏角色」写入的那份数据
    /// 走的是这个接口，两边可能不一致（战双手动绑定后 `role/list` 仍可能为空）。
    /// 两个都空才算真的没绑定；两个接口的结果都写进运行日志，便于核对。
    private static func roleList(
        _ game: Game,
        token: String,
        devCode: String,
        distinct: String
    ) async throws -> [[String: Any]] {
        let primary = try await send(
            "/gamer/role/list",
            form: ["gameId": game.gameId],
            token: token,
            devCode: devCode,
            distinct: distinct
        )
        try checkCode(primary)
        let first = roleArray(primary)
        guard first.isEmpty else { return first }

        LogStore.info("kuro", "\(game.label) role_list 返回空，改查 findRoleList")
        let fallback: [String: Any]
        do {
            fallback = try await send(
                "/user/role/findRoleList",
                form: ["gameId": game.gameId],
                token: token,
                devCode: devCode,
                distinct: distinct
            )
            // 只有明确成功的业务码才允许把空数组当成「没绑定」。
            try checkCode(fallback)
        } catch KuroError.sessionExpired {
            throw KuroError.sessionExpired
        } catch {
            // 网络 / 解析 / 业务失败不能当成「没绑定」：留给调用方按 unknown 处理。
            LogStore.warn("kuro", "\(game.label) findRoleList 请求失败：\(error.localizedDescription)")
            throw error
        }
        let fallbackCode = code(of: fallback)
        let second = roleArray(fallback)
        LogStore.info(
            "kuro",
            "\(game.label) findRoleList code=\(fallbackCode) 角色 \(second.count) 个"
        )
        return second
    }

    /// 逐个游戏查角色绑定情况，给账号页的「角色绑定」卡片用。
    /// 和签到走同一套 `roleList`，所以这里显示「未绑定」，签到就一定会跳过。
    static func roleBindings(_ cookies: [String: String]) async throws -> [BindingReport] {
        let token = cookies["token"] ?? ""
        guard !token.isEmpty else { throw KuroError.sessionExpired }
        var reports: [BindingReport] = []
        for game in games {
            let list = try await roleList(
                game,
                token: token,
                devCode: cookies["devcode"] ?? "",
                distinct: cookies["distinct_id"] ?? ""
            )
            let mine = list.filter { item in
                let gid = text(item["gameId"])
                return gid.isEmpty || gid == game.gameId
            }
            let roles = mine.map { item in
                (name: text(item["roleName"]), server: text(item["serverName"]), roleId: text(item["roleId"]))
            }
            LogStore.info("kuro", "绑定检测 \(game.label) 角色 \(roles.count) 个")
            reports.append(BindingReport(game: game, roles: roles))
        }
        return reports
    }

    /// 只读探测登录态：角色列表接口会走统一的 220 / 230 过期码。
    static func probe(_ cookies: [String: String]) async -> AccountStatus {
        let token = cookies["token"] ?? ""
        guard !token.isEmpty else { return .expired }
        do {
            let json = try await send(
                "/gamer/role/list",
                form: ["gameId": games[0].gameId],
                token: token,
                devCode: cookies["devcode"] ?? "",
                distinct: cookies["distinct_id"] ?? ""
            )
            try checkCode(json)
            return .ok
        } catch KuroError.sessionExpired {
            return .expired
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    // MARK: - 请求

    private static func send(
        _ path: String,
        form: [String: String],
        token: String,
        devCode: String,
        distinct: String
    ) async throws -> [String: Any] {
        // 与上游 KuroClient.post() 的请求头逐项一致：Content-Type(charset)、token、source、UA、
        // devCode、distinct_id。上游这里不带 Referer，这里也不带。
        var headers = [
            "Content-Type": "application/x-www-form-urlencoded;charset=UTF-8",
            "token": token,
            "source": "h5",
            "User-Agent": ua,
        ]
        if !devCode.isEmpty { headers["devCode"] = devCode }
        if !distinct.isEmpty { headers["distinct_id"] = distinct }
        let response = try await PlatformHTTP.postForm("\(api)\(path)", form: form, headers: headers)
        return response.jsonObject
    }

    /// 统一错误码：登录失效、活动过期、风控各给出可读结果。
    private static func checkCode(_ json: [String: Any]) throws {
        let value = code(of: json)
        if codeLoginExpired.contains(value) { throw KuroError.sessionExpired }
        if value == 200 || value == 0 { return }
        let raw = text(json["msg"]).isEmpty ? text(json["message"]) : text(json["msg"])
        if value == codeActivityEnded {
            throw KuroError.message("本月签到活动已结束")
        }
        if ["验证码", "人机验证", "安全验证", "频繁", "风控"].contains(where: { raw.contains($0) }) {
            throw KuroError.message("库街区要求人工验证：\(raw)")
        }
        throw KuroError.message(raw.isEmpty ? "库街区返回 code \(value)" : raw)
    }

    /// 把 todayList 拼成可读的奖励串：一天可能给好几种材料，名字必须按接口返回的走。
    /// 例：「星声 ×32」「螺母 ×1500、构造体经验 ×5」。
    private static func rewardLabel(_ todayList: [[String: Any]]) -> String {
        let parts: [String] = todayList.compactMap { item in
            let name = text(item["goodsName"])
            let num = (item["goodsNum"] as? NSNumber)?.int64Value ?? 0
            guard !name.isEmpty else { return nil }
            return num > 0 ? "\(name) ×\(num)" : name
        }
        return parts.joined(separator: "、")
    }

    /// 月份取活动开始 / 服务器时间的月份（MM）；取不到用本机月份。
    private static func month(of info: [String: Any]) -> String {
        for key in ["eventStartTimes", "nowServerTimes"] {
            let raw = text(info[key])
            guard raw.count >= 7 else { continue }
            let start = raw.index(raw.startIndex, offsetBy: 5)
            let end = raw.index(start, offsetBy: 2)
            let month = String(raw[start..<end])
            if month.range(of: "^(0[1-9]|1[0-2])$", options: .regularExpression) != nil {
                return month
            }
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
        let value = calendar.component(.month, from: Date())
        return String(format: "%02d", value)
    }
}

// MARK: - 失败分类

extension KuroDriver {
    /// 异常 → 失败分类（纯逻辑，单测覆盖）。断网只能落到 `.network`，绝不判过期。
    static func failureKind(_ error: Error) -> FailureKind {
        if let e = error as? KuroError {
            switch e {
            case .sessionExpired: return .sessionExpired
            case .message(let text):
                if text.contains("验证") { return .captcha }
                if text.contains("频繁") || text.contains("限流") { return .rateLimited }
                if text.contains("风控") { return .riskBlocked }
                if text.contains("活动已结束") { return .notApplicable }
                return .unknown
            }
        }
        return FailureKind.from(error)
    }
}
