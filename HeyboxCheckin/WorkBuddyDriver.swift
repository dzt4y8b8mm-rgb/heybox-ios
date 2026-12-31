import Foundation
import CryptoKit

/// WorkBuddy 协议层：照上游 `WorkBuddyClient.kt` 1:1 搬，**只做签到这一槽**。
///
/// 上游 988 行里还带一个「成长中心」（`WorkBuddyGrowthClient.kt`，六个动态槽），
/// 0.25.0 按拍板**不进首批**，单独排期；这里的 `options` 参数保留，暂时不看。
///
/// 登录是 OAuth 插件授权（不是网页 Cookie）：先 `POST /v2/plugin/auth/state` 申请 state，
/// 把 `authUrl` 交给 WebView 让用户点授权，再轮询 `/v2/plugin/auth/token?state=` 拿令牌，
/// 最后用 state + 令牌换账号信息。凭据是 `accessToken` / `refreshToken` / `uid` /
/// `enterpriseId` / `domain` / `nickname`，临期 5 分钟自动续。
///
/// 上游自述「2026-12-28 合并，尚未用真实账号验证」；首次真机执行以日志里的 `code` / `msg` 为准。
struct WorkBuddyDriver: PlatformDriver {

    static let platform: PlatformKind = .workbuddy

    static let keyAccess = "accessToken"
    static let keyRefresh = "refreshToken"
    static let keyUID = "uid"
    static let keyEnterprise = "enterpriseId"
    static let keyDomain = "domain"
    static let keyNickname = "nickname"

    static let oauthBase = "https://www.codebuddy.cn"
    static let cnBilling = "https://www.codebuddy.cn"
    static let workBilling = "https://www.workbuddy.cn"
    static let cnChat = "https://copilot.tencent.com"

    static let oauthUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 "
        + "(KHTML, like Gecko) Chrome/152.0.0.0 Safari/537.36"
    static let billingUA = "WorkBuddy/5.11.3"

    /// 临期多久就提前续：5 分钟。
    static let refreshSkew: TimeInterval = 5 * 60
    /// 回执说「处理中」时等多久再回读状态。
    static let inFlightWait: UInt64 = 3

    /// 「今日已签到」类回执：锚定开头，避免「未签到」「已签到失败」误判。
    static let alreadyPattern = #"^\s*(?:(?:今日|今天)?已签到(?!失败)|已经签到(?!失败)|(?:已经|已)领取|already\b)"#

    static let sessionWords = ["未登录", "请先登录", "登录已过期", "登录过期", "登录失效", "重新登录", "token失效"]

    // MARK: - JWT 与身份

    static func uidOf(_ cookies: [String: String]) -> String? {
        if let uid = cookies[keyUID]?.trimmingCharacters(in: .whitespaces), !uid.isEmpty { return uid }
        return stringValue(jwtPayload(cookies[keyAccess])?["sub"])
    }

