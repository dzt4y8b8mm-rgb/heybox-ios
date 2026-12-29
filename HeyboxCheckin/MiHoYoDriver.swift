import Foundation
import CryptoKit

/// 米游社协议层：扫码登录 + 社区打卡（酒馆）+ 四个游戏的每日签到。
///
/// 协议来自上游 `heybox-checkin`（Kotlin）的 `MihoyoClient`。
/// 登录分两种：
/// 1. 米游社 App 扫码：只发 stoken，够跑社区打卡；顺手用 stoken 换 ltoken，换到就能签游戏。
/// 2. 网页登录（`user.mihoyo.com`）：直接拿 ltoken / cookie_token，游戏签到必需。
struct MiHoYoDriver: PlatformDriver {

    static let platform: PlatformKind = .mihoyo

    // MARK: 常量

    private static let passport = "https://passport-api.mihoyo.com"
    private static let api = "https://api-takumi.mihoyo.com"
    private static let bbsAPI = "https://bbs-api.miyoushe.com"
    private static let bbsSignPath = "/apihub/app/api/signIn"

    private static let qrAppId = "bll8iq97cem8"
    private static let appVersion = "2.70.1"
    private static let roleSalt = "xV8v4Qu54lUKrEYFZkJhB8cuOh9Asafs"
    private static let bbsSalt = "t0qEgfub6cvueAPgR5m9aQWWVciEer7v"
    private static let bbsAppVersion = "2.106.2"
    private static let qrUA = "HYPContainer/1.3.3.182"
    private static let hyperionUA = "Hyperion/275 CFNetwork/1402.0.8 Darwin/22.2.0"
    private static let webUA =
        "Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 "
        + "(KHTML, like Gecko) Version/4.0 Chrome/120.0.6099.230 Mobile Safari/537.36 "
        + "miHoYoBBS/2.36.1"

    private static let authExpired: Set<Int> = [-100, 10001]
    private static let alreadySigned = -5003
    private static let bbsAlready = 1008
    private static let bbsCaptcha = 1034
    private static let qrExpiredCodes: Set<Int> = [-106, -3501, -3505]

    // MARK: 设备号

    /// 扫码与签到必须用同一个设备 id，换一个容易被风控。存在 UserDefaults：它不是凭据。
    static var deviceId: String {
        let key = "mihoyo-device-id"
        if let saved = UserDefaults.standard.string(forKey: key), !saved.isEmpty { return saved }
        let fresh = UUID().uuidString.lowercased()
        UserDefaults.standard.set(fresh, forKey: key)
        return fresh
    }

    // MARK: 游戏

    enum Game: String, CaseIterable {
        case genshin
        case hkrpg
        case zzz
        case bh3
        /// 星布谷地（Petit Planet，2026-12 公测）：参数与绝区零同形，域名跟原神一样在 takumi。
        case hyg

        var label: String {
            switch self {
            case .genshin: return "原神"
            case .hkrpg: return "崩铁"
            case .zzz: return "绝区零"
            case .bh3: return "崩坏3"
            case .hyg: return "星布谷地"
            }
        }

        var biz: String {
            switch self {
            case .genshin: return "hk4e_cn"
            case .hkrpg: return "hkrpg_cn"
            case .zzz: return "nap_cn"
            case .bh3: return "bh3_cn"
            case .hyg: return "hyg_cn"
            }
        }

        var signGame: String {
            switch self {
            case .genshin: return "hk4e"
            case .hkrpg: return "hkrpg"
            case .zzz: return "zzz"
            case .bh3: return "bh3"
            case .hyg: return "hyg"
            }
        }

        var host: String {
            self == .zzz ? "https://act-nap-api.mihoyo.com" : "https://api-takumi.mihoyo.com"
        }

        var path: String {
            switch self {
            case .genshin: return "hk4e"
            case .hkrpg: return "hkrpg"
            case .zzz: return "zzz"
            case .bh3: return "bh3"
            case .hyg: return "hyg"
            }
        }

        var actId: String {
            switch self {
            case .genshin: return "e202311201442471"
            case .hkrpg: return "e202304121516551"
            case .zzz: return "e202406242138391"
            case .bh3: return "e202306201626331"
            case .hyg: return "e202611241658231"
            }
        }

