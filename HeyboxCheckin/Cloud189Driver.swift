import Foundation
import CryptoKit

/// 天翼云盘协议层：照上游 `Cloud189Client.kt` 搬。
///
/// 登录走官方扫码（登录页票据 + `getUUID` + 轮询 `qrcodeLoginState`），扫完用回调地址换
/// `accessToken` / `refreshToken`；每天先换一张 `sessionKey`，再调 `mkt/userSign.action` 签到。
struct Cloud189Driver: PlatformDriver {

    static let platform: PlatformKind = .cloud189

    static let web = "https://cloud.189.cn"
    static let auth = "https://open.e.189.cn"
    static let api = "https://api.cloud.189.cn"
    static let appId = "8025431004"
    static let returnURL = "https://m.cloud.189.cn/zhuanti/2020/loginErrorPc/index.html"
    static let ua = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
        + "(KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"
    static let accept = "application/json;charset=UTF-8"

    static let keyAccess = "accessToken"
    static let keyRefresh = "refreshToken"
    static let keySession = "sessionKey"

    /// 只有这些业务码才表示「手里的凭据不被接受」，其它一律按暂时失败重试。
    static let rejectCodes: Set<String> = [
        "UserInvalidOpenToken", "InvalidSessionKey", "InvalidSession",
        "InvalidAccessToken", "InvalidToken", "InvalidRefreshToken",
        "UserInvalidToken", "SessionExpired", "LoginExpired", "UserNotLogin",
        "AnalysisRedirectURLAbnormal",
    ]

    enum CloudError: LocalizedError {
        case rejected(String)
        case unreachable(String)
        /// 天翼把 sessionKey 绑在换发那一刻的出口 IP 上，签到请求换了 IP 就报 `check ip error`。
        /// 这既不是登录过期也不是协议变了，只能换一张 sessionKey 重来。
        case ipMismatch(String?)

        var errorDescription: String? {
            switch self {
            case .rejected(let text): return text
            case .unreachable(let text): return text
            case .ipMismatch: return "天翼把会话绑在了换发时的出口 IP 上，这次签到请求的 IP 变了"
            }
        }
    }

    struct Session {
        var cookies: [String: String]
        var sessionKey: String
    }

    // MARK: - 账号标识

    static func accountHash(_ loginName: String) -> String {
        let digest = SHA256.hash(data: Data(loginName.trimmingCharacters(in: .whitespaces).lowercased().utf8))
        return digest.map { String(format: "%02x", $0) }.joined().prefix(16).description
    }

    /// 界面上只露账号名的头尾：账号名往往是手机号。
    static func maskLoginName(_ name: String) -> String {
        if let at = name.firstIndex(of: "@"), at != name.startIndex {
            let head = name.prefix(min(2, name.distance(from: name.startIndex, to: at)))
            return "\(head)***\(name[at...])"
        }
        let count = name.count
        if count >= 7 { return "\(name.prefix(3))****\(name.suffix(4))" }
        if count >= 3 { return "\(name.prefix(1))***\(name.suffix(1))" }
        return "***"
    }

    // MARK: - 扫码登录

    func generateQR() async throws -> (url: String, key: String) {
        let stamp = Int(Date().timeIntervalSince1970 * 1000)
        let entry = "\(Self.web)/api/portal/unifyLoginForPC.action?appId=\(Self.appId)&clientType=10020"
            + "&returnURL=\(PlatformHTTP.formEncode(Self.returnURL))&timeStamp=\(stamp)"
        let page = try await PlatformHTTP.get(entry, headers: [
            "Accept": "text/html,*/*",
            "User-Agent": Self.ua,
            "Referer": "\(Self.web)/web/main/",
        ])
        guard let lt = Self.pick("lt", from: page.body),
              let paramId = Self.pick("paramId", from: page.body),
              let reqId = Self.pick("reqId", from: page.body) else {
            throw PlatformError.message("天翼登录页读取失败")
        }

        let uuidResponse = try await PlatformHTTP.postForm(
            "\(Self.auth)/api/logbox/oauth2/getUUID.do",
            form: ["appId": Self.appId],
            headers: Self.authHeaders()
        )
        guard let json = uuidResponse.json,
              let uuid = JsonText.string(json, "uuid"),
              let encry = JsonText.string(json, "encryuuid") else {
            throw PlatformError.message("天翼没有返回二维码")
        }
        let keyPayload: [String: String] = ["uuid": uuid, "encry": encry, "lt": lt, "paramId": paramId, "reqId": reqId]
        let key = (try? JSONSerialization.data(withJSONObject: keyPayload))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        LogStore.info("cloud189", "二维码已生成")
        return (uuid, key)
    }

