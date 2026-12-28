import Foundation

/// vivo 社区（`bbs.vivo.com.cn`）每日签到。
///
/// 移植自上游 `huututu939/heybox-checkin` 的 `core/platform/vivo/VivoClient.kt`：
/// 网页登录拿社区 Cookie（`refresh_token` 是真正的会话凭据），登录态与账号走
/// `api/community/auth/auth`，签到走 `api/community/signIn/querySignInfo`——
/// 无签名、无设备指纹、无验证码，只做每日签到，不碰抽奖、不发帖。
struct VivoDriver: PlatformDriver {

    static let platform: PlatformKind = .vivo

    // MARK: - 常量

    static let api = "https://bbs.vivo.com.cn"
    static let web = "https://bbs.vivo.com.cn/newbbs/"
    static let authURL = "https://bbs.vivo.com.cn/api/community/auth/auth"
    static let signURL = "https://bbs.vivo.com.cn/api/community/signIn/querySignInfo"

    /// 服务端明确表示没登录 / 登录失效的 code。
    static let sessionCodes: Set<Int> = [40000, 40004]
    /// 社区前端也把 0 / 200 / 16001 当成功。
    static let okCodes: Set<Int> = [0, 200, 16001]

    static let alreadyWords = ["已签到", "今日已签到", "今日已签", "已经签到", "请勿重复"]

    /// 只认明确的登录失效文案；不能只匹配「登录」两个字，风控提示也可能带它。
    static let sessionWords = ["未登录", "登录已过期", "登录失效", "登录已失效", "请先登录", "请登录", "重新登录"]

    /// HttpOnly 的 `refresh_token` 是真正的会话凭据；登录后才下发的 `BBS-CSRF-TOKEN` 也算。
    /// 可见的 `sessionId` / `cookieId` 单独用仍是「未登录」。
    static let keyRefresh = "refresh_token"
    static let keyCsrf = "BBS-CSRF-TOKEN"

    enum VivoError: LocalizedError {
        case expired
        case message(String)

        var errorDescription: String? {
            switch self {
            case .expired: return "登录已过期，请重新登录"
            case .message(let text): return text
            }
        }
    }

    /// 登录态解析结果：区分「凭据无效」与「暂时查不到」，断网不能算掉登录。
    enum ProfileResult {
        case ok(Profile)
        case expired
        case unavailable(String)
    }

    struct Profile {
        let uid: String
        let name: String?
        let cookies: [String: String]
    }

    // MARK: - 请求

    static func headers() -> [String: String] {
        [
            "accept": "application/json, text/plain, */*",
            "origin": api,
            "referer": web,
        ]
    }

    static func hasCredential(_ cookies: [String: String]) -> Bool {
        let refresh = cookies[keyRefresh] ?? ""
        let csrf = cookies[keyCsrf] ?? ""
        return !refresh.isEmpty || !csrf.isEmpty
    }

    static func merged(_ current: [String: String], _ fresh: [String: String]) -> [String: String] {
        guard !fresh.isEmpty else { return current }
        var out = current
        for (key, value) in fresh { out[key] = value }
        return out
    }

    /// 读账号信息：`data.user.openId`（没有就退到 `uid`），昵称 `bbsName`。
    static func profileResult(_ cookies: [String: String]) async -> ProfileResult {
        guard !cookies.isEmpty, hasCredential(cookies) else { return .expired }
        let base = cookies.filter { !$0.value.isEmpty }
        let response: PlatformHTTP.Response
        do {
            response = try await PlatformHTTP.postJSON(authURL, body: "{}", cookies: base, headers: headers())
        } catch {
            return .unavailable(error.localizedDescription)
        }
        if response.status == 401 || response.status == 403 { return .expired }
        if response.status == 429 { return .unavailable("请求太频繁") }
        if response.status >= 500 { return .unavailable("vivo社区服务异常（HTTP \(response.status)）") }
        guard let json = response.json else {
            return .unavailable("vivo社区返回了无法解析的内容")
        }
        let code = Int(JsonText.int(json, "code") ?? -1)
        let message = (JsonText.string(json, "msg") ?? "").trimmingCharacters(in: .whitespaces)
        if sessionCodes.contains(code) || isSessionMessage(message) { return .expired }
        if !okCodes.contains(code) {
            return .unavailable(message.isEmpty ? "读取账号失败（code \(code)）" : message)
        }
        guard let user = (json["data"] as? [String: Any])?["user"] as? [String: Any] else {
            return .expired
        }
        let uid = (JsonText.string(user, "openId") ?? JsonText.string(user, "uid") ?? "")
            .trimmingCharacters(in: .whitespaces)
        guard !uid.isEmpty, uid != "null" else { return .expired }
        let name = JsonText.string(user, "bbsName")
        return .ok(Profile(uid: uid, name: name, cookies: merged(base, response.cookies)))
    }

    static func isSessionMessage(_ message: String) -> Bool {
        guard !message.isEmpty else { return false }
        return sessionWords.contains { message.contains($0) }
    }

    // MARK: - 登录态

    /// 给网页登录用：cookie 齐了之后解析出账号 id 与昵称，解析不到返回 nil（继续等页面跳完）。
    static func resolveProfile(_ cookies: [String: String]) async -> (accountId: String, name: String?)? {
        if case .ok(let profile) = await profileResult(cookies) {
            return (profile.uid, profile.name)
        }
        return nil
    }

    /// 解析失败的一句话原因，给网页登录的停滞提示用。
    /// 原来 `.expired` 与 `.unavailable` 都被压成 nil，界面只能说「稍等一下」，分不清是「服务端不认」还是「服务炸了」。
    static func resolveFailureText(_ cookies: [String: String]) async -> String? {
        switch await profileResult(cookies) {
        case .ok:
            return nil
        case .expired:
            return "服务端说这次不是登录态（可能只拿到部分凭据）"
        case .unavailable(let message):
            return message
        }
    }