        /// 老接口参数在 query、body 是空对象；新接口（绝区零、星布谷地）改成 JSON body，URL 不带 query。
        /// 两种形态的 DS 签名取的字段不一样（`b=` 与 `q=`），不能混用。
        var signInBody: Bool { self == .zzz || self == .hyg }
    }

    struct Role {
        var game: Game
        var uid: String
        var region: String
        var nickname: String
    }

    enum MiHoYoError: LocalizedError {
        case sessionExpired
        case message(String)

        var errorDescription: String? {
            switch self {
            case .sessionExpired: return "登录已过期，请重新登录"
            case .message(let text): return text
            }
        }
    }

    // MARK: - 扫码登录

    func generateQR() async throws -> (url: String, key: String) {
        let response = try await Self.qrPost(
            "/account/ma-cn-passport/app/createQRLogin",
            body: "{}"
        )
        guard let data = response.json?["data"] as? [String: Any] else {
            throw MiHoYoError.message("二维码接口返回不完整")
        }
        let url = data["url"] as? String ?? ""
        let ticket = data["ticket"] as? String ?? ""
        guard !url.isEmpty, !ticket.isEmpty else {
            throw MiHoYoError.message("二维码接口返回不完整")
        }
        return (url, ticket)
    }

    func pollQR(key: String) async throws -> QrPoll {
        let response: PlatformHTTP.Response
        do {
            response = try await Self.qrPost(
                "/account/ma-cn-passport/app/queryQRLoginStatus",
                body: "{\"ticket\":\"\(key)\"}"
            )
        } catch {
            return .failed(error.localizedDescription)
        }
        let retcode = response.int("retcode")
        if Self.qrExpiredCodes.contains(retcode) { return .expired }
        guard retcode == 0, let data = response.json?["data"] as? [String: Any] else {
            let message = response.string("message")
            return .failed(message.isEmpty ? "扫码失败（\(retcode)）" : message)
        }

        var status = data["status"] as? String ?? ""
        if status.isEmpty { status = data["stat"] as? String ?? "" }
        switch status {
        case "Init", "Created":
            return .waiting
        case "Scanned":
            return .scanned
        case "Confirmed":
            var stoken = ""
            var ltoken = ""
            var cookieToken = ""
            if let tokens = data["tokens"] as? [[String: Any]] {
                for item in tokens {
                    let token = item["token"] as? String ?? ""
                    if token.isEmpty { continue }
                    switch (item["token_type"] as? NSNumber)?.intValue ?? 0 {
                    case 1: stoken = token
                    case 2: ltoken = token
                    case 4: cookieToken = token
                    default: break
                    }
                }
            }
            let user = data["user_info"] as? [String: Any] ?? [:]
            let mid = Self.text(user["mid"])
            let aid = Self.text(user["aid"])
            guard !stoken.isEmpty, !mid.isEmpty, !aid.isEmpty else {
                return .failed("扫码已确认，但没拿到完整凭据")
            }
            let nickname = (user["nickname"] as? String).flatMap { $0.isEmpty ? nil : $0 }

            var cookies: [String: String]?
            if !ltoken.isEmpty {
                cookies = Self.buildCookies(
                    stoken: stoken, ltoken: ltoken, cookieToken: cookieToken, mid: mid, aid: aid
                )
            } else {
                // 米游社 App 扫码常常只给 stoken，这里再要一次 ltoken。
                cookies = await Self.enrich(stoken: stoken, mid: mid, aid: aid)
            }
            guard let cookies, !cookies.isEmpty else {
                // 换不到 ltoken 不算登录失败：社区打卡靠 stoken 就够，游戏签到再走网页登录。
                let onlyStoken = Self.buildCookies(
                    stoken: stoken, ltoken: "", cookieToken: cookieToken, mid: mid, aid: aid
                )
                LogStore.warn("mihoyo", "扫码只拿到 stoken，游戏签到需要网页登录补 ltoken")
                return .success(cookies: onlyStoken, accountId: aid, displayName: nickname)
            }
            LogStore.info("mihoyo", "扫码登录成功 aid=\(LogStore.maskId(aid)) 有 ltoken=\(cookies["ltoken"] != nil)")
            return .success(cookies: cookies, accountId: aid, displayName: nickname)
        default:
            return .failed("米游社返回了未知的扫码状态")
        }
    }

