import XCTest
@testable import HeyboxCheckin

/// WorkBuddy 契约：JWT 取身份、域名推导、报文信封、「已签到」文案、企业号判定、
/// 失败分类、能力开关。
///
/// 走网络的几段（申请 state、轮询令牌、签到状态、领取回执、余额）只能在真机上验，
/// 单测不碰网络；夹具按上游 `WorkBuddyContractTest.kt` 的响应形状手写。
final class WorkBuddyContractTests: XCTestCase {

    // MARK: - 造一份假 JWT

    private func base64url(_ json: [String: Any]) -> String {
        let data = try! JSONSerialization.data(withJSONObject: json)
        return data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private func jwt(_ payload: [String: Any]) -> String {
        "\(base64url(["alg": "HS256", "typ": "JWT"])).\(base64url(payload)).sig"
    }

    // MARK: - 身份

    func testUidPrefersCookieThenJWT() {
        let token = jwt(["sub": "u-jwt", "nickname": "豆包"])
        XCTAssertEqual(WorkBuddyDriver.uidOf([WorkBuddyDriver.keyAccess: token, WorkBuddyDriver.keyUID: "u-cookie"]), "u-cookie")
        XCTAssertEqual(WorkBuddyDriver.uidOf([WorkBuddyDriver.keyAccess: token]), "u-jwt")
        XCTAssertNil(WorkBuddyDriver.uidOf([:]))
    }

    func testJwtPayloadRejectsGarbage() {
        XCTAssertNil(WorkBuddyDriver.jwtPayload("not-a-jwt"))
        XCTAssertNil(WorkBuddyDriver.jwtPayload("a.b"))
        XCTAssertNil(WorkBuddyDriver.jwtPayload(nil))
        XCTAssertNil(WorkBuddyDriver.jwtPayload("a.!!!.c"))
    }

    func testProfileReadsCookieNameBeforeJWT() {
        let token = jwt(["sub": "u1", "nickname": "JWT 名字"])
        let profile = WorkBuddyDriver.profile([
            WorkBuddyDriver.keyAccess: token,
            WorkBuddyDriver.keyNickname: "凭据里的名字",
        ])
        XCTAssertEqual(profile?.uid, "u1")
        XCTAssertEqual(profile?.name, "凭据里的名字")
        XCTAssertEqual(WorkBuddyDriver.profile([WorkBuddyDriver.keyAccess: token])?.name ?? nil, "JWT 名字")
        XCTAssertNil(WorkBuddyDriver.profile([:]))
    }

    func testDeriveDomain() {
        XCTAssertEqual(WorkBuddyDriver.deriveDomain("https://www.workbuddy.ai"), "www.workbuddy.ai")
        XCTAssertEqual(WorkBuddyDriver.deriveDomain("https://www.workbuddy.cn"), "www.workbuddy.cn")
        XCTAssertEqual(WorkBuddyDriver.deriveDomain("codebuddy.cn"), "www.codebuddy.cn")
        XCTAssertNil(WorkBuddyDriver.deriveDomain("https://example.com"))
        XCTAssertNil(WorkBuddyDriver.deriveDomain(nil))
    }

    func testStableIdLengthAndStability() {
        let first = WorkBuddyDriver.stableId("machine", "u1")
        let second = WorkBuddyDriver.stableId("machine", "u1")
        XCTAssertEqual(first, second)
        XCTAssertEqual(first.count, 36)
        XCTAssertNotEqual(first, WorkBuddyDriver.stableId("session", "u1"))
        XCTAssertNotEqual(first, WorkBuddyDriver.stableId("machine", "u2"))
        XCTAssertTrue(first.allSatisfy { "0123456789abcdef".contains($0) })
    }

    // MARK: - 报文

    func testEnvelopeCodeFromStringAndNumber() {
        XCTAssertEqual(WorkBuddyDriver.envelope(["code": "0"], status: 200).code, 0)
        XCTAssertEqual(WorkBuddyDriver.envelope(["code": 10001], status: 200).code, 10001)
        XCTAssertEqual(WorkBuddyDriver.envelope(["code": 0, "data": ["a": 1]], status: 200).data?["a"] as? Int, 1)
        XCTAssertTrue(WorkBuddyDriver.envelope(["code": 0], status: 200).ok)
        XCTAssertFalse(WorkBuddyDriver.envelope(["code": 500], status: 200).ok)
    }

    func testMessageFallbacks() {
        XCTAssertEqual(WorkBuddyDriver.envelope(["msg": "已签到"], status: 200).message, "已签到")
        XCTAssertEqual(WorkBuddyDriver.envelope(["message": "x"], status: 200).message, "x")
        XCTAssertEqual(WorkBuddyDriver.envelope(["error": "invalid_grant"], status: 200).message, "invalid_grant")
        XCTAssertEqual(WorkBuddyDriver.envelope([:], status: 200).message, "")
    }

    func testAlreadyPattern() {
        for text in ["今日已签到", "今天已签到", "已签到", "已经签到", "已领取", "Already checked in"] {
            XCTAssertTrue(WorkBuddyDriver.looksAlready(text), text)
        }
        for text in ["今日已签到失败", "未签到", "签到失败", "已经签到失败", ""] {
            XCTAssertFalse(WorkBuddyDriver.looksAlready(text), text)
        }
    }

    func testEnterpriseDenial() {
        XCTAssertTrue(WorkBuddyDriver.isEnterpriseDenial(
            status: 403,
            env: WorkBuddyDriver.envelope(["msg": "企业管理员未开启成长体系"], status: 403)
        ))
        XCTAssertFalse(WorkBuddyDriver.isEnterpriseDenial(
            status: 403,
            env: WorkBuddyDriver.envelope(["msg": "无权访问"], status: 403)
        ))
        XCTAssertTrue(WorkBuddyDriver.isEnterpriseDenial(
            status: 400,
            env: WorkBuddyDriver.envelope(["code": 10001, "msg": "企业账号不支持"], status: 400)
        ))
        XCTAssertFalse(WorkBuddyDriver.isEnterpriseDenial(
            status: 200,
            env: WorkBuddyDriver.envelope(["code": 0], status: 200)
        ))
    }

    func testNumericHelpers() {
        XCTAssertEqual(WorkBuddyDriver.longValue("12.9"), 12)
        XCTAssertEqual(WorkBuddyDriver.longValue(NSNumber(value: 7.8)), 7)
        XCTAssertNil(WorkBuddyDriver.longValue("abc"))
        XCTAssertTrue(WorkBuddyDriver.flag("true"))
        XCTAssertTrue(WorkBuddyDriver.flag(1))
        XCTAssertFalse(WorkBuddyDriver.flag("0"))
        XCTAssertNil(WorkBuddyDriver.stringValue("   "))
        XCTAssertNil(WorkBuddyDriver.stringValue("null"))
    }

    // MARK: - 失败分类

    func testFailureKind() {
        XCTAssertEqual(WorkBuddyDriver.failureKind(WorkBuddyDriver.ApiError.auth), .sessionExpired)
        XCTAssertEqual(WorkBuddyDriver.failureKind(WorkBuddyDriver.ApiError.kind(.rateLimited, "x")), .rateLimited)
        XCTAssertEqual(WorkBuddyDriver.failureKind(WorkBuddyDriver.ApiError.kind(.serverChanged, "x")), .serverChanged)
        XCTAssertEqual(WorkBuddyDriver.failureKind(WorkBuddyDriver.ApiError.message("x")), .unknown)
    }

    func testSessionExpiredResultCarriesRefreshed() {
        let fresh = [WorkBuddyDriver.keyAccess: "new"]
        let result = WorkBuddyDriver.sessionExpired(fresh)
        XCTAssertEqual(result.errorKind, .sessionExpired)
        XCTAssertEqual(result.refreshedCookies?[WorkBuddyDriver.keyAccess], "new")
        XCTAssertFalse(result.success)
    }

    func testExpiresSoonUsesJWTExp() {
        let past = Int(Date().timeIntervalSince1970) - 60
        let soon = Int(Date().timeIntervalSince1970) + 60
        let far = Int(Date().timeIntervalSince1970) + 3600
        XCTAssertTrue(WorkBuddyDriver.expiresSoon([WorkBuddyDriver.keyAccess: jwt(["exp": past])]))
        XCTAssertTrue(WorkBuddyDriver.expiresSoon([WorkBuddyDriver.keyAccess: jwt(["exp": soon])]))
        XCTAssertFalse(WorkBuddyDriver.expiresSoon([WorkBuddyDriver.keyAccess: jwt(["exp": far])]))
        // 没有 exp 的令牌当「不过期」处理，别拿它去无谓刷新。
        XCTAssertFalse(WorkBuddyDriver.expiresSoon([WorkBuddyDriver.keyAccess: jwt(["sub": "u"])]))
    }

    // MARK: - 探测（不联网）

    func testProbeWithoutCredentialsIsExpired() async {
        let outcome = await WorkBuddyDriver.probeOutcome([:])
        XCTAssertEqual(outcome.status, .expired)
        // 国际版已经支持，不再在本地直接判失败；探测会发网络请求，单测不覆盖网络分支，
        // 只验证凭据识别与登录/状态解析（见 WorkBuddyIntlTests）。
        XCTAssertEqual(WorkBuddyDriver.regionOf([
            WorkBuddyDriver.keyAccess: jwt(["sub": "u"]),
            WorkBuddyDriver.keyDomain: "www.workbuddy.ai",
            WorkBuddyDriver.keyUID: "u",
        ]), .intl)
    }

    // MARK: - 能力开关

    func testPlatformSwitches() {
        XCTAssertEqual(PlatformKind.workbuddy.label, "WorkBuddy")
        XCTAssertTrue(PlatformKind.workbuddy.available)
        XCTAssertEqual(PlatformKind.workbuddy.taskSlots, ["checkin"])
        XCTAssertEqual(PlatformKind.workbuddy.taskTitles["checkin"], "每日签到")
        // 成长中心按拍板不进首批：槽位里不能出现第二个。
        XCTAssertEqual(PlatformKind.workbuddy.taskSlots.count, 1)
        XCTAssertTrue(PlatformKind.workbuddy.defaultOffSlots.isEmpty)
        XCTAssertEqual(PlatformKind.workbuddy.balanceUnit, "积分")
        XCTAssertEqual(PlatformKind.workbuddy.loginMethods, [.web])
        XCTAssertEqual(PlatformKind.workbuddy.symbol, "sparkles")
    }

    func testDriverRegistered() {
        XCTAssertNotNil(PlatformRegistry.driver(for: .workbuddy))
        XCTAssertEqual(WorkBuddyDriver.platform, .workbuddy)
    }

    func testAllPlatformsHaveDriverOrExplicitGap() {
        // 新增平台必须一次把驱动、槽位、登录方式都接上，漏一个就会静默跳过。
        // 小黑盒走原来的专用通道（HeyboxClient + StoredAccount），不在这套通用 driver 里。
        for kind in PlatformKind.allCases where kind.available && kind != .heybox {
            XCTAssertNotNil(PlatformRegistry.driver(for: kind), "\(kind.label) 缺少驱动")
            XCTAssertFalse(kind.taskSlots.isEmpty, "\(kind.label) 缺少槽位")
            XCTAssertFalse(kind.loginMethods.isEmpty, "\(kind.label) 缺少登录方式")
        }
    }
}
