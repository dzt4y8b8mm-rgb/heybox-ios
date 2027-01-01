import XCTest
@testable import HeyboxCheckin

/// WorkBuddy 国际版回归：全部用上游 2.15.0 `intl_*.json` 夹具的形状做纯函数断言，不碰网络。
/// 覆盖 region 凭据隔离、国际版登录端点/请求头/回退、状态与领取解析（含 3/7/14 天奖励与已领状态）、
/// 余额 Packages 求和、续期写回 region、摘要与奖励口径、资格不适用判定。
final class WorkBuddyIntlTests: XCTestCase {

    // MARK: - 上游夹具（与 app/src/test/resources/fixtures/workbuddy/intl_*.json 一致）

    private let intlLoginState = #"{"code":0,"msg":"OK","requestId":"req-intl-login-state","data":{"state":"intl-state-001","authUrl":"https://www.workbuddy.ai/login?platform=workbuddy-ai&state=intl-state-001"}}"#
    private let intlLoginToken = #"{"code":0,"msg":"OK","requestId":"req-intl-login-token","data":{"accessToken":"test-intl-access-token","refreshToken":"test-intl-refresh-token","domain":"www.workbuddy.ai","expiresIn":3600}}"#
    private let intlLoginAccount = #"{"code":0,"msg":"OK","requestId":"req-intl-login-account","data":{"uid":"intl-uid-001","nickname":"Intl User"}}"#
    private let intlRefreshOK = #"{"code":0,"msg":"OK","requestId":"req-intl-refresh","data":{"accessToken":"new-intl-access-token","refreshToken":"new-intl-refresh-token","expiresIn":3600,"domain":"www.workbuddy.ai"}}"#
    private let intlStatusUnsigned = #"{"code":0,"msg":"OK","requestId":"req-intl-status-unsigned","data":{"active":true,"today_checked_in":false,"daily_credit":25,"today_credit":25,"total_credits":0,"cumulative_days":2,"streak_days":2,"checkin_dates":["2026-12-30"],"start_time":"2026-12-10 00:00:00","end_time":"2026-12-31 23:59:59","milestones":[{"days":3,"type":"cumulative","credit":50,"claimed":false},{"days":7,"type":"cumulative","credit":50,"claimed":false},{"days":14,"type":"cumulative","credit":100,"claimed":false}],"bonus_credit":0,"tomorrow_credit":0}}"#
    private let intlStatusSigned = #"{"code":0,"msg":"OK","requestId":"req-intl-status-signed","data":{"active":true,"today_checked_in":true,"daily_credit":25,"today_credit":75,"total_credits":0,"cumulative_days":3,"streak_days":3,"bonus_credit":50,"tomorrow_credit":25}}"#
    private let intlStatusNoActivity = #"{"code":1003,"msg":"活动未开","requestId":"req-intl-status-inactive","data":null}"#
    private let intlClaimBonus = #"{"code":0,"msg":"OK","requestId":"req-intl-claim-bonus","data":{"credit":75,"daily_credit":25,"bonus_credit":50,"streak_days":3,"cumulative_days":3,"is_streak_day":false,"server_time":"2026-12-21 11:42:27","tomorrow_credit":25}}"#
    private let intlClaimOK = #"{"code":0,"msg":"OK","requestId":"req-intl-claim-ok","data":{"credit":25,"daily_credit":25,"bonus_credit":0,"streak_days":1,"cumulative_days":1,"is_streak_day":false,"server_time":"2026-12-21 11:42:27","tomorrow_credit":25}}"#
    private let intlClaimAlready = #"{"code":1001,"msg":"今天已签到，请明天再来","requestId":"req-intl-claim-already","data":null}"#
    private let intlBalanceSummary = #"{"code":0,"msg":"OK","requestId":"req-intl-balance","data":{"Packages":[{"CycleRemainCapacityPrecise":"12.9"},{"CycleRemainCapacityPrecise":"7"}]}}"#

    // MARK: - 工具

    private func json(_ raw: String) -> [String: Any] {
        (try! JSONSerialization.jsonObject(with: Data(raw.utf8))) as! [String: Any]
    }

    private func data(_ raw: String) -> [String: Any] {
        (json(raw)["data"] as? [String: Any]) ?? [:]
    }