    /// 用 stoken 换 cookie_token / ltoken。换不到返回 nil。
    static func enrich(stoken: String, mid: String, aid: String) async -> [String: String]? {
        let headers: [String: String] = [
            "User-Agent": hyperionUA,
            "Accept": "application/json",
            "x-rpc-client_type": "1",
            "x-rpc-device_id": deviceId,
            "x-rpc-game_biz": "bbs_cn",
            "x-rpc-app_version": "2.63.1"
        ]
        let cookies = ["mid": mid, "stoken": stoken, "stuid": aid]

        let cookieToken = await value(
            url: "\(passport)/account/auth/api/getCookieAccountInfoBySToken",
            cookies: cookies, headers: headers, field: "cookie_token"
        )
        let ltoken = await value(
            url: "\(passport)/account/auth/api/getLTokenBySToken",
            cookies: cookies, headers: headers, field: "ltoken"
        )
        guard let ltoken, !ltoken.isEmpty else { return nil }
        return buildCookies(
            stoken: stoken, ltoken: ltoken, cookieToken: cookieToken ?? "", mid: mid, aid: aid
        )
    }

    private static func value(
        url: String, cookies: [String: String], headers: [String: String], field: String
    ) async -> String? {
        guard let response = try? await PlatformHTTP.get(url, cookies: cookies, headers: headers),
              response.int("retcode") == 0,
              let data = response.json?["data"] as? [String: Any],
              let text = data[field] as? String,
              !text.isEmpty else { return nil }
        return text
    }

    static func buildCookies(
        stoken: String, ltoken: String, cookieToken: String, mid: String, aid: String
    ) -> [String: String] {
        var out: [String: String] = [
            "stoken": stoken,
            "stoken_v2": stoken,
            "mid": mid,
            "stuid": aid,
            "account_id": aid,
            "account_id_v2": aid
        ]
        if !ltoken.isEmpty {
            out["ltoken"] = ltoken
            out["ltoken_v2"] = ltoken
            out["ltuid"] = aid
            out["ltmid_v2"] = mid
        }
        if !cookieToken.isEmpty {
            out["cookie_token"] = cookieToken
            out["cookie_token_v2"] = cookieToken
        }
        return out
    }

    private static func qrPost(_ path: String, body: String) async throws -> PlatformHTTP.Response {
        try await PlatformHTTP.postJSON(
            "\(passport)\(path)",
            body: body,
            headers: [
                "Accept": "application/json, text/plain, */*",
                "User-Agent": qrUA,
                "x-rpc-app_id": qrAppId,
                "x-rpc-client_type": "3",
                "x-rpc-device_id": deviceId
            ]
        )
    }

    // MARK: - 角色绑定检测

    /// 一个游戏下的绑定情况：绑了哪些号。
    struct BindingReport {
        let game: Game
        let roles: [Role]
        /// 这次没查到（缺 ltoken / 登录态过期 / 接口失败）。不能当成「没绑角色」。
        var failed: Bool = false
        var bound: Bool { !roles.isEmpty }
        var detail: String {
            if failed { return "这次没查到：缺 ltoken 或登录已过期" }
            guard let first = roles.first else { return "未绑定\(game.label)角色，签到会跳过" }
            let server = first.region.isEmpty ? "" : "·\(first.region)"
            let extra = roles.count > 1 ? " 等 \(roles.count) 个" : ""
            let name = first.nickname.isEmpty ? first.uid : first.nickname
            return "\(name)\(server)\(extra)"
        }
    }

    /// 逐个游戏查绑定角色，给账号页「角色绑定」卡片用。
    /// 和游戏签到走同一个 `fetchRoles`：这里显示未绑定，签到时就会跳过。
    static func roleBindings(_ cookies: [String: String]) async -> (reports: [BindingReport], needsStoken: Bool) {
        var reports: [BindingReport] = []
        var needsStoken = false
        for game in Game.allCases {
            do {
                let roles = try await fetchRoles(game, cookies: cookies)
                LogStore.info("mihoyo", "绑定检测 \(game.label) 角色 \(roles.count) 个")
                reports.append(BindingReport(game: game, roles: roles))
            } catch {
                // 没有 ltoken / 登录态过期：这不能算「没绑定」，单独提示去补 stoken。
                needsStoken = true
                LogStore.warn("mihoyo", "绑定检测 \(game.label) 失败：\(error.localizedDescription)")
                reports.append(BindingReport(game: game, roles: [], failed: true))
            }
        }
        return (reports, needsStoken)
    }