    static func jwtPayload(_ token: String?) -> [String: Any]? {
        guard let token, !token.isEmpty else { return nil }
        let parts = token.components(separatedBy: ".")
        guard parts.count == 3, !parts[1].isEmpty else { return nil }
        var base64 = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while base64.count % 4 != 0 { base64 += "=" }
        guard let data = Data(base64Encoded: base64) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    static func deriveDomain(_ iss: String?) -> String? {
        let value = (iss ?? "").lowercased()
        if value.contains("workbuddy.cn") { return "www.workbuddy.cn" }
        if value.contains("codebuddy.cn") { return "www.codebuddy.cn" }
        return nil
    }

    /// 按账号稳定派生的设备指纹：每个账号一台固定虚拟设备（上游同款算法）。
    static func stableId(_ purpose: String, _ uid: String) -> String {
        let digest = SHA256.hash(data: Data("wb2a:\(purpose):\(uid)".utf8))
        return String(digest.map { String(format: "%02x", $0) }.joined().prefix(36))
    }

    // MARK: - 登录

    struct LoginStart {
        var state: String
        var authUrl: String
    }

    struct LoginToken {
        var accessToken: String
        var refreshToken: String
        var domain: String
        var expiresIn: Int64?
    }

    /// 申请 state：拿到后把 `authUrl` 交给 WebView。
    static func startLogin() async -> LoginStart? {
        guard let response = try? await PlatformHTTP.postJSON(
            "\(oauthBase)/v2/plugin/auth/state?platform=workbuddy",
            body: "{}",
            cookies: [:],
            headers: oauthHeaders()
        ), let json = response.json else { return nil }
        let env = envelope(json, status: response.status)
        guard env.ok, let data = env.data else { return nil }
        let state = (stringValue(data["state"]) ?? "")
        guard !state.isEmpty else { return nil }
        let authUrl = ["authUrl", "auth_url", "url"]
            .compactMap { stringValue(data[$0]) }
            .first { !$0.isEmpty }
            ?? "\(oauthBase)/login?platform=workbuddy&state=\(state)"
        return LoginStart(state: state, authUrl: authUrl)
    }

    /// 轮询授权结果：还没授权就回 nil（不是失败，继续等）。
    static func pollLogin(state: String) async -> LoginToken? {
        let encoded = state.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? state
        guard let response = try? await PlatformHTTP.get(
            "\(oauthBase)/v2/plugin/auth/token?state=\(encoded)",
            cookies: [:],
            headers: oauthHeaders()
        ) else { return nil }
        guard (200...299).contains(response.status) else { return nil }
        guard let json = response.json else { return nil }
        let env = envelope(json, status: response.status)
        guard env.ok, let data = env.data else { return nil }
        guard let access = ["accessToken", "access_token"]
            .compactMap({ stringValue(data[$0]) })
            .first(where: { !$0.isEmpty }) else { return nil }
        let refresh = ["refreshToken", "refresh_token"]
            .compactMap { stringValue(data[$0]) }
            .first { !$0.isEmpty } ?? ""
        return LoginToken(
            accessToken: access,
            refreshToken: refresh,
            domain: stringValue(data["domain"]) ?? "",
            expiresIn: longValue(data["expiresIn"]) ?? longValue(data["expires_in"])
        )
    }

    /// 用 state + 令牌换账号信息并组装凭据；账号接口失败时退回 JWT 的 `sub` / `iss`。
    static func finishLogin(state: String, token: LoginToken) async -> (cookies: [String: String], accountId: String, name: String?)? {
        let payload = jwtPayload(token.accessToken)
        var uid = ""
        var nickname = ""
        var enterprise = ""
        let encoded = state.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? state
        var headers = oauthHeaders()
        headers["Authorization"] = "Bearer \(token.accessToken)"
        if !token.domain.isEmpty { headers["X-Domain"] = token.domain }
        if let response = try? await PlatformHTTP.get(
            "\(oauthBase)/v2/plugin/login/account?state=\(encoded)",
            cookies: [:],
            headers: headers
        ), let json = response.json {
            let env = envelope(json, status: response.status)
            if env.ok, let data = env.data {
                uid = ["uid", "userId", "user_id"].compactMap({ stringValue(data[$0]) }).first { !$0.isEmpty } ?? ""
                nickname = ["nickname", "nickName", "nick_name", "name"]
                    .compactMap({ stringValue(data[$0]) }).first { !$0.isEmpty } ?? ""
                enterprise = ["enterpriseId", "enterprise_id", "tenantId"]
                    .compactMap({ stringValue(data[$0]) }).first { !$0.isEmpty } ?? ""
            }
        }
        if uid.isEmpty { uid = stringValue(payload?["sub"]) ?? "" }
        guard !uid.isEmpty else { return nil }
        if nickname.isEmpty {
            nickname = ["nickname", "name", "preferred_username"]
                .compactMap { stringValue(payload?[$0]) }.first { !$0.isEmpty } ?? ""
        }
        var creds: [String: String] = [keyAccess: token.accessToken]
        if !token.refreshToken.isEmpty { creds[keyRefresh] = token.refreshToken }
        creds[keyUID] = uid
        if !enterprise.isEmpty { creds[keyEnterprise] = enterprise }
        let domain = token.domain.isEmpty ? (deriveDomain(stringValue(payload?["iss"])) ?? "") : token.domain
        if !domain.isEmpty { creds[keyDomain] = domain }
        if !nickname.isEmpty { creds[keyNickname] = nickname }
        return (creds, uid, nickname.isEmpty ? nil : nickname)
    }

    /// 本地读取账号信息（不联网）。
    static func profile(_ cookies: [String: String]) -> (uid: String, name: String?)? {
        guard let access = cookies[keyAccess]?.trimmingCharacters(in: .whitespaces), !access.isEmpty else { return nil }
        guard let uid = uidOf(cookies) else { return nil }
        let payload = jwtPayload(access)
        let cookieName = cookies[keyNickname]?.trimmingCharacters(in: .whitespaces)
        let name = (cookieName?.isEmpty == false ? cookieName : nil)
            ?? ["nickname", "name", "preferred_username"].compactMap { stringValue(payload?[$0]) }.first { !$0.isEmpty }
        return (uid, name)
    }

    // MARK: - 报文

    struct Envelope {
        var code: Int?
        var message: String
        var data: [String: Any]?
        var raw: [String: Any]?

        var ok: Bool { code == 0 }
    }

    enum ApiError: LocalizedError {
        case auth
        case kind(FailureKind, String)
        case message(String)

        var errorDescription: String? {
            switch self {
            case .auth: return "WorkBuddy 登录已过期，请重新登录"
            case .kind(_, let text): return text
            case .message(let text): return text
            }
        }
    }

    static func envelope(_ json: [String: Any]?, status: Int) -> Envelope {
        Envelope(
            code: codeValue(json?["code"]),
            message: messageOf(json),
            data: json?["data"] as? [String: Any],
            raw: json
        )
    }

    static func codeValue(_ value: Any?) -> Int? {
        if let number = value as? NSNumber { return number.intValue }
        if let text = value as? String { return Int(text.trimmingCharacters(in: .whitespaces)) }
        return nil
    }

    static func messageOf(_ json: [String: Any]?) -> String {
        for key in ["msg", "message", "error_description", "error"] {
            if let text = stringValue(json?[key]), !text.isEmpty { return text }
        }
        return ""
    }

    static func stringValue(_ value: Any?) -> String? {
        guard let text = value as? String else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.lowercased() != "null" else { return nil }
        return trimmed
    }

    static func longValue(_ value: Any?) -> Int64? {
        if let number = value as? NSNumber { return Int64(number.doubleValue.rounded(.down)) }
        if let text = value as? String, let double = Double(text.trimmingCharacters(in: .whitespaces)) {
            return Int64(double.rounded(.down))
        }
        return nil
    }

    static func flag(_ value: Any?) -> Bool {
        if let value = value as? Bool { return value }
        if let value = value as? NSNumber { return value.intValue != 0 }
        if let value = value as? String { return ["true", "1"].contains(value.trimmingCharacters(in: .whitespaces).lowercased()) }
        return false
    }

    static func looksAlready(_ message: String) -> Bool {
        message.range(of: alreadyPattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    static func isEnterpriseDenial(status: Int, env: Envelope) -> Bool {
        let blob = (env.message + " " + (stringValue(env.raw?["error"]) ?? "")).lowercased()
        let enterprise = blob.contains("企业") || blob.contains("enterprise")
        if status == 403 {
            return enterprise || blob.contains("growth system") || blob.contains("personal user")
                || (blob.contains("成长") && blob.contains("个人"))
        }
        if env.code == 10001 && enterprise { return true }
        return status == 400 && enterprise
    }

    // MARK: - 请求

    static func oauthHeaders() -> [String: String] {
        [
            "Accept": "application/json, text/plain, */*",
            "User-Agent": oauthUA,
            "Origin": oauthBase,
            "Referer": "\(oauthBase)/",
        ]
    }

    static func billingBase(_ creds: [String: String]) -> String {
        let domain = (creds[keyDomain] ?? "").lowercased()
        return domain.contains("workbuddy.cn") ? workBilling : cnBilling
    }

    static func isGlobal(_ creds: [String: String]) -> Bool {
        (creds[keyDomain] ?? "").lowercased().contains("workbuddy.ai")
    }

    static func billingHeaders(_ creds: [String: String], base: String, access: String? = nil) -> [String: String] {
        let uid = creds[keyUID] ?? ""
        let enterprise = creds[keyEnterprise] ?? ""
        let domain = creds[keyDomain] ?? ""
        var headers: [String: String] = [
            "Authorization": "Bearer \(access ?? creds[keyAccess] ?? "")",
            "Accept": "application/json",
            "Accept-Language": "zh-CN",
            "User-Agent": billingUA,
            "Origin": base,
            "Referer": "\(base)/",
            "X-Requested-With": "XMLHttpRequest",
            "X-CodeBuddy-Request": "1",
        ]
        if !uid.isEmpty {
            headers["X-User-Id"] = uid
            headers["X-Machine-ID"] = stableId("machine", uid)
            headers["X-Session-ID"] = stableId("session", uid)
        }
        if !enterprise.isEmpty {
            headers["X-Enterprise-Id"] = enterprise
            headers["X-Tenant-Id"] = enterprise
        }
        if !domain.isEmpty { headers["X-Domain"] = domain }
        return headers
    }

    static func postJSON(_ url: String, headers: [String: String]) async throws -> (status: Int, json: [String: Any]?) {
        let response = try await PlatformHTTP.postJSON(url, body: "{}", cookies: [:], headers: headers)
        return (response.status, response.json)
    }

    // MARK: - 续期

    enum RefreshResult {
        case ok([String: String])
        case rejected(String)
        case failed(FailureKind, String)
    }

    /// 只有拿到了明确结果（续期成功 / 被拒绝）才消耗这一次刷新机会；
    /// 网络或服务端抖动（.failed）不算用过，后续 401 还允许再刷新一次。
    struct RefreshGate {
        private(set) var settled = false

        mutating func record(_ result: RefreshResult) {
            switch result {
            case .ok, .rejected: settled = true
            case .failed: break
            }
        }
    }

    static func expiresSoon(_ creds: [String: String]) -> Bool {
        guard let exp = jwtPayload(creds[keyAccess] ?? "")?["exp"] as? NSNumber, exp.doubleValue > 0 else { return false }
        return Date().timeIntervalSince1970 >= exp.doubleValue - refreshSkew
    }

    static func refresh(_ creds: [String: String]) async -> RefreshResult {
        let refreshToken = (creds[keyRefresh] ?? "").trimmingCharacters(in: .whitespaces)
        guard !refreshToken.isEmpty else { return .rejected("没有 refreshToken") }
        let access = creds[keyAccess] ?? ""
        let uid = creds[keyUID] ?? ""
        let enterprise = creds[keyEnterprise] ?? ""
        var domain = (creds[keyDomain] ?? "").trimmingCharacters(in: .whitespaces)
        if domain.isEmpty { domain = "www.workbuddy.cn" }
        var headers: [String: String] = [
            "Accept": "application/json",
            "User-Agent": billingUA,
            "Origin": oauthBase,
            "Referer": "\(oauthBase)/",
            "X-Refresh-Token": refreshToken,
            "X-Auth-Refresh-Source": "plugin",
            "X-Domain": domain,
            "X-Request-ID": UUID().uuidString.replacingOccurrences(of: "-", with: ""),
        ]
        if !access.isEmpty { headers["Authorization"] = "Bearer \(access)" }
        if !uid.isEmpty { headers["X-User-Id"] = uid }
        if !enterprise.isEmpty {
            headers["X-Enterprise-Id"] = enterprise
            headers["X-Tenant-Id"] = enterprise
        }
        guard let (status, json) = try? await postJSON("\(cnChat)/v2/plugin/auth/token/refresh", headers: headers) else {
            return .failed(.network, "网络不通")
        }
        let code = json.flatMap { codeValue($0["code"]) }
        let error = stringValue(json?["error"]) ?? ""
        if status == 401 || status == 403 || code == 12153 || error == "invalid_grant" {
            return .rejected("refresh token 被拒绝")
        }
        if status == 429 { return .failed(.rateLimited, "续期请求太频繁") }
        if !(200...299).contains(status) { return .failed(.serverChanged, "续期失败（HTTP \(status)）") }
        if let code, code != 0 && code != 200 { return .failed(.unknown, "续期失败（code \(code)）") }
        let body = (json?["data"] as? [String: Any]) ?? json
        guard let newAccess = ["accessToken", "access_token"].compactMap({ stringValue(body?[$0]) }).first(where: { !$0.isEmpty }) else {
            return .failed(.unknown, "续期响应缺少 accessToken")
        }
        let newRefresh = ["refreshToken", "refresh_token"].compactMap { stringValue(body?[$0]) }.first { !$0.isEmpty } ?? refreshToken
        var merged = creds
        merged[keyAccess] = newAccess
        merged[keyRefresh] = newRefresh
        if let newDomain = stringValue(body?["domain"]) { merged[keyDomain] = newDomain }
        return .ok(merged)
    }

    // MARK: - 签到状态与领取

    enum Status {
        case active(checkedIn: Bool, streak: Int64?, todayCredit: Int64?, activityName: String?)
        case noActivity(String?)
        case enterprise(String?)
    }

    static func fetchStatus(_ creds: [String: String]) async throws -> Status {
        let base = billingBase(creds)
        var (status, json) = try await postJSON(
            "\(base)/v2/billing/meter/checkin-activity-status",
            headers: billingHeaders(creds, base: base)
        )
        if status == 404 || status == 405 {
            (status, json) = try await postJSON(
                "\(base)/v2/billing/meter/checkin-status",
                headers: billingHeaders(creds, base: base)
            )
        }
        return try statusFromResponse(status: status, json: json)
    }

    /// 上游 `WorkBuddyClient.isNoActivity`：只有明确的「没有签到活动」才按无活动处理，
    /// 其余业务失败（如 10001 处理中、缺 data）必须抛错，不能误显示成今天没活动。
    static func isNoActivity(_ env: Envelope) -> Bool {
        if env.code == 10002 { return true }
        let message = env.message.lowercased()
        return message.contains("no activity")
            || message.contains("没有签到活动")
            || message.contains("无签到活动")
    }

    /// 状态接口的响应归类（抽成纯函数，便于直接覆盖失败/边界分支）。
    static func statusFromResponse(status: Int, json: [String: Any]?) throws -> Status {
        if status == 401 || status == 403 { throw ApiError.auth }
        if status == 429 { throw ApiError.kind(.rateLimited, "请求太频繁，稍后再试") }
        if status >= 500 { throw ApiError.kind(.serverChanged, "WorkBuddy 服务异常（HTTP \(status)）") }
        let env = envelope(json, status: status)
        if isEnterpriseDenial(status: status, env: env) { return .enterprise(env.message) }
        if !(200...299).contains(status) {
            if status == 400, env.code != nil {
                if isNoActivity(env) { return .noActivity(env.message) }
                throw ApiError.kind(
                    .unknown,
                    "WorkBuddy 请求失败（HTTP \(status)，code \(env.code!)）：\(env.message.isEmpty ? "请稍后再试" : env.message)"
                )
            }
            throw ApiError.kind(.unknown, "WorkBuddy 请求失败（HTTP \(status)）")
        }
        let codeOk = env.code == 0 || (env.code == nil && env.data != nil)
        if !codeOk {
            if isNoActivity(env) { return .noActivity(env.message) }
            throw ApiError.kind(
                .unknown,
                "WorkBuddy 状态异常\(env.code.map { "（code \($0)）" } ?? "")：\(env.message.isEmpty ? "请稍后再试" : env.message)"
            )
        }
        guard let data = env.data else {
            throw ApiError.kind(.unknown, "WorkBuddy 没有返回签到活动数据")
        }
        if data["active"] != nil, !flag(data["active"]) {
            return .noActivity(env.message.isEmpty ? stringValue(data["activity_name"]) : env.message)
        }
        return .active(
            checkedIn: flag(data["today_checked_in"]),
            streak: longValue(data["streak_days"]).flatMap { $0 > 0 ? $0 : nil },
            // 只有 today_credit 才是「今天到账」；daily_credit 是固定额度，拿它会把未到账说成已到账。
            todayCredit: longValue(data["today_credit"]).flatMap { $0 > 0 ? $0 : nil },
            activityName: stringValue(data["activity_name"])
        )
    }

    enum Claim {
        case claimed(credit: Int64?, streak: Int64?, delayed: Bool)
        case already(String)
        case inFlight(String)
        case uncertain(String)
        case retryLater(String)
        case enterprise(String?)
        case failed(FailureKind, String)
    }

    static func fetchClaim(_ creds: [String: String]) async throws -> Claim {
        let base = billingBase(creds)
        let (status, json) = try await postJSON(
            "\(base)/v2/billing/meter/daily-checkin",
            headers: billingHeaders(creds, base: base)
        )
        let env = envelope(json, status: status)
        if status == 401 || status == 403 { throw ApiError.auth }
        if isEnterpriseDenial(status: status, env: env) { return .enterprise(env.message) }
        if looksAlready(env.message) { return .already(env.message) }
        if (200...299).contains(status) {
            let codeOk = env.code == 0 || (env.code == nil && env.data != nil)
            if !codeOk { return .uncertain(env.message.isEmpty ? "WorkBuddy 签到未确认" : env.message) }
            guard let data = env.data else { return .uncertain(env.message) }
            let direct = longValue(data["credit"]).flatMap { $0 != 0 ? $0 : nil }
            let parts = ["daily_credit", "bonus_credit"].compactMap { longValue(data[$0]) }
            let credit = direct ?? (parts.isEmpty ? nil : parts.reduce(0, +))
            return .claimed(
                credit: credit,
                streak: longValue(data["streak_days"]).flatMap { $0 > 0 ? $0 : nil },
                delayed: flag(data["credit_delayed"])
            )
        }
        if status == 429 {
            if env.code == 10001 && env.message.contains("请求处理中") { return .inFlight(env.message) }
            throw ApiError.kind(.rateLimited, "请求太频繁，稍后再试")
        }
        if status >= 500 {
            if env.code == 10001 && env.message.contains("稍后重试") { return .retryLater(env.message) }
            throw ApiError.kind(.serverChanged, "WorkBuddy 服务异常（HTTP \(status)）")
        }
        if status == 400 {
            if env.code == 10001 { return .uncertain(env.message.isEmpty ? "WorkBuddy 签到未确认" : env.message) }
            return .failed(.unknown, env.message.isEmpty ? "WorkBuddy 签到失败" : env.message)
        }
        throw ApiError.kind(.unknown, "WorkBuddy 请求失败（HTTP \(status)）")
    }

    /// 只读资格检测：企业账号 / 当前没有签到活动 → 这个槽「不适用」，不占分母、自动跳过。
    /// 查不到（断网 / 登录过期 / 接口异常）不算「不适用」。
    static func eligibility(_ creds: [String: String]) async -> EligibilityReport {
        guard let status = await fetchStatusQuietly(creds) else { return EligibilityReport() }
        var report = EligibilityReport()
        switch status {
        case .active(let checkedIn, _, _, let activityName):
            report.slots["checkin"] = .eligible
            let name = (activityName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let state = checkedIn ? "今天已签" : "今天还没签"
            report.rows = [EligibilityRow(
                id: "checkin",
                label: "每日签到",
                bound: true,
                detail: name.isEmpty ? state : "\(state) · \(name)"
            )]
        case .noActivity(let message):
            report.slots["checkin"] = .notEligible(reason: "当前没有签到活动")
            let detail = (message ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            report.rows = [EligibilityRow(
                id: "checkin",
                label: "每日签到",
                bound: false,
                detail: detail.isEmpty ? "当前没有签到活动" : detail
            )]
        case .enterprise(let message):
            report.slots["checkin"] = .notEligible(reason: "企业账号不支持个人签到")
            let detail = (message ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            report.rows = [EligibilityRow(
                id: "checkin",
                label: "每日签到",
                bound: false,
                detail: detail.isEmpty ? "企业账号不支持个人签到" : detail
            )]
        }
        return report
    }

    static func fetchStatusQuietly(_ creds: [String: String]) async -> Status? {
        try? await fetchStatus(creds)
    }

    // MARK: - 余额

    static func fetchBalance(_ creds: [String: String]) async -> Int64? {
        let base = billingBase(creds)
        let headers = billingHeaders(creds, base: base)
        for url in ["\(base)/billing/meter/get-user-resource-summary", "\(base)/v2/billing/meter/get-user-resource-summary"] {
            guard let (status, json) = try? await postJSON(url, headers: headers) else { continue }
            if status == 401 || status == 403 { return nil }
            if !(200...299).contains(status) { continue }
            let env = envelope(json, status: status)
            guard env.ok, let data = env.data else { continue }
            if let total = longValue(data["TotalCredits"]) { return total }
        }
        guard let (status, json) = try? await postJSON("\(base)/v2/billing/meter/get-user-resource", headers: headers) else {
            return nil
        }
        if !(200...299).contains(status) { return nil }
        let env = envelope(json, status: status)
        guard env.ok, let data = env.data else { return nil }
        let response = (data["Response"] as? [String: Any]) ?? (data["response"] as? [String: Any]) ?? data
        let inner = (response["Data"] as? [String: Any]) ?? (response["data"] as? [String: Any]) ?? response
        guard let accounts = (inner["Accounts"] as? [[String: Any]]) ?? (inner["accounts"] as? [[String: Any]]) else { return nil }
        var sum: Double = 0
        for account in accounts {
            guard let remain = doubleValue(account["CapacityRemainPrecise"]) ?? doubleValue(account["CapacityRemain"]) else { continue }
            let cycleRemain = doubleValue(account["CycleCapacityRemainPrecise"]) ?? doubleValue(account["CycleCapacityRemain"])
            let cycleSize = doubleValue(account["CycleCapacitySizePrecise"]) ?? doubleValue(account["CycleCapacitySize"])
                ?? doubleValue(account["CycleTotalCapacity"]) ?? 0
            if let cycleRemain, cycleSize > 0 {
                sum += min(remain, cycleRemain)
            } else {
                sum += remain
            }
        }
        guard sum.isFinite, sum >= 0 else { return nil }
        return Int64(sum.rounded(.down))
    }

    static func doubleValue(_ value: Any?) -> Double? {
        if let number = value as? NSNumber { return number.doubleValue }
        if let text = value as? String { return Double(text.trimmingCharacters(in: .whitespaces)) }
        return nil
    }

    // MARK: - 失败分类

    static func failureKind(_ error: Error) -> FailureKind {
        if let e = error as? ApiError {
            switch e {
            case .auth: return .sessionExpired
            case .kind(let kind, _): return kind
            case .message: return .unknown
            }
        }
        return FailureKind.from(error)
    }

    static func sessionExpired(_ refreshed: [String: String]? = nil) -> PlatformRunResult {
        var result = PlatformRunResult.failure("WorkBuddy 登录已过期，请重新登录", kind: .sessionExpired)
        result.refreshedCookies = refreshed
        return result
    }

    static func failure(from error: Error, refreshed: [String: String]? = nil) -> PlatformRunResult {
        let kind = failureKind(error)
        if kind == .sessionExpired { return sessionExpired(refreshed) }
        var result = PlatformRunResult.failure(error.localizedDescription, kind: kind)
        result.refreshedCookies = refreshed
        return result
    }

    // MARK: - 探测

    static func probeOutcome(_ cookies: [String: String]) async -> ProbeOutcome {
        guard let access = cookies[keyAccess]?.trimmingCharacters(in: .whitespaces), !access.isEmpty else {
            return ProbeOutcome(.expired)
        }
        if isGlobal(cookies) {
            return ProbeOutcome(.failed("暂不支持 WorkBuddy 国际版账号"))
        }
        var creds = cookies
        var refreshed: [String: String]?
        var refreshGate = RefreshGate()

        func refreshOnce() async -> RefreshResult {
            if refreshGate.settled { return .rejected("已刷新过") }
            let result = await refresh(creds)
            refreshGate.record(result)
            if case .ok(let fresh) = result {
                creds = fresh
                refreshed = fresh
            }
            return result
        }

        if expiresSoon(creds) {
            switch await refreshOnce() {
            case .ok: break
            case .rejected: return ProbeOutcome(.expired)
            case .failed: break
            }
        }
        do {
            _ = try await fetchStatus(creds)
            return ProbeOutcome(.ok, refreshed: refreshed == cookies ? nil : refreshed)
        } catch {
            if case ApiError.auth = error {
                if refreshed != nil { return ProbeOutcome(.expired, refreshed: refreshed) }
                switch await refreshOnce() {
                case .ok:
                    do {
                        _ = try await fetchStatus(creds)
                        return ProbeOutcome(.ok, refreshed: refreshed)
                    } catch {
                        if case ApiError.auth = error {
                            return ProbeOutcome(.expired, refreshed: refreshed)
                        }
                        return ProbeOutcome(.failed(error.localizedDescription), refreshed: refreshed)
                    }
                case .rejected:
                    return ProbeOutcome(.expired)
                case .failed(let kind, let message):
                    return ProbeOutcome(.failed(message), refreshed: refreshed)
                }
            }
            if failureKind(error) == .sessionExpired {
                return ProbeOutcome(.expired, refreshed: refreshed)
            }
            return ProbeOutcome(.failed(error.localizedDescription), refreshed: refreshed)
        }
    }

    static func probe(_ cookies: [String: String]) async -> AccountStatus {
        await probeOutcome(cookies).status
    }

    // MARK: - 日常

    func generateQR() async throws -> (url: String, key: String) {
        throw PlatformError.message("WorkBuddy 走插件授权登录，不出二维码")
    }

    func pollQR(key: String) async throws -> QrPoll {
        throw PlatformError.message("WorkBuddy 走插件授权登录，不出二维码")
    }

    func runDaily(
        _ account: PlatformAccount,
        options: Set<String>,
        onStep: (@Sendable (String, TaskStatus) -> Void)?
    ) async -> PlatformRunResult {
        var creds = account.cookies
        guard let access = creds[Self.keyAccess]?.trimmingCharacters(in: .whitespaces), !access.isEmpty else {
            onStep?("checkin", .failed)
            return Self.sessionExpired()
        }
        if Self.isGlobal(creds) {
            onStep?("checkin", .failed)
            return PlatformRunResult.failure("暂不支持 WorkBuddy 国际版账号", kind: .unknown)
        }
        LogStore.info("workbuddy", "开始执行：\(LogStore.maskId(account.accountId))")

        var refreshed: [String: String]?
        var refreshGate = RefreshGate()

        func refreshOnce() async -> RefreshResult {
            if refreshGate.settled { return .rejected("已刷新过") }
            let result = await Self.refresh(creds)
            refreshGate.record(result)
            if case .ok(let fresh) = result {
                creds = fresh
                refreshed = fresh
            }
            return result
        }

        if Self.expiresSoon(creds) {
            switch await refreshOnce() {
            case .ok: break
            case .rejected: return Self.sessionExpired(refreshed)
            // 网络 / 服务抖动：继续拿旧令牌试一次，真正的判定交给状态接口。
            case .failed: break
            }
        }

        onStep?("checkin", .running)
        var loaded: Self.Status?
        do {
            loaded = try await Self.fetchStatus(creds)
        } catch {
            if case ApiError.auth = error {
                switch await refreshOnce() {
                case .ok:
                    do {
                        loaded = try await Self.fetchStatus(creds)
                    } catch {
                        if case ApiError.auth = error { return Self.sessionExpired(refreshed) }
                        return Self.failure(from: error, refreshed: refreshed)
                    }
                case .rejected:
                    return Self.sessionExpired(refreshed)
                case .failed:
                    return Self.failure(from: error, refreshed: refreshed)
                }
            } else {
                return Self.failure(from: error, refreshed: refreshed)
            }
        }
        guard let status = loaded else {
            return PlatformRunResult.failure("WorkBuddy 读取签到状态失败", kind: .unknown)
        }
        return await finish(status: status, creds: creds, refreshed: refreshed, onStep: onStep)
    }

    /// 状态读完之后的签到与摘要。拆出来只因为 `runDaily` 里要在「401 → 续期 → 重读」这条路上复用。
    private func finish(
        status: Self.Status,
        creds: [String: String],
        refreshed: [String: String]?,
        onStep: (@Sendable (String, TaskStatus) -> Void)?
    ) async -> PlatformRunResult {
        var tasks: [String: PlatformTaskState] = [:]
        var rewards: [String: Int64] = [:]
        var signed = false
        var claimed = false
        var delayed = false
        var enterprise = false
        var streak: Int64?
        var todayCredit: Int64?
        if case .active(let checkedIn, let days, let credit, _) = status {
            streak = days
            todayCredit = credit
        }

        switch status {
        case .enterprise:
            enterprise = true
            tasks["checkin"] = .skip
            onStep?("checkin", .skipped)
        case .noActivity:
            tasks["checkin"] = .skip
            onStep?("checkin", .skipped)
        case .active(let checkedIn, _, _, _):
            if checkedIn {
                signed = true
                tasks["checkin"] = .finish
                onStep?("checkin", .done)
            } else {
                let claim: Self.Claim
                do {
                    claim = try await Self.fetchClaim(creds)
                } catch {
                    onStep?("checkin", .failed)
                    return Self.failure(from: error, refreshed: refreshed)
                }
                switch claim {
                case .claimed(let credit, let days, let isDelayed):
                    claimed = true
                    signed = true
                    delayed = isDelayed
                    tasks["checkin"] = .finish
                    if let credit, credit > 0 { todayCredit = credit }
                    if let days, days > 0 { streak = days }
                    if streak == nil {
                        // 回执没带连签天数：回读一次，失败不影响签到结果。
                        if case .active(_, let again, _, _) = (await Self.fetchStatusQuietly(creds) ?? .noActivity(nil)) {
                            if let again, again > 0 { streak = again }
                        }
                    }
                    onStep?("checkin", .done)
                case .already:
                    signed = true
                    tasks["checkin"] = .finish
                    if case .active(_, let againDays, let againCredit, _) = (await Self.fetchStatusQuietly(creds) ?? .noActivity(nil)) {
                        if let againDays, againDays > 0 { streak = againDays }
                        if let againCredit, againCredit > 0 { todayCredit = againCredit }
                    }
                    onStep?("checkin", .done)
                case .enterprise:
                    enterprise = true
                    tasks["checkin"] = .skip
                    onStep?("checkin", .skipped)
                case .inFlight(let message):
                    try? await Task.sleep(nanoseconds: Self.inFlightWait * 1_000_000_000)
                    if case .active(let checked, let days, _, _) = (await Self.fetchStatusQuietly(creds) ?? .noActivity(nil)), checked {
                        signed = true
                        tasks["checkin"] = .finish
                        if let days, days > 0 { streak = days }
                        onStep?("checkin", .done)
                    } else {
                        // 请求确实发出去了，只是服务端还没入账：按项目约定不写 errorKind，
                        // 用 verifyNotes 带出来，槽停在「已执行」，下次执行再复查一次。
                        onStep?("checkin", .done)
                        var result = PlatformRunResult(
                            success: true,
                            summary: "签到已提交，稍后自动确认",
                            tasks: ["checkin": .executed]
                        )
                        result.refreshedCookies = refreshed
                        result.verifyNotes = [message.isEmpty ? "签到处理中，服务端还没确认" : message]
                        return result
                    }
                case .uncertain(let message):
                    if case .active(let checked, let days, _, _) = (await Self.fetchStatusQuietly(creds) ?? .noActivity(nil)), checked {
                        signed = true
                        tasks["checkin"] = .finish
                        if let days, days > 0 { streak = days }
                        onStep?("checkin", .done)
                    } else {
                        onStep?("checkin", .done)
                        var result = PlatformRunResult(
                            success: true,
                            summary: message.isEmpty ? "签到已提交，稍后自动确认" : message,
                            tasks: ["checkin": .executed]
                        )
                        result.refreshedCookies = refreshed
                        result.verifyNotes = [message.isEmpty ? "签到未确认" : message]
                        return result
                    }
                case .retryLater(let message):
                    onStep?("checkin", .failed)
                    var result = PlatformRunResult.failure(
                        message.isEmpty ? "WorkBuddy 服务繁忙，稍后自动重试" : message,
                        kind: .rateLimited
                    )
                    result.refreshedCookies = refreshed
                    return result
                case .failed(let kind, let message):
                    onStep?("checkin", .failed)
                    var result = PlatformRunResult.failure(message, kind: kind)
                    result.refreshedCookies = refreshed
                    return result
                }
            }
        }

        if !signed && tasks["checkin"] != .skip {
            onStep?("checkin", .failed)
            var result = PlatformRunResult.failure("WorkBuddy 签到失败", kind: .unknown)
            result.refreshedCookies = refreshed
            return result
        }

        // 余额放在最后读：签到拿到的积分也算在里面。
        let balance = await Self.fetchBalance(creds)

        if signed {
            rewards["signed"] = 1
            if let todayCredit { rewards["credit"] = todayCredit }
            if let streak { rewards["days"] = streak }
        }

        var bits: [String] = []
        if tasks["checkin"] == .skip {
            bits.append(enterprise ? "企业账号不支持个人签到" : "当前没有签到活动")
        } else if claimed {
            bits.append("签到成功")
            if delayed && (todayCredit ?? 0) <= 0 {
                bits.append("（积分稍后入账）")
            } else if let todayCredit {
                bits.append("+\(todayCredit) 积分")
            }
            if let streak { bits.append("连签 \(streak) 天") }
        } else {
            bits.append("今日已签到")
            if let streak { bits.append("连签 \(streak) 天") }
        }
        if let balance { bits.append("积分余额 \(balance)") }

        return PlatformRunResult(
            success: true,
            summary: bits.joined(separator: " · "),
            tasks: tasks,
            rewards: rewards,
            labels: [:],
            balance: balance,
            refreshedCookies: refreshed
        )
    }
}