    func pollQR(key: String) async throws -> QrPoll {
        guard let data = key.data(using: .utf8),
              let qr = (try? JSONSerialization.jsonObject(with: data)) as? [String: String] else {
            return .failed("二维码已失效，正在换一张")
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        let now = Date()
        let stamp = String(Int(now.timeIntervalSince1970 * 1000))

        let response: PlatformHTTP.Response
        do {
            response = try await PlatformHTTP.postForm(
                "\(Self.auth)/api/logbox/oauth2/qrcodeLoginState.do",
                form: [
                    "appId": Self.appId,
                    "clientType": "10020",
                    "returnUrl": Self.returnURL,
                    "paramId": qr["paramId"] ?? "",
                    "uuid": qr["uuid"] ?? "",
                    "encryuuid": qr["encry"] ?? "",
                    "date": formatter.string(from: now),
                    "timeStamp": stamp,
                ],
                headers: Self.authHeaders().merging([
                    "Reqid": qr["reqId"] ?? "",
                    "lt": qr["lt"] ?? "",
                ]) { $1 }
            )
        } catch {
            return .failed(error.localizedDescription)
        }
        guard let json = response.json else { return .failed("天翼返回了无法解析的扫码结果") }
        guard let status = JsonText.int(json, "status") else {
            return .failed(JsonText.string(json, "msg") ?? "二维码已失效")
        }
        switch status {
        case -106: return .waiting
        case -11002: return .scanned
        case -11001: return .expired
        case 0:
            guard let redirect = JsonText.string(json, "redirectUrl") else {
                return .failed("天翼没有返回登录结果")
            }
            do {
                let session = try await Self.sessionFor(["redirectURL": redirect])
                guard let access = JsonText.string(session, Self.keyAccess),
                      let refresh = JsonText.string(session, Self.keyRefresh) else {
                    return .failed("天翼返回的登录凭据不完整")
                }
                let loginName = JsonText.string(session, "loginName")
                let cookies = [Self.keyAccess: access, Self.keyRefresh: refresh]
                let accountId = Self.accountHash(loginName ?? access)
                LogStore.info("cloud189", "扫码登录成功 \(loginName.map(Self.maskLoginName) ?? "未知账号")")
                return .success(cookies: cookies,
                                accountId: accountId,
                                displayName: loginName.map(Self.maskLoginName))
            } catch {
                // 回调地址是一次性的：确认太慢或已用过，只能重扫
                return .failed("登录结果已失效，请重新扫码")
            }
        default:
            return .failed("天翼返回了未知的扫码状态（\(status)）")
        }
    }

    private static func pick(_ name: String, from html: String) -> String? {
        let pattern = "\\b\(name) = \"(.+?)\""
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(html.startIndex..., in: html)
        guard let match = regex.firstMatch(in: html, range: range),
              match.numberOfRanges > 1,
              let valueRange = Range(match.range(at: 1), in: html) else { return nil }
        let value = String(html[valueRange])
        return value.isEmpty ? nil : value
    }

    // MARK: - 日常

    func runDaily(
        _ account: PlatformAccount,
        options: Set<String>,
        onStep: (@Sendable (String, TaskStatus) -> Void)?
    ) async -> PlatformRunResult {
        let cookies = account.cookies
        guard cookies[Self.keyAccess]?.isEmpty == false || cookies[Self.keyRefresh]?.isEmpty == false else {
            return PlatformRunResult.failure("天翼云盘登录已过期，请重新扫码", kind: .sessionExpired)
        }
        onStep?("sign", .running)
        LogStore.info("cloud189", "开始执行签到")

        let session: Session
        switch await Self.openSession(cookies) {
        case .ok(let value):
            session = value
        case .rejected(let refreshed):
            onStep?("sign", .failed)
            return PlatformRunResult.failure("天翼云盘登录已过期，请重新扫码", kind: .sessionExpired)
                .withRefreshed(refreshed)
        case .unreachable(let message, let refreshed):
            onStep?("sign", .failed)
            return PlatformRunResult.failure("天翼云盘：\(message)", kind: .network).withRefreshed(refreshed)
        }
        let refreshed = session.cookies == cookies ? nil : session.cookies

        var fresh = false
        var bonus: Int64 = 0
        var active = session
        var latest = refreshed
        var ipTried: [String] = []
        var attempt = 0
        while true {
            attempt += 1
            do {
                (fresh, bonus) = try await Self.userSign(sessionKey: active.sessionKey)
                break
            } catch CloudError.ipMismatch(let pair) {
                // 换一张 sessionKey 就等于让服务端按「现在这个 IP」重建会话；
                // 运营商 NAT 有时几秒内会漂几次，所以给到 3 次。
                if let pair { ipTried.append(pair) }
                LogStore.warn("cloud189", "签到 IP 校验没过（第 \(attempt) 次）：\(pair ?? "未知")")
                guard attempt < 3 else {
                    onStep?("sign", .failed)
                    let detail = ipTried.isEmpty ? "" : "（\(ipTried.last!)）"
                    return PlatformRunResult
                        .failure("签到失败：天翼把登录会话绑在了换发时的出口 IP 上，这次签到的 IP 变了\(detail)，重试 3 次都没对上。切一下网络（关掉再开 Wi-Fi 或蜂窝）再签一次就行。", kind: .network)
                        .withRefreshed(latest)
                }
                try? await Task.sleep(nanoseconds: 800_000_000)
                switch await Self.openSession(active.cookies) {
                case .ok(let next):
                    if next.cookies != active.cookies { latest = next.cookies }
                    active = next
                case .rejected(let next):
                    if let next { latest = next }
                    onStep?("sign", .failed)
                    return PlatformRunResult.failure("天翼云盘登录已过期，请重新扫码", kind: .sessionExpired)
                        .withRefreshed(latest)
                case .unreachable(let message, _):
                    // 换不到新会话就先拿原来那张再试一次，别把签到直接判死
                    continue
                }
            } catch CloudError.rejected(let text) {
                onStep?("sign", .failed)
                return PlatformRunResult.failure("天翼云盘登录已过期（\(text)），请重新扫码", kind: .sessionExpired)
                    .withRefreshed(latest)
            } catch {
                onStep?("sign", .failed)
                return PlatformRunResult.failure("签到失败：\(error.localizedDescription)", kind: Self.failureKind(error)).withRefreshed(latest)
            }
        }
        let capacitySessionKey = active.sessionKey
        // 容量只是给界面看的，读不到不影响签到结果
        let capacity = await Self.capacityMb(sessionKey: capacitySessionKey)

        var rewards: [String: Int64] = ["signed": 1]
        if fresh, bonus > 0 { rewards["bonus"] = bonus }
        if let capacity { rewards["capacity"] = capacity }

        let summary: String
        if !fresh {
            summary = "天翼云盘 今日已签到"
        } else if bonus > 0 {
            summary = "天翼云盘 签到成功 +\(bonus) MB"
        } else {
            summary = "天翼云盘 签到成功"
        }
        onStep?("sign", .done)
        LogStore.info("cloud189", summary)
        return PlatformRunResult(success: true,
                                 summary: summary,
                                 tasks: ["sign": .finish],
                                 rewards: rewards,
                                 labels: [:],
                                 balance: capacity,
                                 error: nil,
                                 refreshedCookies: latest)
    }

    static func probe(_ cookies: [String: String]) async -> AccountStatus {
        await probeOutcome(cookies).status
    }

    /// 探测并把换发的新 token / sessionKey 带回去，否则下次仍拿旧的换。
    static func probeOutcome(_ cookies: [String: String]) async -> ProbeOutcome {
        guard cookies[keyAccess]?.isEmpty == false || cookies[keyRefresh]?.isEmpty == false else {
            return ProbeOutcome(.expired)
        }
        switch await openSession(cookies) {
        case .ok(let session):
            return ProbeOutcome(.ok, refreshed: session.cookies == cookies ? nil : session.cookies)
        case .rejected(let refreshed):
            return ProbeOutcome(.expired, refreshed: refreshed)
        case .unreachable(let message, let refreshed):
            return ProbeOutcome(.failed(message), refreshed: refreshed)
        }
    }

    enum OpenResult {
        case ok(Session)
        case rejected([String: String]?)
        case unreachable(String, [String: String]?)
    }

    /// 每天跑之前换一张新的 sessionKey：先用 accessToken，被拒了再拿 refreshToken 续。
    static func openSession(_ cookies: [String: String]) async -> OpenResult {
        if let access = cookies[keyAccess], !access.isEmpty {
            switch await trySession(cookies, access: access) {
            case .ok(let session): return .ok(session)
            case .rejected: break
            case .unreachable(let message, let refreshed):
                return .unreachable(message, refreshed)
            }
        }
        guard let refresh = cookies[keyRefresh], !refresh.isEmpty else {
            return .rejected(nil)
        }
        var tokens: [String: String]
        do {
            let json = try await renew(refreshToken: refresh)
            guard let access = JsonText.string(json, keyAccess) else {
                throw CloudError.unreachable("天翼没有返回新的登录凭据")
            }
            tokens = cookies
            tokens[keyAccess] = access
            tokens[keyRefresh] = JsonText.string(json, keyRefresh) ?? refresh
        } catch CloudError.rejected {
            return .rejected(nil)
        } catch {
            return .unreachable(error.localizedDescription, nil)
        }
        switch await trySession(tokens, access: tokens[keyAccess] ?? "") {
        case .ok(let session): return .ok(session)
        case .rejected: return .rejected(tokens)
        case .unreachable(let message, _): return .unreachable(message, tokens)
        }
    }

    private static func trySession(_ cookies: [String: String], access: String) async -> OpenResult {
        let session: [String: Any]
        do {
            session = try await sessionFor([keyAccess: access])
        } catch CloudError.rejected {
            return .rejected(nil)
        } catch {
            return .unreachable(error.localizedDescription, nil)
        }
        var next = cookies
        // 服务端可能顺手换发新 token：每次都带回去，免得手里的那张悄悄过期
        if let access = JsonText.string(session, keyAccess) { next[keyAccess] = access }
        if let refresh = JsonText.string(session, keyRefresh) { next[keyRefresh] = refresh }
        guard let sessionKey = JsonText.string(session, keySession) else {
            return .unreachable("天翼没有返回登录态", next == cookies ? nil : next)
        }
        return .ok(Session(cookies: next, sessionKey: sessionKey))
    }

    /// `refreshToken.do`：拿 refresh_token 换一对新的。
    static func renew(refreshToken: String) async throws -> [String: Any] {
        let response = try await PlatformHTTP.postForm(
            "\(auth)/api/oauth2/refreshToken.do",
            form: [
                "clientId": appId,
                "refreshToken": refreshToken,
                "grantType": "refresh_token",
                "format": "json",
            ],
            headers: authHeaders()
        )
        guard let json = response.json else {
            throw CloudError.unreachable("天翼返回了无法解析的内容")
        }
        let result = JsonText.rawString(json, "result")
        if result == nil || result == "0" {
            guard JsonText.string(json, keyAccess) != nil else {
                // 成功却没有新 token：这张 refresh_token 已经换不出东西，等于凭据作废
                throw CloudError.rejected("登录已过期")
            }
            return json
        }
        if result == "-117" { throw CloudError.rejected("登录已过期") }
        let message = JsonText.string(json, "msg") ?? "续期失败（\(result ?? "")）"
        throw CloudError.unreachable(message)
    }

    /// 换会话：参数在地址里、请求体为空，和网页端一致。
    static func sessionFor(_ params: [String: String]) async throws -> [String: Any] {
        var query = "appId=\(appId)&clientType=TELEPC&version=6.2&channelId=web_cloud.189.cn"
            + "&rand=\(Int(Date().timeIntervalSince1970 * 1000))"
        for key in params.keys.sorted() {
            query += "&\(key)=\(PlatformHTTP.formEncode(params[key] ?? ""))"
        }
        let response = try await PlatformHTTP.postForm(
            "\(api)/getSessionForPC.action?\(query)",
            form: [:],
            headers: webHeaders()
        )
        guard let json = response.json else {
            throw CloudError.unreachable("天翼返回了无法解析的内容")
        }
        if JsonText.string(json, keySession) == nil {
            let code = resCode(json)
            if let code, rejectCodes.contains(code) {
                throw CloudError.rejected("天翼没有换到登录态（\(code)）")
            }
            throw CloudError.unreachable("天翼没有换到登录态（\(code ?? "无说明")）")
        }
        return json
    }

    private static func resCode(_ json: [String: Any]) -> String? {
        guard let raw = JsonText.rawString(json, "res_code"), raw != "0" else {
            return JsonText.rawString(json, "errorCode")
        }
        return raw
    }

    /// 签到。返回（这次是不是新签的，接口自报的奖励 MB）。
    /// `isSign` 说的是**调之前**签没签过：false 表示这一下签上了。
    static func userSign(sessionKey: String) async throws -> (Bool, Int64) {
        let url = "\(web)/api/portal/mkt/userSign.action?rand=\(Int(Date().timeIntervalSince1970 * 1000))"
            + "&clientType=TELEANDROID&version=9.0.6&model=KB2000&sessionKey=\(PlatformHTTP.formEncode(sessionKey))"
        let response = try await PlatformHTTP.get(url, headers: webHeaders())
        guard let json = response.json else {
            throw CloudError.unreachable("天翼返回了无法解析的内容")
        }
        let already = flag(json["isSign"])
        guard already != nil || json["netdiskBonus"] != nil else {
            let code = JsonText.rawString(json, "errorCode")
            let message = JsonText.string(json, "errorMsg") ?? ""
            // 手机走运营商 NAT 时出口 IP 会漂，天翼拿 sessionKey 换发时的 IP 和本次请求比，
            // 对不上就直接 400。换一张 sessionKey 再来才有机会，别当成「结果看不懂」。
            if message.contains("check ip error") {
                throw CloudError.ipMismatch(Self.ipPair(message))
            }
            if let code, rejectCodes.contains(code), code != "InvalidSessionKey" {
                throw CloudError.rejected("登录已失效（\(code)）")
            }
            throw CloudError.unreachable("天翼返回了无法识别的签到结果（\(code ?? "无错误码")）")
        }
        return (already != true, JsonText.int(json, "netdiskBonus") ?? 0)
    }

    /// `check ip error - curIp=1.2.3.4, cookiesIp=5.6.7.8` → `1.2.3.4 / 5.6.7.8`
    static func ipPair(_ message: String) -> String? {
        func value(_ key: String) -> String? {
            guard let range = message.range(of: key + "=") else { return nil }
            let tail = message[range.upperBound...]
            let ip = tail.prefix { $0 != "," && $0 != " " }
            return ip.isEmpty ? nil : String(ip)
        }
        guard let cur = value("curIp"), let cookie = value("cookiesIp") else { return nil }
        return "\(cur) / \(cookie)"
    }

    /// 个人云总容量（MB）。
    static func capacityMb(sessionKey: String) async -> Int64? {
        do {
            let response = try await PlatformHTTP.get(
                "\(web)/api/portal/getUserSizeInfo.action?sessionKey=\(PlatformHTTP.formEncode(sessionKey))",
                headers: webHeaders()
            )
            let info = (response.json?["cloudCapacityInfo"] as? [String: Any]) ?? [:]
            guard let total = JsonText.int(info, "totalSize"), total > 0 else { return nil }
            return total / 1_048_576
        } catch {
            return nil
        }
    }

    /// 天翼的布尔值两种写法都见过：JSON 的 true/false 和字符串 "true"/"false"。
    static func flag(_ value: Any?) -> Bool? {
        switch value {
        case let value as Bool: return value
        case let value as NSNumber: return value.intValue != 0
        case let value as String:
            switch value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "true", "1": return true
            case "false", "0": return false
            default: return nil
            }
        default: return nil
        }
    }

    private static func webHeaders() -> [String: String] {
        ["Accept": accept, "User-Agent": ua, "Referer": "\(web)/web/main/"]
    }

    private static func authHeaders() -> [String: String] {
        ["Accept": accept, "User-Agent": ua, "Referer": auth]
    }
}

extension PlatformRunResult {
    func withRefreshed(_ cookies: [String: String]?) -> PlatformRunResult {
        var copy = self
        copy.refreshedCookies = cookies
        return copy
    }
}

// MARK: - 失败分类

extension Cloud189Driver {
    /// 异常 → 失败分类（纯逻辑，单测覆盖）。
    /// 天翼的「换 IP 就报 check ip error」是环境问题，归网络，不是登录过期。
    static func failureKind(_ error: Error) -> FailureKind {
        if let e = error as? CloudError {
            switch e {
            case .ipMismatch, .unreachable: return .network
            case .rejected: return .sessionExpired
            }
        }
        return FailureKind.from(error)
    }
}