    // MARK: - 在线检测

    /// 账号页的「检测登录」：打一次绑定角色接口，看它认不认这套凭据。
    /// 还没 ltoken 的账号只能查社区凭据，那种情况按「可用但游戏签不了」处理。
    static func probe(_ cookies: [String: String]) async -> AccountStatus {
        let normalized = normalize(cookies)
        let hasLToken = !(normalized["ltoken"] ?? normalized["ltoken_v2"] ?? "").isEmpty
        if !hasLToken {
            let outcome = await communitySignIn(normalized)
            switch outcome {
            case .needCredentials, .sessionExpired:
                return .expired
            case .failed(let message), .needManual(let message):
                // 只有服务端明确判失效才算过期（上面那个分支）。
                // 其它失败（含断网、人机验证、接口异常）都不动登录态。
                return .failed(message)
            case .success:
                // 凭据有效，只是没 ltoken（游戏签到签不了），登录态本身算正常。
                return .ok
            }
        }
        let query = "game_biz=hk4e_cn"
        guard let response = try? await PlatformHTTP.get(
            "\(api)/binding/api/getUserGameRolesByCookie?\(query)",
            cookies: normalized,
            headers: gameHeaders(.genshin, body: "", query: query)
        ) else {
            return .failed("网络异常")
        }
        if authExpired.contains(response.int("retcode")) { return .expired }
        if response.int("retcode") == 0 { return .ok }
        let message = response.string("message")
        return .failed(message.isEmpty ? "米游社返回 \(response.int("retcode"))" : message)
    }

    // MARK: - 日常