    private func base64url(_ object: [String: Any]) -> String {
        let payload = try! JSONSerialization.data(withJSONObject: object)
        return payload.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private func jwt(_ payload: [String: Any]) -> String {
        "\(base64url(["alg": "HS256", "typ": "JWT"])).\(base64url(payload)).sig"
    }

    private func intlCreds(extra: [String: String] = [:]) -> [String: String] {
        var creds = [
            WorkBuddyDriver.keyAccess: "test-intl-access-token",
            WorkBuddyDriver.keyRefresh: "test-intl-refresh-token",
            WorkBuddyDriver.keyUID: "test-intl-uid-001",
            WorkBuddyDriver.keyDomain: "www.workbuddy.ai",
            WorkBuddyDriver.keyRegion: "intl",
            WorkBuddyDriver.keyNickname: "Intl User",
        ]
        creds.merge(extra) { _, new in new }
        return creds
    }

    private func cnCreds(extra: [String: String] = [:]) -> [String: String] {
        var creds = [
            WorkBuddyDriver.keyAccess: "cn-access-token",
            WorkBuddyDriver.keyRefresh: "cn-refresh-token",
            WorkBuddyDriver.keyUID: "test-uid-001",
            WorkBuddyDriver.keyDomain: "www.workbuddy.cn",
            WorkBuddyDriver.keyNickname: "国内用户",
        ]
        creds.merge(extra) { _, new in new }
        return creds
    }

    private func tokenFromIntlFixture() -> WorkBuddyDriver.LoginToken {
        let body = data(intlLoginToken)
        return WorkBuddyDriver.LoginToken(
            accessToken: body["accessToken"] as! String,
            refreshToken: body["refreshToken"] as! String,
            domain: body["domain"] as! String,
            expiresIn: (body["expiresIn"] as? NSNumber)?.int64Value
        )
    }

    // MARK: - region 与账号隔离

    func testRegionOfKeepsLegacyDomesticAccountAndSeparatesIntl() {
        let legacy = [
            WorkBuddyDriver.keyAccess: jwt(["sub": "test-uid-001"]),
            WorkBuddyDriver.keyDomain: "www.workbuddy.cn",
        ]
        XCTAssertEqual(WorkBuddyDriver.regionOf(legacy), .cn)
        XCTAssertEqual(WorkBuddyDriver.accountIdOf(legacy), "test-uid-001")
        XCTAssertEqual(WorkBuddyDriver.accountIdOf([WorkBuddyDriver.keyAccess: jwt(["sub": "u"])]), "u")

        XCTAssertEqual(WorkBuddyDriver.regionOf(intlCreds()), .intl)
        XCTAssertEqual(WorkBuddyDriver.accountIdOf(intlCreds()), "intl:test-intl-uid-001")
        XCTAssertEqual(WorkBuddyDriver.accountIdOf([WorkBuddyDriver.keyUID: "u1", WorkBuddyDriver.keyRegion: "intl"]), "intl:u1")
        // 老账号即使域名缺失/异常，只要没有显式 intl 就保持国内版。
        XCTAssertEqual(WorkBuddyDriver.regionOf([WorkBuddyDriver.keyUID: "u1", WorkBuddyDriver.keyDomain: "example.com"]), .cn)
        // 显式 region=cn 优先级高于域名，不会被误判成国际版而串号。
        XCTAssertEqual(WorkBuddyDriver.regionOf([
            WorkBuddyDriver.keyUID: "u1",
            WorkBuddyDriver.keyDomain: "www.workbuddy.ai",
            WorkBuddyDriver.keyRegion: "cn",
        ]), .cn)
        XCTAssertEqual(WorkBuddyDriver.accountIdOf([
            WorkBuddyDriver.keyUID: "u1",
            WorkBuddyDriver.keyDomain: "www.workbuddy.ai",
            WorkBuddyDriver.keyRegion: "cn",
        ]), "u1")
        // 没有 region 字段的旧国际凭据按 workbuddy.ai 域名推断，账号仍加 intl 前缀隔离。
        XCTAssertEqual(WorkBuddyDriver.regionOf([
            WorkBuddyDriver.keyUID: "u2",
            WorkBuddyDriver.keyDomain: "www.workbuddy.ai",
        ]), .intl)
        XCTAssertEqual(WorkBuddyDriver.accountIdOf([
            WorkBuddyDriver.keyUID: "u2",
            WorkBuddyDriver.keyDomain: "www.workbuddy.ai",
        ]), "intl:u2")

        XCTAssertEqual(WorkBuddyDriver.Region.fromKey("INTL"), .intl)
        XCTAssertEqual(WorkBuddyDriver.Region.fromKey(" intl "), .intl)
        XCTAssertEqual(WorkBuddyDriver.Region.fromKey("cn"), .cn)
        XCTAssertEqual(WorkBuddyDriver.Region.fromKey("global"), .cn)
        XCTAssertEqual(WorkBuddyDriver.Region.fromKey(nil), .cn)
        XCTAssertEqual(WorkBuddyDriver.Region.intl.key, "intl")
        XCTAssertEqual(WorkBuddyDriver.Region.cn.key, "cn")
    }

    func testProfileUsesPrefixedAccountIdForIntlOnly() {
        let token = jwt(["sub": "u1", "nickname": "Intl User"])
        let intl = WorkBuddyDriver.profile([
            WorkBuddyDriver.keyAccess: token,
            WorkBuddyDriver.keyRegion: "intl",
            WorkBuddyDriver.keyUID: "u1",
        ])
        XCTAssertEqual(intl?.uid, "intl:u1")
        XCTAssertEqual(intl?.name, "Intl User")
        let cn = WorkBuddyDriver.profile([WorkBuddyDriver.keyAccess: token, WorkBuddyDriver.keyUID: "u1"])
        XCTAssertEqual(cn?.uid, "u1")
    }

    // MARK: - 登录：国内/国际分流与回退

    func testIntlLoginURLsAndHeadersNeverTouchDomesticHosts() {
        XCTAssertEqual(
            WorkBuddyDriver.loginStartURL(region: .intl),
            "https://www.workbuddy.ai/v2/plugin/auth/state?platform=workbuddy-ai"
        )
        XCTAssertEqual(
            WorkBuddyDriver.loginTokenURL(region: .intl, state: "intl-state-001"),
            "https://www.workbuddy.ai/v2/plugin/auth/token?state=intl-state-001"
        )
        // 夹具里的 authUrl 与按 region 拼出来的兜底链接一致。
        let stateData = data(intlLoginState)
        XCTAssertEqual(
            WorkBuddyDriver.loginFallbackURL(region: .intl, state: stateData["state"] as! String),
            stateData["authUrl"] as! String
        )
        // 兜底链接必须走 encodeState：state 含 &、+、%、# 时不能截断或串参。
        let trickyState = "a&b+c%d#e"
        XCTAssertEqual(
            WorkBuddyDriver.loginFallbackURL(region: .intl, state: trickyState),
            "https://www.workbuddy.ai/login?platform=workbuddy-ai&state=\(WorkBuddyDriver.encodeState(trickyState))"
        )
        XCTAssertEqual(
            WorkBuddyDriver.loginFallbackURL(region: .intl, state: trickyState),
            "https://www.workbuddy.ai/login?platform=workbuddy-ai&state=a%26b%2Bc%25d%23e"
        )
        XCTAssertEqual(
            WorkBuddyDriver.loginAccountURLs(region: .intl, state: "intl-state-001"),
            [
                "https://www.workbuddy.ai/v2/plugin/login/account?state=intl-state-001",
                "https://www.workbuddy.ai/v2/plugin/account?state=intl-state-001",
            ]
        )
        XCTAssertTrue(WorkBuddyDriver.loginAccountURLs(region: .intl, state: "s").allSatisfy {
            !$0.contains("codebuddy.cn") && !$0.contains("workbuddy.cn") && $0.hasPrefix("https://www.workbuddy.ai/")
        })

        // 国内版保持原有路径，不因国际版改动而回归。
        XCTAssertEqual(
            WorkBuddyDriver.loginStartURL(region: .cn),
            "https://www.codebuddy.cn/v2/plugin/auth/state?platform=workbuddy"
        )
        XCTAssertEqual(
            WorkBuddyDriver.loginTokenURL(region: .cn, state: "s"),
            "https://www.codebuddy.cn/v2/plugin/auth/token?state=s"
        )
        XCTAssertEqual(
            WorkBuddyDriver.loginAccountURLs(region: .cn, state: "s"),
            ["https://www.codebuddy.cn/v2/plugin/login/account?state=s"]
        )

        let intlHeaders = WorkBuddyDriver.oauthHeaders(.intl)
        XCTAssertEqual(intlHeaders["Origin"], "https://www.workbuddy.ai")
        XCTAssertEqual(intlHeaders["Referer"], "https://www.workbuddy.ai/")
        XCTAssertEqual(intlHeaders["X-Domain"], "www.workbuddy.ai")
        XCTAssertEqual(intlHeaders["X-No-Authorization"], "true")
        XCTAssertEqual(intlHeaders["X-No-User-Id"], "true")
        XCTAssertEqual(intlHeaders["X-No-Enterprise-Id"], "true")
        XCTAssertEqual(intlHeaders["X-No-Department-Info"], "true")
        XCTAssertEqual(intlHeaders["User-Agent"], WorkBuddyDriver.oauthUA)

        let cnHeaders = WorkBuddyDriver.oauthHeaders(.cn)
        XCTAssertEqual(cnHeaders["Origin"], "https://www.codebuddy.cn")
        XCTAssertEqual(cnHeaders["Referer"], "https://www.codebuddy.cn/")
        XCTAssertNil(cnHeaders["X-Domain"])
        XCTAssertNil(cnHeaders["X-No-Authorization"])

        let accountHeaders = WorkBuddyDriver.loginAccountHeaders(region: .intl, tokenDomain: "", access: "tok")
        XCTAssertEqual(accountHeaders["Authorization"], "Bearer tok")
        XCTAssertEqual(accountHeaders["X-Domain"], "www.workbuddy.ai")
        XCTAssertEqual(accountHeaders["X-No-Authorization"], "true")
        let explicitDomain = WorkBuddyDriver.loginAccountHeaders(region: .intl, tokenDomain: "tenant.workbuddy.ai", access: "tok")
        XCTAssertEqual(explicitDomain["X-Domain"], "tenant.workbuddy.ai")
        let cnAccountHeaders = WorkBuddyDriver.loginAccountHeaders(region: .cn, tokenDomain: "", access: "tok")
        XCTAssertNil(cnAccountHeaders["X-Domain"])
        XCTAssertNil(cnAccountHeaders["X-No-Authorization"])
    }

    func testBuildCredentialsFromIntlLoginFixtures() {
        let token = tokenFromIntlFixture()
        let result = WorkBuddyDriver.buildCredentials(
            token: token,
            region: .intl,
            accountData: data(intlLoginAccount)
        )
        XCTAssertEqual(result?.accountId, "intl:intl-uid-001")
        XCTAssertEqual(result?.name, "Intl User")
        XCTAssertEqual(result?.cookies[WorkBuddyDriver.keyRegion], "intl")
        XCTAssertEqual(result?.cookies[WorkBuddyDriver.keyDomain], "www.workbuddy.ai")
        XCTAssertEqual(result?.cookies[WorkBuddyDriver.keyUID], "intl-uid-001")
        XCTAssertEqual(result?.cookies[WorkBuddyDriver.keyAccess], "test-intl-access-token")
        XCTAssertEqual(result?.cookies[WorkBuddyDriver.keyRefresh], "test-intl-refresh-token")
        XCTAssertEqual(result?.cookies[WorkBuddyDriver.keyNickname], "Intl User")
    }

    func testBuildCredentialsIntlFallsBackToJWTAndIntlDomain() {
        let access = jwt(["sub": "jwt-intl-uid", "iss": "https://www.workbuddy.ai", "nickname": "JWT Intl"])
        let token = WorkBuddyDriver.LoginToken(accessToken: access, refreshToken: "r", domain: "", expiresIn: 3600)
        // 账号接口失败（accountData=nil）时退回 JWT 的 sub / iss，并且国际版默认域名兜底 www.workbuddy.ai。
        let fallback = WorkBuddyDriver.buildCredentials(token: token, region: .intl, accountData: nil)
        XCTAssertEqual(fallback?.accountId, "intl:jwt-intl-uid")
        XCTAssertEqual(fallback?.name, "JWT Intl")
        XCTAssertEqual(fallback?.cookies[WorkBuddyDriver.keyRegion], "intl")
        XCTAssertEqual(fallback?.cookies[WorkBuddyDriver.keyDomain], "www.workbuddy.ai")

        let bare = WorkBuddyDriver.LoginToken(accessToken: jwt(["sub": "jwt-only"]), refreshToken: "", domain: "", expiresIn: nil)
        let bareBuilt = WorkBuddyDriver.buildCredentials(token: bare, region: .intl, accountData: nil)
        XCTAssertEqual(bareBuilt?.accountId, "intl:jwt-only")
        XCTAssertEqual(bareBuilt?.cookies[WorkBuddyDriver.keyDomain], "www.workbuddy.ai")
        XCTAssertEqual(bareBuilt?.cookies[WorkBuddyDriver.keyRegion], "intl")

        // 国内版保持原口径：不加 intl 前缀，按 iss 推国内域名。
        let cnAccess = jwt(["sub": "cn-uid", "iss": "https://www.workbuddy.cn"])
        let cnToken = WorkBuddyDriver.LoginToken(accessToken: cnAccess, refreshToken: "r2", domain: "", expiresIn: 3600)
        let cn = WorkBuddyDriver.buildCredentials(token: cnToken, region: .cn, accountData: nil)
        XCTAssertEqual(cn?.accountId, "cn-uid")
        XCTAssertEqual(cn?.cookies[WorkBuddyDriver.keyRegion], "cn")
        XCTAssertEqual(cn?.cookies[WorkBuddyDriver.keyDomain], "www.workbuddy.cn")

        // 账号接口返回了 uid 就优先用接口给的，不被 JWT 覆盖。
        let preferred = WorkBuddyDriver.buildCredentials(
            token: bare,
            region: .intl,
            accountData: ["uid": "api-uid", "name": "API User"]
        )
        XCTAssertEqual(preferred?.accountId, "intl:api-uid")
        XCTAssertEqual(preferred?.name, "API User")
    }

    // MARK: - 请求主机与请求头

    func testBillingBaseAndHeadersByRegion() {
        XCTAssertEqual(WorkBuddyDriver.billingBase(intlCreds()), "https://www.workbuddy.ai")
        XCTAssertEqual(WorkBuddyDriver.billingBase(intlCreds(extra: [WorkBuddyDriver.keyDomain: ""])), "https://www.workbuddy.ai")
        XCTAssertEqual(WorkBuddyDriver.billingBase(intlCreds(extra: [WorkBuddyDriver.keyDomain: "workbuddy.ai"])), "https://www.workbuddy.ai")
        XCTAssertEqual(WorkBuddyDriver.billingBase(intlCreds(extra: [WorkBuddyDriver.keyDomain: "enterprise.workbuddy.ai/"])), "https://enterprise.workbuddy.ai")
        XCTAssertEqual(WorkBuddyDriver.billingBase(intlCreds(extra: [WorkBuddyDriver.keyDomain: "https://ent.example.com/"])), "https://ent.example.com")
        // Bearer 不能走明文 http：国际版自定义域名 http:// 自动升级为 https://。
        XCTAssertEqual(WorkBuddyDriver.billingBase(intlCreds(extra: [WorkBuddyDriver.keyDomain: "http://ent.example.com"])), "https://ent.example.com")
        XCTAssertEqual(WorkBuddyDriver.billingBase(intlCreds(extra: [WorkBuddyDriver.keyDomain: "ent.example.com"])), "https://ent.example.com")
        // 国内版主机口径不变。
        XCTAssertEqual(WorkBuddyDriver.billingBase(cnCreds()), "https://www.workbuddy.cn")
        XCTAssertEqual(WorkBuddyDriver.billingBase([WorkBuddyDriver.keyAccess: "x"]), "https://www.codebuddy.cn")

        let requestID = "0123456789abcdef0123456789abcdef"
        let intlHeaders = WorkBuddyDriver.billingHeaders(intlCreds(), base: "https://www.workbuddy.ai", requestId: requestID)
        XCTAssertEqual(intlHeaders["Authorization"], "Bearer test-intl-access-token")
        XCTAssertEqual(intlHeaders["Accept-Language"], "en-US,en;q=0.9")
        XCTAssertEqual(intlHeaders["User-Agent"], "WorkBuddyAI/5.12.5 workbuddy-ai/5.12.5 Chrome/138.0.7204.251 Electron/37.10.3")
        XCTAssertEqual(intlHeaders["X-Client-Version"], "5.12.5")
        XCTAssertEqual(intlHeaders["X-Client-Platform"], "windows")
        XCTAssertEqual(intlHeaders["X-Client-Product"], "workbuddy-ai")
        XCTAssertEqual(intlHeaders["X-Request-ID"], requestID)
        XCTAssertEqual(intlHeaders["X-Request-ID"]?.count, 32)
        XCTAssertEqual(intlHeaders["X-User-Id"], "test-intl-uid-001")
        XCTAssertEqual(intlHeaders["X-Domain"], "www.workbuddy.ai")
        XCTAssertEqual(intlHeaders["Origin"], "https://www.workbuddy.ai")
        XCTAssertEqual(intlHeaders["Referer"], "https://www.workbuddy.ai/")
        XCTAssertEqual(intlHeaders["X-Machine-ID"], WorkBuddyDriver.stableId("machine", "test-intl-uid-001"))
        XCTAssertNil(intlHeaders["Cookie"])
        XCTAssertNil(intlHeaders["X-Device-Token"])
        let generated = WorkBuddyDriver.billingHeaders(intlCreds(), base: "https://www.workbuddy.ai")
        XCTAssertEqual(generated["X-Request-ID"]?.count, 32)
        XCTAssertFalse((generated["X-Request-ID"] ?? "").contains("-"))

        // 国际版域名缺省 / 裸域名时请求头统一规范成 www.workbuddy.ai。
        let bareDomain = WorkBuddyDriver.billingHeaders(
            intlCreds(extra: [WorkBuddyDriver.keyDomain: "workbuddy.ai"]),
            base: "https://www.workbuddy.ai"
        )
        XCTAssertEqual(bareDomain["X-Domain"], "www.workbuddy.ai")
        let emptyDomain = WorkBuddyDriver.billingHeaders(
            intlCreds(extra: [WorkBuddyDriver.keyDomain: ""]),
            base: "https://www.workbuddy.ai"
        )
        XCTAssertEqual(emptyDomain["X-Domain"], "www.workbuddy.ai")
        let enterprise = WorkBuddyDriver.billingHeaders(
            intlCreds(extra: [WorkBuddyDriver.keyEnterprise: "ent-1"]),
            base: "https://www.workbuddy.ai"
        )
        XCTAssertEqual(enterprise["X-Enterprise-Id"], "ent-1")
        XCTAssertEqual(enterprise["X-Tenant-Id"], "ent-1")

        // 国内版不要带上国际版才有的客户端头。
        let cnHeaders = WorkBuddyDriver.billingHeaders(cnCreds(), base: "https://www.workbuddy.cn")
        XCTAssertEqual(cnHeaders["Accept-Language"], "zh-CN")
        XCTAssertEqual(cnHeaders["User-Agent"], "WorkBuddy/5.11.3")
        XCTAssertEqual(cnHeaders["X-Domain"], "www.workbuddy.cn")
        XCTAssertNil(cnHeaders["X-Client-Version"])
        XCTAssertNil(cnHeaders["X-Client-Platform"])
        XCTAssertNil(cnHeaders["X-Client-Product"])
        XCTAssertNil(cnHeaders["X-Request-ID"])
    }

    func testRefreshUsesIntlHostAndWritesRegionBack() {
        XCTAssertEqual(
            WorkBuddyDriver.refreshURL(intlCreds()),
            "https://www.workbuddy.ai/v2/plugin/auth/token/refresh"
        )
        XCTAssertEqual(
            WorkBuddyDriver.refreshURL(cnCreds()),
            "https://copilot.tencent.com/v2/plugin/auth/token/refresh"
        )

        let intlHeaders = WorkBuddyDriver.refreshHeaders(intlCreds())
        XCTAssertEqual(intlHeaders["X-Refresh-Token"], "test-intl-refresh-token")
        XCTAssertEqual(intlHeaders["X-Domain"], "www.workbuddy.ai")
        XCTAssertEqual(intlHeaders["User-Agent"], WorkBuddyDriver.intlUA)
        XCTAssertEqual(intlHeaders["Origin"], "https://www.workbuddy.ai")
        XCTAssertEqual(intlHeaders["Referer"], "https://www.workbuddy.ai/")
        XCTAssertEqual(intlHeaders["X-Request-ID"]?.count, 32)
        XCTAssertEqual(intlHeaders["Authorization"], "Bearer test-intl-access-token")
        XCTAssertEqual(intlHeaders["X-User-Id"], "test-intl-uid-001")

        // 国际版空域名 / 裸域名续期都规范到 www.workbuddy.ai，不能串回国内主机。
        XCTAssertEqual(WorkBuddyDriver.refreshDomain(intlCreds(extra: [WorkBuddyDriver.keyDomain: ""])), "www.workbuddy.ai")
        XCTAssertEqual(WorkBuddyDriver.refreshDomain(intlCreds(extra: [WorkBuddyDriver.keyDomain: "workbuddy.ai"])), "www.workbuddy.ai")
        XCTAssertEqual(WorkBuddyDriver.refreshDomain(cnCreds(extra: [WorkBuddyDriver.keyDomain: ""])), "www.workbuddy.cn")
        let cnHeaders = WorkBuddyDriver.refreshHeaders(cnCreds())
        XCTAssertEqual(cnHeaders["User-Agent"], WorkBuddyDriver.billingUA)
        XCTAssertEqual(cnHeaders["Origin"], "https://www.codebuddy.cn")

        // 模拟 intl_refresh_ok.json 回包：新令牌写回，region 仍是 intl，域名按响应更新。
        let body = data(intlRefreshOK)
        let merged = WorkBuddyDriver.mergedCredentials(
            intlCreds(),
            access: body["accessToken"] as! String,
            refresh: body["refreshToken"] as! String,
            domain: body["domain"] as? String
        )
        XCTAssertEqual(merged[WorkBuddyDriver.keyAccess], "new-intl-access-token")
        XCTAssertEqual(merged[WorkBuddyDriver.keyRefresh], "new-intl-refresh-token")
        XCTAssertEqual(merged[WorkBuddyDriver.keyRegion], "intl")
        XCTAssertEqual(merged[WorkBuddyDriver.keyDomain], "www.workbuddy.ai")
        // 回包没带 domain 时保留原域名，并继续显式写 region。
        let noDomain = WorkBuddyDriver.mergedCredentials(
            intlCreds(),
            access: "a2",
            refresh: "r2",
            domain: ""
        )
        XCTAssertEqual(noDomain[WorkBuddyDriver.keyRegion], "intl")
        XCTAssertEqual(noDomain[WorkBuddyDriver.keyDomain], "www.workbuddy.ai")
        // 没有显式 region 的旧国际凭据续期后补上 intl。
        let inferred = WorkBuddyDriver.mergedCredentials(
            [
                WorkBuddyDriver.keyUID: "u",
                WorkBuddyDriver.keyDomain: "www.workbuddy.ai",
            ],
            access: "a",
            refresh: "r",
            domain: nil
        )
        XCTAssertEqual(inferred[WorkBuddyDriver.keyRegion], "intl")
        let cnMerged = WorkBuddyDriver.mergedCredentials(cnCreds(), access: "a", refresh: "r", domain: nil)
        XCTAssertEqual(cnMerged[WorkBuddyDriver.keyRegion], "cn")
    }

    // MARK: - 路径回退顺序

    func testStatusAndClaimPathFallbacks() {
        XCTAssertEqual(WorkBuddyDriver.statusPaths(.intl), [
            "/v2/billing/meter/checkin-activity-status",
            "/billing/meter/checkin-activity-status",
            "/v2/billing/meter/checkin-status",
            "/billing/meter/checkin-status",
        ])
        XCTAssertEqual(WorkBuddyDriver.statusPaths(.cn), [
            "/v2/billing/meter/checkin-activity-status",
            "/v2/billing/meter/checkin-status",
        ])
        XCTAssertEqual(WorkBuddyDriver.claimPaths(.intl), [
            "/v2/billing/meter/daily-checkin",
            "/billing/meter/daily-checkin",
        ])
        XCTAssertEqual(WorkBuddyDriver.claimPaths(.cn), ["/v2/billing/meter/daily-checkin"])
        XCTAssertEqual(
            WorkBuddyDriver.billingBase(intlCreds()) + WorkBuddyDriver.statusPaths(.intl)[0],
            "https://www.workbuddy.ai/v2/billing/meter/checkin-activity-status"
        )
        XCTAssertEqual(
            WorkBuddyDriver.billingBase(intlCreds()) + WorkBuddyDriver.claimPaths(.intl)[1],
            "https://www.workbuddy.ai/billing/meter/daily-checkin"
        )
    }

    // MARK: - 状态解析（含 3/7/14 天奖励与已领状态）

    func testIntlStatusUnsignedFixtureParsesMonthlyRewardsAndMilestones() throws {
        let status = try WorkBuddyDriver.statusFromResponse(
            status: 200,
            json: json(intlStatusUnsigned),
            region: .intl
        )
        guard case .active(let info) = status else {
            return XCTFail("国际版未签状态应解析为 active，实际 \(status)")
        }
        XCTAssertFalse(info.checkedIn)
        XCTAssertEqual(info.streak, 2)
        XCTAssertEqual(info.todayCredit, 25)
        XCTAssertEqual(info.cumulativeDays, 2)
        XCTAssertNil(info.bonusCredit)
        XCTAssertEqual(info.milestones, [
            WorkBuddyDriver.Milestone(days: 3, credit: 50, claimed: false),
            WorkBuddyDriver.Milestone(days: 7, credit: 50, claimed: false),
            WorkBuddyDriver.Milestone(days: 14, credit: 100, claimed: false),
        ])
        XCTAssertEqual(
            WorkBuddyDriver.milestonesText(info.milestones),
            "3天 +50 未领 · 7天 +50 未领 · 14天 +100 未领"
        )
    }

    func testIntlStatusSignedFixtureAndClaimedMilestoneStatus() throws {
        let signed = try WorkBuddyDriver.statusFromResponse(
            status: 200,
            json: json(intlStatusSigned),
            region: .intl
        )
        guard case .active(let info) = signed else {
            return XCTFail("国际版已签状态应解析为 active，实际 \(signed)")
        }
        XCTAssertTrue(info.checkedIn)
        XCTAssertEqual(info.streak, 3)
        XCTAssertEqual(info.todayCredit, 75)
        XCTAssertEqual(info.cumulativeDays, 3)
        XCTAssertEqual(info.bonusCredit, 50)
        XCTAssertTrue(info.milestones.isEmpty)

        // 已领状态：同一组 3/7/14 天节点里，已领取的标「已领」、未领取的标「未领」。
        let milestones = WorkBuddyDriver.parseMilestones([
            ["days": 14, "credit": 100, "claimed": false],
            ["days": 3, "credit": 50, "claimed": true],
            ["days": 7, "credit": 50, "claimed": true],
            ["days": 0, "credit": 10, "claimed": true],
            ["bad": "x"],
        ])
        XCTAssertEqual(milestones.map(\.days), [3, 7, 14])
        XCTAssertEqual(milestones.map(\.claimed), [true, true, false])
        XCTAssertEqual(
            WorkBuddyDriver.milestonesText(milestones),
            "3天 +50 已领 · 7天 +50 已领 · 14天 +100 未领"
        )
    }

    func testIntlNoActivityStatusFixtureAndKnownCodes() throws {
        let noActivity = try WorkBuddyDriver.statusFromResponse(
            status: 200,
            json: json(intlStatusNoActivity),
            region: .intl
        )
        guard case .noActivity(let message) = noActivity else {
            return XCTFail("国际版 code 1003 应判无活动，实际 \(noActivity)")
        }
        XCTAssertEqual(message, "活动未开")

        for code in [10002, 1003, 12302] {
            let env = WorkBuddyDriver.envelope(["code": code, "msg": "活动未开"], status: 200)
            XCTAssertTrue(WorkBuddyDriver.isNoActivity(env), "code \(code)")
            let result = try WorkBuddyDriver.statusFromResponse(status: 200, json: ["code": code, "msg": "活动未开"])
            guard case .noActivity = result else { return XCTFail("code \(code) 应判无活动") }
        }
        // 其它业务码不是无活动，必须按失败抛出，不能静默跳过。
        let processing = WorkBuddyDriver.envelope(["code": 10001, "msg": "请求处理中"], status: 200)
        XCTAssertFalse(WorkBuddyDriver.isNoActivity(processing))
    }

    func testIntlStatusRiskChannelAndEnterpriseBranches() {
        // 11140 风控：限流失败，文案写清风控。
        XCTAssertThrowsError(try WorkBuddyDriver.statusFromResponse(
            status: 200,
            json: ["code": 11140, "msg": "risk"],
            region: .intl
        )) { error in
            XCTAssertEqual(WorkBuddyDriver.failureKind(error), .rateLimited)
            XCTAssertTrue(error.localizedDescription.contains("风控"))
        }
        // 渠道校验 11-128：未知错误，文案保留错误码。
        XCTAssertThrowsError(try WorkBuddyDriver.statusFromResponse(
            status: 200,
            json: ["code": 500, "msg": "channel 11-128 denied"],
            region: .intl
        )) { error in
            XCTAssertEqual(WorkBuddyDriver.failureKind(error), .unknown)
            XCTAssertTrue(error.localizedDescription.contains("11-128"))
        }
        // 企业账号不支持个人签到：返回 enterprise，界面按不适用处理，不算失败。
        let enterprise = try? WorkBuddyDriver.statusFromResponse(
            status: 400,
            json: ["code": 10001, "msg": "企业账号不支持个人签到"],
            region: .intl
        )
        guard let enterprise, case .enterprise(let message) = enterprise else {
            return XCTFail("企业账号应判 enterprise，实际 \(String(describing: enterprise))")
        }
        XCTAssertEqual(message, "企业账号不支持个人签到")

        // HTTP 403 的企业拒绝文案：先判 enterprise，不能当成登录过期。
        let enterprise403 = try? WorkBuddyDriver.statusFromResponse(
            status: 403,
            json: ["code": 403, "msg": "企业账号不支持个人签到"],
            region: .intl
        )
        guard let enterprise403, case .enterprise(let message403) = enterprise403 else {
            return XCTFail("403 企业拒绝应判 enterprise，实际 \(String(describing: enterprise403))")
        }
        XCTAssertEqual(message403, "企业账号不支持个人签到")
        let english403 = try? WorkBuddyDriver.statusFromResponse(
            status: 403,
            json: ["error": "personal user is not allowed"],
            region: .intl
        )
        guard let english403, case .enterprise = english403 else {
            return XCTFail("403 personal user 应判 enterprise，实际 \(String(describing: english403))")
        }
        // 普通 403 仍判登录过期。
        XCTAssertThrowsError(try WorkBuddyDriver.statusFromResponse(
            status: 403,
            json: ["code": 403, "msg": "forbidden"],
            region: .intl
        )) { error in
            XCTAssertEqual(WorkBuddyDriver.failureKind(error), .sessionExpired)
        }
    }

    func testIntlStatusAuthRateLimitAndServerErrors() {
        XCTAssertThrowsError(try WorkBuddyDriver.statusFromResponse(status: 401, json: nil, region: .intl)) { error in
            XCTAssertEqual(WorkBuddyDriver.failureKind(error), .sessionExpired)
        }
        XCTAssertThrowsError(try WorkBuddyDriver.statusFromResponse(status: 429, json: nil, region: .intl)) { error in
            XCTAssertEqual(WorkBuddyDriver.failureKind(error), .rateLimited)
        }
        XCTAssertThrowsError(try WorkBuddyDriver.statusFromResponse(status: 503, json: nil, region: .intl)) { error in
            XCTAssertEqual(WorkBuddyDriver.failureKind(error), .serverChanged)
        }
        // 断网/未知不是登录过期也不是不适用。
        XCTAssertEqual(WorkBuddyDriver.failureKind(URLError(.notConnectedToInternet)), .network)
    }

    // MARK: - 领取解析

    func testIntlClaimBonusFixtureAndSummaryComposition() throws {
        let status = try WorkBuddyDriver.statusFromResponse(
            status: 200,
            json: json(intlStatusUnsigned),
            region: .intl
        )
        guard case .active(let info) = status else { return XCTFail("未签状态应为 active") }
        let claim = try WorkBuddyDriver.claimFromResponse(
            status: 200,
            json: json(intlClaimBonus),
            region: .intl
        )
        guard case .claimed(let credit, let streak, let delayed, let bonus, let cumulative) = claim else {
            return XCTFail("国际版签到奖励回执应解析为 claimed，实际 \(claim)")
        }
        XCTAssertEqual(credit, 75)
        XCTAssertEqual(streak, 3)
        XCTAssertFalse(delayed)
        XCTAssertEqual(bonus, 50)
        XCTAssertEqual(cumulative, 3)

        let balance = WorkBuddyDriver.balanceFromSummaryData(data(intlBalanceSummary))
        XCTAssertEqual(balance, 19)

        let rewards = WorkBuddyDriver.rewardMap(
            region: .intl,
            signed: true,
            todayCredit: credit,
            streak: streak,
            cumulativeDays: cumulative,
            bonusCredit: bonus
        )
        XCTAssertEqual(rewards["signed"], 1)
        XCTAssertEqual(rewards["credit"], 75)
        XCTAssertEqual(rewards["month_days"], 3)
        XCTAssertEqual(rewards["bonus"], 50)
        XCTAssertNil(rewards["days"])
        XCTAssertNil(rewards["growth"])

        let summary = WorkBuddyDriver.dailySummary(
            region: .intl,
            skipped: false,
            enterprise: false,
            claimed: true,
            delayed: delayed,
            todayCredit: credit,
            streak: streak,
            cumulativeDays: cumulative,
            bonusCredit: bonus,
            balance: balance
        )
        XCTAssertEqual(
            summary,
            "WorkBuddy 签到成功 · +75 积分（含月度奖励 +50） · 本月累计 3 天 · 积分余额 19"
        )
        XCTAssertEqual(WorkBuddyDriver.milestonesText(info.milestones), "3天 +50 未领 · 7天 +50 未领 · 14天 +100 未领")
    }

    func testIntlClaimBonusTriggersMilestoneReloadAndLocalClaimedFallback() throws {
        let status = try WorkBuddyDriver.statusFromResponse(
            status: 200,
            json: json(intlStatusUnsigned),
            region: .intl
        )
        guard case .active(let before) = status else { return XCTFail("未签状态应为 active") }
        XCTAssertEqual(before.milestones.map(\.claimed), [false, false, false])

        let claim = try WorkBuddyDriver.claimFromResponse(
            status: 200,
            json: json(intlClaimBonus),
            region: .intl
        )
        guard case .claimed(_, let streak, _, let bonus, let cumulative) = claim else {
            return XCTFail("国际版签到奖励回执应解析为 claimed，实际 \(claim)")
        }
        XCTAssertEqual(bonus, 50)
        XCTAssertEqual(cumulative, 3)

        // 领取带 bonus：即使 streak/cumulative 都在回执里，也必须回读刷新里程碑状态。
        XCTAssertTrue(WorkBuddyDriver.needsStatusReloadAfterClaim(
            region: .intl,
            streak: streak,
            cumulativeDays: cumulative,
            bonusCredit: bonus
        ))
        XCTAssertFalse(WorkBuddyDriver.needsStatusReloadAfterClaim(
            region: .cn,
            streak: streak,
            cumulativeDays: cumulative,
            bonusCredit: bonus
        ))
        XCTAssertFalse(WorkBuddyDriver.needsStatusReloadAfterClaim(
            region: .intl,
            streak: streak,
            cumulativeDays: cumulative,
            bonusCredit: nil
        ))
        XCTAssertTrue(WorkBuddyDriver.needsStatusReloadAfterClaim(
            region: .intl,
            streak: streak,
            cumulativeDays: nil,
            bonusCredit: bonus
        ))

        // 回读失败/服务端未刷新时的兜底：跨过的 3 天档标成已领，详情卡与摘要不再矛盾。
        let updated = WorkBuddyDriver.milestonesAfterClaim(before.milestones, cumulativeDays: cumulative)
        XCTAssertEqual(updated.map(\.claimed), [true, false, false])
        XCTAssertEqual(
            WorkBuddyDriver.milestonesText(updated),
            "3天 +50 已领 · 7天 +50 未领 · 14天 +100 未领"
        )
        XCTAssertEqual(
            WorkBuddyDriver.milestonesAfterClaim(before.milestones, cumulativeDays: 7).map(\.claimed),
            [true, true, false]
        )
        // 服务端已标记的档位保持不变，不把已领改回未领。
        let serverClaimed = WorkBuddyDriver.parseMilestones([
            ["days": 3, "credit": 50, "claimed": true],
            ["days": 7, "credit": 50, "claimed": false],
        ])
        XCTAssertEqual(WorkBuddyDriver.milestonesAfterClaim(serverClaimed, cumulativeDays: 3).map(\.claimed), [true, false])
    }

    func testIntlClaimWithoutBonusFixture() throws {
        let claim = try WorkBuddyDriver.claimFromResponse(
            status: 200,
            json: json(intlClaimOK),
            region: .intl
        )
        guard case .claimed(let credit, let streak, let delayed, let bonus, let cumulative) = claim else {
            return XCTFail("国际版普通签到回执应解析为 claimed，实际 \(claim)")
        }
        XCTAssertEqual(credit, 25)
        XCTAssertEqual(streak, 1)
        XCTAssertFalse(delayed)
        XCTAssertNil(bonus) // bonus_credit=0 不算月度奖励
        XCTAssertEqual(cumulative, 1)

        let summary = WorkBuddyDriver.dailySummary(
            region: .intl,
            skipped: false,
            enterprise: false,
            claimed: true,
            delayed: delayed,
            todayCredit: credit,
            streak: streak,
            cumulativeDays: cumulative,
            bonusCredit: bonus,
            balance: 19
        )
        XCTAssertEqual(summary, "WorkBuddy 签到成功 · +25 积分 · 本月累计 1 天 · 积分余额 19")
        let rewards = WorkBuddyDriver.rewardMap(
            region: .intl,
            signed: true,
            todayCredit: credit,
            streak: streak,
            cumulativeDays: cumulative,
            bonusCredit: bonus
        )
        XCTAssertNil(rewards["bonus"])
        XCTAssertEqual(rewards["month_days"], 1)
        XCTAssertNil(rewards["days"])
    }

    func testIntlClaimAlreadyFixtureCode1001OnlyForIntl() throws {
        let intl = try WorkBuddyDriver.claimFromResponse(
            status: 400,
            json: json(intlClaimAlready),
            region: .intl
        )
        guard case .already(let message) = intl else {
            return XCTFail("国际版 1001 应判已签，实际 \(intl)")
        }
        XCTAssertEqual(message, "今天已签到，请明天再来")

        // 同样的 1001 但文案不含「已签到」：国际版按 1001 判已签，国内版保持原判定（未知失败）。
        let opaque: [String: Any] = ["code": 1001, "msg": "duplicate request", "data": NSNull()]
        let intlOpaque = try WorkBuddyDriver.claimFromResponse(status: 400, json: opaque, region: .intl)
        guard case .already = intlOpaque else { return XCTFail("国际版 code 1001 应判已签，实际 \(intlOpaque)") }
        let cnOpaque = try WorkBuddyDriver.claimFromResponse(status: 400, json: opaque, region: .cn)
        guard case .failed(let kind, let text) = cnOpaque else {
            return XCTFail("国内版不应把未知 1001 当已签，实际 \(cnOpaque)")
        }
        XCTAssertEqual(kind, .unknown)
        XCTAssertEqual(text, "duplicate request")
    }

    func testIntlClaimDailyPlusBonusFallbackAndErrorClassification() throws {
        // credit 缺失时用 daily_credit + bonus_credit 求和。
        let sumClaim = try WorkBuddyDriver.claimFromResponse(
            status: 200,
            json: [
                "code": 0,
                "data": [
                    "daily_credit": 25,
                    "bonus_credit": 50,
                    "cumulative_days": 3,
                ],
            ],
            region: .intl
        )
        guard case .claimed(let credit, let streak, _, let bonus, let cumulative) = sumClaim else {
            return XCTFail("缺 credit 时应由 daily+bonus 求和，实际 \(sumClaim)")
        }
        XCTAssertEqual(credit, 75)
        XCTAssertNil(streak)
        XCTAssertEqual(bonus, 50)
        XCTAssertEqual(cumulative, 3)

        // 11140 风控 / 11-128 渠道校验优先于成功分支，直接判失败。
        let risk = try WorkBuddyDriver.claimFromResponse(
            status: 200,
            json: ["code": 11140, "msg": "risk"],
            region: .intl
        )
        guard case .failed(let riskKind, let riskText) = risk else { return XCTFail("11140 应判失败") }
        XCTAssertEqual(riskKind, .rateLimited)
        XCTAssertTrue(riskText.contains("风控"))

        let channel = try WorkBuddyDriver.claimFromResponse(
            status: 200,
            json: ["code": 0, "msg": "blocked 11-128"],
            region: .intl
        )
        guard case .failed(let channelKind, let channelText) = channel else { return XCTFail("11-128 应判失败") }
        XCTAssertEqual(channelKind, .unknown)
        XCTAssertTrue(channelText.contains("11-128"))

        // 企业账号：判 enterprise（由调用方记 skip，不算失败）。
        let enterprise = try WorkBuddyDriver.claimFromResponse(
            status: 400,
            json: ["code": 10001, "msg": "企业账号不支持个人签到"],
            region: .intl
        )
        guard case .enterprise = enterprise else { return XCTFail("企业账号应判 enterprise，实际 \(enterprise)") }

        // HTTP 403 的企业拒绝文案：先判 enterprise，不能当成登录过期。
        let enterprise403 = try WorkBuddyDriver.claimFromResponse(
            status: 403,
            json: ["code": 403, "msg": "企业账号不支持个人签到"],
            region: .intl
        )
        guard case .enterprise = enterprise403 else { return XCTFail("403 企业拒绝应判 enterprise，实际 \(enterprise403)") }
        XCTAssertThrowsError(try WorkBuddyDriver.claimFromResponse(
            status: 403,
            json: ["code": 403, "msg": "forbidden"],
            region: .intl
        )) { error in
            XCTAssertEqual(WorkBuddyDriver.failureKind(error), .sessionExpired)
        }

        // 429 处理中 → inFlight；500 稍后重试 → retryLater；400 10001 → uncertain；200 无 data → uncertain。
        let inFlight = try WorkBuddyDriver.claimFromResponse(
            status: 429,
            json: ["code": 10001, "msg": "请求处理中"],
            region: .intl
        )
        guard case .inFlight = inFlight else { return XCTFail("429 处理中应判 inFlight，实际 \(inFlight)") }
        let retryLater = try WorkBuddyDriver.claimFromResponse(
            status: 500,
            json: ["code": 10001, "msg": "稍后重试"],
            region: .intl
        )
        guard case .retryLater = retryLater else { return XCTFail("500 稍后重试应判 retryLater，实际 \(retryLater)") }
        let uncertain = try WorkBuddyDriver.claimFromResponse(
            status: 400,
            json: ["code": 10001, "msg": "稍后再看"],
            region: .intl
        )
        guard case .uncertain = uncertain else { return XCTFail("400 10001 应判 uncertain，实际 \(uncertain)") }
        let missingData = try WorkBuddyDriver.claimFromResponse(
            status: 200,
            json: ["code": 0, "msg": "OK"],
            region: .intl
        )
        guard case .uncertain = missingData else { return XCTFail("200 缺 data 应判 uncertain，实际 \(missingData)") }
        XCTAssertThrowsError(try WorkBuddyDriver.claimFromResponse(status: 401, json: nil, region: .intl)) { error in
            XCTAssertEqual(WorkBuddyDriver.failureKind(error), .sessionExpired)
        }
        XCTAssertThrowsError(try WorkBuddyDriver.claimFromResponse(status: 429, json: ["code": 999, "msg": "busy"], region: .intl)) { error in
            XCTAssertEqual(WorkBuddyDriver.failureKind(error), .rateLimited)
        }
        XCTAssertThrowsError(try WorkBuddyDriver.claimFromResponse(status: 502, json: nil, region: .intl)) { error in
            XCTAssertEqual(WorkBuddyDriver.failureKind(error), .serverChanged)
        }
    }

    // MARK: - 余额

    func testBalanceSummaryParsesIntlPackagesAndKeepsDomesticTotalCredits() {
        XCTAssertEqual(WorkBuddyDriver.balanceFromSummaryData(data(intlBalanceSummary)), 19)
        XCTAssertEqual(
            WorkBuddyDriver.balanceFromSummaryData([
                "packages": [
                    ["CycleRemainCapacity": "3.8"],
                    ["CycleRemainCapacity": "2"],
                ],
            ]),
            5
        )
        // 国内旧字段优先，不能被 Packages 逻辑影响。
        XCTAssertEqual(WorkBuddyDriver.balanceFromSummaryData(["TotalCredits": 531]), 531)
        XCTAssertEqual(
            WorkBuddyDriver.balanceFromSummaryData([
                "TotalCredits": 531,
                "Packages": [["CycleRemainCapacityPrecise": "9.9"]],
            ]),
            531
        )
        // 服务端若同时带 TotalCredits=0 与 Packages，0 不能盖掉 Packages 求和。
        XCTAssertEqual(
            WorkBuddyDriver.balanceFromSummaryData([
                "TotalCredits": 0,
                "Packages": [["CycleRemainCapacityPrecise": "9.9"]],
            ]),
            9
        )
        XCTAssertEqual(WorkBuddyDriver.balanceFromSummaryData(["TotalCredits": 0]), 0)
        XCTAssertNil(WorkBuddyDriver.balanceFromSummaryData([:]))
        XCTAssertNil(WorkBuddyDriver.balanceFromSummaryData(["Packages": []]))
        XCTAssertNil(WorkBuddyDriver.balanceFromSummaryData(["Packages": [["CycleRemainCapacityPrecise": "bad"]]]))
    }

    // MARK: - 摘要、奖励与资格口径

    func testIntlAlreadySignedSummaryAndRewards() {
        XCTAssertEqual(
            WorkBuddyDriver.dailySummary(
                region: .intl,
                skipped: false,
                enterprise: false,
                claimed: false,
                delayed: false,
                todayCredit: 75,
                streak: 3,
                cumulativeDays: 3,
                bonusCredit: 50,
                balance: 19
            ),
            "WorkBuddy 今日已签到 · 本月累计 3 天 · 积分余额 19"
        )
        let rewards = WorkBuddyDriver.rewardMap(
            region: .intl,
            signed: true,
            todayCredit: 75,
            streak: 3,
            cumulativeDays: 3,
            bonusCredit: 50
        )
        XCTAssertEqual(rewards, ["signed": 1, "credit": 75, "month_days": 3, "bonus": 50])
    }

    func testIntlSkippedAndEnterpriseSummaryDoesNotCountAsFailure() {
        XCTAssertEqual(
            WorkBuddyDriver.dailySummary(
                region: .intl,
                skipped: true,
                enterprise: false,
                claimed: false,
                delayed: false,
                todayCredit: nil,
                streak: nil,
                cumulativeDays: nil,
                bonusCredit: nil,
                balance: 19
            ),
            "WorkBuddy 当前没有签到活动 · 积分余额 19"
        )
        let enterprise = WorkBuddyDriver.dailySummary(
            region: .intl,
            skipped: true,
            enterprise: true,
            claimed: false,
            delayed: false,
            todayCredit: nil,
            streak: nil,
            cumulativeDays: nil,
            bonusCredit: nil,
            balance: 19
        )
        XCTAssertTrue(enterprise.contains("企业账号不支持个人签到"))
        XCTAssertTrue(enterprise.contains("积分余额 19"))

        let report = WorkBuddyDriver.eligibilityReport(for: .enterprise("企业账号不支持个人签到"))
        XCTAssertEqual(report.slots["checkin"], .notEligible(reason: "企业账号不支持个人签到"))
        XCTAssertEqual(report.notEligibleSlots, ["checkin"])
        XCTAssertEqual(report.rows.first?.detail, "企业账号不支持个人签到")

        let noActivity = WorkBuddyDriver.eligibilityReport(for: .noActivity("活动未开"))
        XCTAssertEqual(noActivity.slots["checkin"], .notEligible(reason: "当前没有签到活动"))
        XCTAssertEqual(noActivity.notEligibleSlots, ["checkin"])
        XCTAssertEqual(noActivity.rows.first?.detail, "活动未开")

        let active = WorkBuddyDriver.eligibilityReport(for: .active(WorkBuddyDriver.Active(
            checkedIn: true,
            streak: 3,
            todayCredit: 75,
            activityName: "每日签到",
            cumulativeDays: 3,
            bonusCredit: 50,
            milestones: []
        )))
        XCTAssertEqual(active.slots["checkin"], .eligible)
        XCTAssertTrue(active.notEligibleSlots.isEmpty)
        XCTAssertEqual(active.rows.first?.detail, "今天已签 · 每日签到")
    }

    func testIntlDelayedCreditSummary() {
        let summary = WorkBuddyDriver.dailySummary(
            region: .intl,
            skipped: false,
            enterprise: false,
            claimed: true,
            delayed: true,
            todayCredit: nil,
            streak: 3,
            cumulativeDays: 3,
            bonusCredit: nil,
            balance: 19
        )
        XCTAssertEqual(summary, "WorkBuddy 签到成功 · （积分稍后入账） · 本月累计 3 天 · 积分余额 19")
        let zeroBonus = WorkBuddyDriver.dailySummary(
            region: .intl,
            skipped: false,
            enterprise: false,
            claimed: true,
            delayed: false,
            todayCredit: 25,
            streak: 1,
            cumulativeDays: 1,
            bonusCredit: 0,
            balance: nil
        )
        XCTAssertEqual(zeroBonus, "WorkBuddy 签到成功 · +25 积分 · 本月累计 1 天")
    }

    func testDomesticSummaryAndRewardsHaveNoRegression() {
        let summary = WorkBuddyDriver.dailySummary(
            region: .cn,
            skipped: false,
            enterprise: false,
            claimed: true,
            delayed: false,
            todayCredit: 30,
            streak: 5,
            cumulativeDays: nil,
            bonusCredit: 99,
            balance: 100
        )
        XCTAssertEqual(summary, "WorkBuddy 签到成功 · +30 积分 · 连签 5 天 · 积分余额 100")
        let already = WorkBuddyDriver.dailySummary(
            region: .cn,
            skipped: false,
            enterprise: false,
            claimed: false,
            delayed: false,
            todayCredit: 30,
            streak: 5,
            cumulativeDays: nil,
            bonusCredit: nil,
            balance: 100
        )
        XCTAssertEqual(already, "WorkBuddy 今日已签到 · 连签 5 天 · 积分余额 100")
        let rewards = WorkBuddyDriver.rewardMap(
            region: .cn,
            signed: true,
            todayCredit: 30,
            streak: 5,
            cumulativeDays: 3,
            bonusCredit: 50
        )
        XCTAssertEqual(rewards, ["signed": 1, "credit": 30, "days": 5])
        XCTAssertNil(rewards["month_days"])
        XCTAssertNil(rewards["bonus"])
        XCTAssertEqual(
            WorkBuddyDriver.rewardMap(region: .cn, signed: false, todayCredit: 30, streak: 5, cumulativeDays: 3, bonusCredit: 50),
            [:]
        )
    }
}