    static func probe(_ cookies: [String: String]) async -> AccountStatus {
        switch await profileResult(cookies) {
        case .ok: return .ok
        case .expired: return .expired
        case .unavailable(let message): return .failed(message)
        }
    }

    // MARK: - 扫码（vivo 只有网页登录，这两个方法不会被用到）

    func generateQR() async throws -> (url: String, key: String) {
        throw VivoError.message("vivo社区只支持网页登录，没有扫码")
    }

    func pollQR(key: String) async throws -> QrPoll {
        throw VivoError.message("vivo社区只支持网页登录，没有扫码")
    }

    // MARK: - 日常

    func runDaily(
        _ account: PlatformAccount,
        options: Set<String>,
        onStep: (@Sendable (String, TaskStatus) -> Void)?
    ) async -> PlatformRunResult {
        guard Self.hasCredential(account.cookies) else {
            return PlatformRunResult.failure("登录已过期，请重新登录", kind: .sessionExpired)
        }
        onStep?("checkin", .running)
        let base = account.cookies.filter { !$0.value.isEmpty }

        let response: PlatformHTTP.Response
        do {
            response = try await PlatformHTTP.postJSON(
                Self.signURL,
                body: "{\"signInId\":1}",
                cookies: base,
                headers: Self.headers()
            )
        } catch {
            onStep?("checkin", .failed)
            return PlatformRunResult.failure("签到失败：\(error.localizedDescription)", kind: Self.failureKind(error))
        }

        if response.status == 401 || response.status == 403 {
            onStep?("checkin", .failed)
            return PlatformRunResult.failure("登录已过期，请重新登录", kind: .sessionExpired)
        }
        if response.status == 429 {
            onStep?("checkin", .failed)
            return PlatformRunResult.failure("请求太频繁，稍后再试", kind: .rateLimited)
        }
        guard let json = response.json else {
            onStep?("checkin", .failed)
            return PlatformRunResult.failure("vivo社区返回了无法解析的内容（HTTP \(response.status)）", kind: .serverChanged)
        }

        let code = Int(JsonText.int(json, "code") ?? -1)
        let message = (JsonText.string(json, "msg") ?? "").trimmingCharacters(in: .whitespaces)
        if Self.sessionCodes.contains(code) || Self.isSessionMessage(message) {
            onStep?("checkin", .failed)
            return PlatformRunResult.failure("登录已过期，请重新登录", kind: .sessionExpired)
        }
        let alreadyByMessage = Self.alreadyWords.contains { message.contains($0) }
        if !Self.okCodes.contains(code) && !alreadyByMessage {
            onStep?("checkin", .failed)
            let text = message.isEmpty ? "签到失败（code \(code)）" : message
            return PlatformRunResult.failure("签到失败：\(text)", kind: .unknown)
        }

        // 真实响应：签到成功时 nowSignInFlag=1、prizes.point.points 是当天积分、signInIndex 是本轮第几天；
        // 同一天再调一次仍回 code 0，但 nowSignInFlag=0、prizes 为 null。
        let data = json["data"] as? [String: Any]
        let signIn = data?["signIn"] as? [String: Any]
        let result = signIn?["signInResult"] as? [String: Any]
        let nowFlag = result.flatMap { JsonText.int($0, "nowSignInFlag") }
        let prizes = result?["prizes"] as? [String: Any]
        let alreadyByResult = result != nil && (nowFlag == 0 || prizes == nil)
        let already = alreadyByMessage || alreadyByResult

        let points: Int64? = already
            ? nil
            : ((prizes?["point"] as? [String: Any]).flatMap { JsonText.int($0, "points") })
        var days = result.flatMap { JsonText.int($0, "signInIndex") }
        if days == nil {
            days = (signIn?["signInActivity"] as? [String: Any]).flatMap { JsonText.int($0, "signInIndex") }
        }
        let dayCount = (days ?? 0) > 0 ? days : nil

        var rewards: [String: Int64] = ["signed": 1]
        if let points, points > 0 { rewards["points"] = points }
        if let dayCount { rewards["days"] = dayCount }

        let summary: String
        if already {
            summary = "vivo社区 今日已签到"
        } else {
            var bits: [String] = []
            if let points, points > 0 { bits.append("积分 +\(points)") }
            if let dayCount { bits.append("连签 \(dayCount) 天") }
            summary = "vivo社区 签到成功" + (bits.isEmpty ? "" : " · " + bits.joined(separator: " · "))
        }

        onStep?("checkin", .done)
        LogStore.info("vivo", summary)
        return PlatformRunResult(
            success: true,
            summary: summary,
            tasks: ["checkin": .finish],
            rewards: rewards,
            labels: [:],
            balance: nil,
            error: nil,
            refreshedCookies: Self.merged(base, response.cookies)
        )
    }
}

// MARK: - 失败分类

extension VivoDriver {
    /// 异常 → 失败分类（纯逻辑，单测覆盖）。
    ///
    /// 注意 vivo 的签到接口把 `401 / 403` 都当未登录（上游 `VivoClient.kt:135` 同样处理），
    /// 这条留在 runDaily 里，属于「与上游一致」的既定口径；这里只兜底层异常。
    static func failureKind(_ error: Error) -> FailureKind {
        if let e = error as? VivoError {
            switch e {
            case .expired: return .sessionExpired
            case .message: return .unknown
            }
        }
        return FailureKind.from(error)
    }
}