    func runDaily(
        _ account: PlatformAccount,
        options: Set<String>,
        onStep: (@Sendable (String, TaskStatus) -> Void)?
    ) async -> PlatformRunResult {
        let cookies = Self.normalize(account.cookies)
        var tasks: [String: PlatformTaskState] = [:]
        var notes: [String] = []
        var anySuccess = false
        var roles = 0
        var done = 0
        var rewards: [String: Int64] = [:]

        let games = Game.allCases.filter { options.contains($0.rawValue) }
        let hasLToken = !(cookies["ltoken"] ?? cookies["ltoken_v2"] ?? "").isEmpty

        if !games.isEmpty, !hasLToken {
            for game in games {
                tasks[game.rawValue] = .skip
                onStep?(game.rawValue, .skipped)
            }
            notes.append("游戏签到要 ltoken，用网页登录补一次")
        } else {
            for game in games {
                onStep?(game.rawValue, .running)
                do {
                    let bound = try await Self.fetchRoles(game, cookies: cookies)
                    if bound.isEmpty {
                        tasks[game.rawValue] = .skip
                        onStep?(game.rawValue, .skipped)
                        notes.append("\(game.label) 没有绑定角色")
                        continue
                    }
                    roles += bound.count
                    var ok = 0
                    for role in bound {
                        if await Self.signRole(role, cookies: cookies) { ok += 1 }
                        // 角色之间隔一下，别把接口打成高频
                        try? await Task.sleep(nanoseconds: 800_000_000)
                    }
                    done += ok
                    if ok > 0 {
                        anySuccess = true
                        tasks[game.rawValue] = ok == bound.count ? .finish : .executed
                        onStep?(game.rawValue, ok == bound.count ? .done : .failed)
                        notes.append("\(game.label) \(ok)/\(bound.count)")
                    } else {
                        tasks[game.rawValue] = .executed
                        onStep?(game.rawValue, .failed)
                        notes.append("\(game.label) 签到失败")
                    }
                } catch MiHoYoError.sessionExpired {
                    onStep?(game.rawValue, .failed)
                    return .failure("登录已过期，请重新登录", kind: .sessionExpired)
                } catch {
                    tasks[game.rawValue] = .executed
                    onStep?(game.rawValue, .failed)
                    notes.append("\(game.label) 失败：\(error.localizedDescription)")
                }
            }
        }

        if options.contains("bbs") {
            if !RunOrigin.isManual,
               let pause = TaskPauseStore.entry(account: account.id, slot: "bbs") {
                // 人机验证暂停中：自动执行跳过，手动点「执行」仍可试一次。
                tasks["bbs"] = .paused
                onStep?("bbs", .failed)
                notes.append("原神酒馆打卡暂停中（\(pause.reason)），\(TaskPauseStore.remainingText(untilMs: pause.until))")
            } else {
                onStep?("bbs", .running)
                switch await Self.communitySignIn(cookies) {
                case .success(let already, let points):
                    anySuccess = true
                    tasks["bbs"] = .finish
                    onStep?("bbs", .done)
                    TaskPauseStore.clear(account: account.id, slot: "bbs")
                    // 这一项跑通了，之前记的「要补 stoken」就该撤掉，不要再提示。
                    MiHoYoStokenNeed.clear(account.id)
                    if points > 0 { rewards["coin"] = points }
                    if already {
                        notes.append("原神酒馆打卡 今日已打卡")
                    } else if points > 0 {
                        notes.append("原神酒馆打卡 成功（米游币 +\(points)）")
                    } else {
                        notes.append("原神酒馆打卡 成功")
                    }
                case .needCredentials:
                    tasks["bbs"] = .waiting
                    onStep?("bbs", .failed)
                    notes.append("原神酒馆打卡 需要扫码补 stoken")
                    // 记下来，首页才能马上把「去扫码」的入口亮出来。
                    MiHoYoStokenNeed.mark(account.id)
                case .sessionExpired:
                    tasks["bbs"] = .waiting
                    onStep?("bbs", .failed)
                    notes.append("原神酒馆打卡 凭据已失效，请重新登录")
                case .needManual(let message):
                    tasks["bbs"] = .paused
                    onStep?("bbs", .failed)
                    notes.append("原神酒馆打卡 失败：\(message)")
                    // 人机验证按槽暂停到当天结束：自动跳过、开关置灰、不进分母，手动执行仍可试一次。
                    TaskPauseStore.pauseUntilEndOfDay(
                        account: account.id, slot: "bbs", reason: "需要人机验证",
                        guidance: "\(message)；手动点「执行」仍可试一次"
                    )
                case .failed(let message):
                    tasks["bbs"] = .executed
                    onStep?("bbs", .failed)
                    notes.append("原神酒馆打卡 失败：\(message)")
                }
            }
        }

        // 全 skip（没绑角色 / 缺 ltoken）/ 全暂停都不是失败：保留 tasks 让分母把它们剔掉，别把整次记成失败。
        let allUnavailable = !tasks.isEmpty && tasks.values.allSatisfy { $0 == .skip || $0 == .paused }
        if !anySuccess && !allUnavailable {
            let message = notes.isEmpty ? "签到失败" : notes.joined(separator: "；")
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

        var summary = notes.joined(separator: " · ")
        if summary.count > 200 { summary = String(summary.prefix(200)) }
        if !games.isEmpty {
            rewards["signed"] = Int64(done)
            rewards["roles"] = Int64(roles)
        }
        return PlatformRunResult(
            success: true,
            summary: summary,
            tasks: tasks,
            rewards: rewards,
            refreshedCookies: cookies == account.cookies ? nil : cookies
        )
    }

    /// 网页登录给的 v2 字段补齐成签到接口认的老字段。
    /// 今天这个号被判过「要补 stoken」就记一笔，下次打开 App 才知道该提示。
    static func normalize(_ cookies: [String: String]) -> [String: String] {
        var out = cookies.filter { !$0.value.isEmpty }
        let ltoken = cookies["ltoken"] ?? cookies["ltoken_v2"]
        if let ltoken, !ltoken.isEmpty {
            out["ltoken"] = ltoken
            out["ltoken_v2"] = ltoken
        }
        let stoken = cookies["stoken"] ?? cookies["stoken_v2"]
        if let stoken, !stoken.isEmpty {
            out["stoken"] = stoken
            out["stoken_v2"] = stoken
        }
        let uid = ["ltuid", "ltuid_v2", "account_id", "account_id_v2", "stuid"]
            .compactMap { cookies[$0] }
            .first { !$0.isEmpty }
        if let uid {
            out["ltuid"] = uid
            out["ltuid_v2"] = uid
            if (out["account_id"] ?? "").isEmpty { out["account_id"] = uid }
            if (out["account_id_v2"] ?? "").isEmpty { out["account_id_v2"] = uid }
            if (out["stuid"] ?? "").isEmpty { out["stuid"] = uid }
        }
        let mid = ["mid", "ltmid_v2", "account_mid_v2"].compactMap { cookies[$0] }.first { !$0.isEmpty }
        if let mid {
            out["mid"] = mid
            out["ltmid_v2"] = mid
        }
        return out
    }

    /// 老账号补一次登录：新凭据逐项覆盖旧的，再补齐别名。
    static func merge(_ old: [String: String], with new: [String: String]) -> [String: String] {
        var out = normalize(old)
        for (key, value) in new where !value.isEmpty {
            out[key] = value
        }
        return normalize(out)
    }

    // MARK: 社区打卡

    enum BbsOutcome {
        case success(already: Bool, points: Int64)
        case needCredentials
        /// 服务端明确判凭据失效（retcode -100 / 10001）。
        ///
        /// 以前这里返回 `.failed("社区凭据失效，请重新扫码")`，探测那边靠
        /// `message.contains("失效")` 反推过期——网络错误的描述里也可能带「失效」两字，
        /// 所以断网会被判成登录过期。现在给一个独立情形，不再靠文案猜。
        case sessionExpired
        /// 人机验证：必须用户去官方 App 手动处理一次。按槽暂停到当天结束，详情页出暂停卡片。
        case needManual(String)
        case failed(String)
    }

    static func communitySignIn(_ cookies: [String: String]) async -> BbsOutcome {
        let stoken = cookies["stoken"] ?? cookies["stoken_v2"] ?? ""
        guard !stoken.isEmpty else { return .needCredentials }
        let stuid = ["stuid", "account_id", "account_id_v2", "ltuid", "ltuid_v2"]
            .compactMap { cookies[$0] }
            .first { !$0.isEmpty }
        guard let stuid else { return .needCredentials }
        let mid = ["mid", "ltmid_v2", "account_mid_v2"].compactMap { cookies[$0] }.first { !$0.isEmpty }
        if stoken.hasPrefix("v2_") && (mid ?? "").isEmpty { return .needCredentials }

        let body = "{\"gids\":\"2\"}"
        var cookieHeader = "stuid=\(stuid); stoken=\(stoken)"
        if let mid, !mid.isEmpty { cookieHeader += "; mid=\(mid)" }

        let response: PlatformHTTP.Response
        do {
            response = try await PlatformHTTP.postJSON(
                "\(bbsAPI)\(bbsSignPath)",
                body: body,
                cookies: [:],
                headers: bbsHeaders(cookie: cookieHeader, body: body)
            )
        } catch {
            return .failed(error.localizedDescription)
        }

        switch response.int("retcode") {
        case 0:
            let points = ((response.json?["data"] as? [String: Any])?["points"] as? NSNumber)?.int64Value ?? 0
            return .success(already: false, points: points)
        case alreadySigned, bbsAlready:
            return .success(already: true, points: 0)
        case bbsCaptcha:
            return .needManual("需要人机验证，去米游社 App 手动打卡一次")
        case -100, 10001:
            return .sessionExpired
        default:
            let message = response.string("message")
            return .failed(message.isEmpty ? "原神酒馆打卡失败（\(response.int("retcode"))）" : message)
        }
    }

    private static func bbsHeaders(cookie: String, body: String) -> [String: String] {
        [
            "Cookie": cookie,
            "DS": ds(salt: bbsSalt, body: body, query: ""),
            "User-Agent": "okhttp/4.9.3",
            "Content-Type": "application/json; charset=UTF-8",
            "Referer": "https://app.mihoyo.com",
            "Origin": "https://app.mihoyo.com",
            "x-rpc-app_version": bbsAppVersion,
            "x-rpc-client_type": "2",
            "x-rpc-device_id": deviceId,
            "x-rpc-verify_key": qrAppId,
            "x-rpc-device_model": "Mi 6",
            "x-rpc-device_name": "Xiaomi MI 6",
            "x-rpc-channel": "miyousheluodi",
            "x-rpc-sys_version": "12",
            "x-rpc-csm_source": "home",
            "x-rpc-h265_supported": "1"
        ]
    }

    // MARK: 游戏签到

    static func fetchRoles(_ game: Game, cookies: [String: String]) async throws -> [Role] {
        let query = "game_biz=\(game.biz)"
        let response = try await PlatformHTTP.get(
            "\(api)/binding/api/getUserGameRolesByCookie?\(query)",
            cookies: cookies,
            headers: gameHeaders(game, body: "", query: query)
        )
        try checkAuth(response)
        guard response.int("retcode") == 0 else {
            throw MiHoYoError.message(response.string("message").isEmpty ? "读取角色失败" : response.string("message"))
        }
        let list = (response.json?["data"] as? [String: Any])?["list"] as? [[String: Any]] ?? []
        return list.compactMap { item in
            guard (item["game_biz"] as? String) == game.biz else { return nil }
            guard let uid = item["game_uid"] as? String, !uid.isEmpty,
                  let region = item["region"] as? String, !region.isEmpty else { return nil }
            return Role(game: game, uid: uid, region: region, nickname: item["nickname"] as? String ?? "")
        }
    }

    /// 签一个角色：先看 info 的 is_sign，没签再提交。返回是否已签上。
    static func signRole(_ role: Role, cookies: [String: String]) async -> Bool {
        let game = role.game
        let query = "act_id=\(game.actId)&lang=zh-cn&region=\(role.region)&uid=\(role.uid)"
        guard let info = try? await PlatformHTTP.get(
            "\(game.host)/event/luna/\(game.path)/info?\(query)",
            cookies: cookies,
            headers: gameHeaders(game, body: "", query: query)
        ) else { return false }
        if info.int("retcode") == alreadySigned { return true }
        guard info.int("retcode") == 0 else { return false }
        if ((info.json?["data"] as? [String: Any])?["is_sign"] as? NSNumber)?.boolValue == true {
            return true
        }

        let useBody = game.signInBody
        let body = useBody
            ? "{\"act_id\":\"\(game.actId)\",\"region\":\"\(role.region)\",\"uid\":\"\(role.uid)\"}"
            : "{}"
        let url = useBody
            ? "\(game.host)/event/luna/\(game.path)/sign"
            : "\(game.host)/event/luna/\(game.path)/sign?\(query)"
        guard let signed = try? await PlatformHTTP.postJSON(
            url,
            body: body,
            cookies: cookies,
            headers: gameHeaders(game, body: body, query: useBody ? "" : query)
        ) else { return false }
        let code = signed.int("retcode")
        if code == 0 || code == alreadySigned { return true }
        LogStore.warn("mihoyo", "\(game.label) \(role.nickname) 签到返回 \(code) \(signed.string("message"))")
        return false
    }

    private static func checkAuth(_ response: PlatformHTTP.Response) throws {
        if authExpired.contains(response.int("retcode")) {
            throw MiHoYoError.sessionExpired
        }
    }

    private static func gameHeaders(_ game: Game, body: String, query: String) -> [String: String] {
        [
            "User-Agent": webUA,
            "Accept": "application/json",
            "x-rpc-app_version": appVersion,
            "x-rpc-client_type": "5",
            "x-rpc-sys_version": "12",
            "x-rpc-platform": "android",
            "x-rpc-channel": "miyousheluodi",
            "x-rpc-signgame": game.signGame,
            "x-rpc-device_id": deviceId,
            "x-rpc-device_name": "Android",
            "x-rpc-device_model": "Android",
            "Origin": "https://app.mihoyo.com",
            "Referer": "https://app.mihoyo.com/",
            "X-Requested-With": "com.mihoyo.hyperion",
            "DS": ds(salt: roleSalt, body: body, query: query)
        ]
    }

    // MARK: DS 签名

    /// `md5(salt=..&t=..&r=..&b=body&q=排序后的 query)`，返回 `t,r,digest`。
    static func ds(salt: String, body: String, query: String) -> String {
        let t = Int(Date().timeIntervalSince1970)
        let r = Int.random(in: 100_000...200_000)
        let q = query
            .split(separator: "&")
            .filter { !$0.isEmpty }
            .map(String.init)
            .sorted()
            .joined(separator: "&")
        let raw = "salt=\(salt)&t=\(t)&r=\(r)&b=\(body)&q=\(q)"
        let digest = Insecure.MD5.hash(data: Data(raw.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
        return "\(t),\(r),\(digest)"
    }

    private static func text(_ any: Any?) -> String {
        switch any {
        case let value as String: return value
        case let value as NSNumber: return value.stringValue
        default: return ""
        }
    }
}


/// 「这个米游社号需要扫码补 stoken」这件事只在失败那一刻知道，
/// 所以按账号存一个当天标记，首页据此直接把扫码入口亮出来。
enum MiHoYoStokenNeed {

    private static func key(_ accountId: String) -> String { "mihoyo-need-stoken-\(accountId)" }

    static func mark(_ accountId: String) {
        UserDefaults.standard.set(Date(), forKey: key(accountId))
    }

    static func clear(_ accountId: String) {
        UserDefaults.standard.removeObject(forKey: key(accountId))
    }

    /// 压根没有 stoken，或者今天被判过需要补，都算要提示。
    static func needs(_ account: PlatformAccount) -> Bool {
        guard account.platform == .mihoyo else { return false }
        let cookies = MiHoYoDriver.normalize(account.cookies)
        let stoken = cookies["stoken"] ?? cookies["stoken_v2"] ?? ""
        let ltoken = cookies["ltoken"] ?? cookies["ltoken_v2"] ?? ""
        // 连 stoken 和 ltoken 都没有：肯定要补一次。
        if stoken.isEmpty && ltoken.isEmpty { return true }
        // 否则只看有没有被判定失败过。这个标记不按天过期：stoken 不会自己好，
        // 没补上就一直提示，补上（或签到跑通）才清掉。网页登录只给 ltoken 的号本来就有 ltoken，不会被催。
        return UserDefaults.standard.object(forKey: key(account.id)) != nil
    }

    /// 扫码页已经把账号写进存储了：同号就合并凭据并保留备注，异号就撤掉刚加的那条。
    @discardableResult
    static func mergeScanned(into before: PlatformAccount) -> (ok: Bool, message: String) {
        let scoped = PlatformAccountStore.all().filter { $0.platform == .mihoyo }
        if let fresh = scoped.first(where: { $0.id == before.id }) {
            var merged = before
            merged.cookies = MiHoYoDriver.merge(before.cookies, with: fresh.cookies)
            guard PlatformAccountStore.upsert(merged) != nil,
                  PlatformAccountStore.setCookies(merged.id, merged.cookies) else {
                LogStore.error("mihoyo", "补 stoken 写回钥匙串失败")
                return (false, "钥匙串写入失败，stoken 没保存上。原来的登录信息没被动过，可以再试一次。")
            }
            clear(before.id)
            let cookies = MiHoYoDriver.normalize(merged.cookies)
            let hasLToken = !(cookies["ltoken"] ?? cookies["ltoken_v2"] ?? "").isEmpty
            let message = hasLToken
                ? "已补上 stoken 和 ltoken，原神酒馆打卡和游戏签到都能跑了"
                : "已补上 stoken；没换到 ltoken，游戏签到还得网页登录一次"
            LogStore.info("mihoyo", "补登录成功 \(LogStore.maskId(before.accountId)) 有 ltoken=\(hasLToken)")
            return (true, message)
        }

        let strays = scoped.filter { $0.id != before.id && $0.addedAt > Date().addingTimeInterval(-120) }
        for stray in strays {
            PlatformAccountStore.remove(stray.id)
            PlatformTaskPrefs.remove(stray.id)
            ManualActionStore.clearAll(account: stray.id)
            TaskPauseStore.clearAll(account: stray.id)
        }
        LogStore.warn("mihoyo", "补登录扫到别的账号，撤掉 \(strays.count) 条临时记录")
        return (false, "扫的是另一个米游社账号，和这个号不一样，这次没改动。要新增账号请回账号页点「+」。")
    }
}

// MARK: - 失败分类

extension MiHoYoDriver {
    /// 异常 → 失败分类（纯逻辑，单测覆盖）。断网只能落到 `.network`，绝不判过期。
    static func failureKind(_ error: Error) -> FailureKind {
        if let e = error as? MiHoYoError {
            switch e {
            case .sessionExpired: return .sessionExpired
            case .message: return .unknown
            }
        }
        return FailureKind.from(error)
    }
}
