import XCTest
@testable import HeyboxCheckin

/// 上游 2.14.0 平台修复核对（Issue #1 评论 8251983269）的回归单测。
/// 重点覆盖失败与边界分支：429、5xx、非 JSON、-462、网络失败后的刷新重试、errno 非 0、无活动误判。
final class Upstream214PlatformFixTests: XCTestCase {

    // MARK: - 1. 夸克：HTTP 状态与业务码失败归类

    func testQuarkHTTP429MapsToRateLimited() {
        let error = QuarkDriver.failureFor(status: 429, code: nil, message: "too many requests")
        XCTAssertEqual(error, .rateLimited("请求太频繁，稍后再试"))
        XCTAssertEqual(QuarkDriver.failureKind(error), .rateLimited)
    }

    func testQuarkHTTP5xxAndNonJSONMapToServerChanged() {
        let http503 = QuarkDriver.failureFor(status: 503, code: nil, message: "夸克的响应看不懂")
        XCTAssertEqual(http503, .server("夸克服务异常（HTTP 503）"))
        XCTAssertEqual(QuarkDriver.failureKind(http503), .serverChanged)

        // HTTP 200 但没有可解析 JSON，也必须归服务异常，不能落到 unknown。
        let nonJSON = QuarkDriver.failureFor(status: 200, code: nil, message: "夸克的响应看不懂")
        XCTAssertEqual(nonJSON, .server("夸克的响应看不懂"))
        XCTAssertEqual(QuarkDriver.failureKind(nonJSON), .serverChanged)
    }

    func testQuarkUnknownBusinessCodeMapsToServerChanged() {
        let error = QuarkDriver.failureFor(status: 200, code: 99999, message: "服务繁忙")
        XCTAssertEqual(error, .server("服务繁忙"))
        XCTAssertEqual(QuarkDriver.failureKind(error), .serverChanged)
    }

    func testQuarkAuthFailuresStillMapToSessionExpired() {
        for status in [401, 403] {
            let error = QuarkDriver.failureFor(status: status, code: nil, message: "")
            XCTAssertEqual(error, .expired)
            XCTAssertEqual(QuarkDriver.failureKind(error), .sessionExpired)
        }
        for code in [QuarkDriver.codeGuest, QuarkDriver.codeUidUnknown] {
            let error = QuarkDriver.failureFor(status: 200, code: code, message: "需要重新登录")
            XCTAssertEqual(error, .expired)
            XCTAssertEqual(QuarkDriver.failureKind(error), .sessionExpired)
        }
        XCTAssertEqual(QuarkDriver.failureKind(QuarkDriver.QuarkError.message("普通错误")), .unknown)
    }

    // MARK: - 2. 网易云：-462 登录过期与失败路径写回刷新后的 Cookie

    func testNeteaseSessionCodeIncludesMinus462AndLegacy301() {
        XCTAssertTrue(NeteaseDriver.isSessionCode(301))
        XCTAssertTrue(NeteaseDriver.isSessionCode(-462))
        XCTAssertFalse(NeteaseDriver.isSessionCode(200))
        XCTAssertFalse(NeteaseDriver.isSessionCode(-2))
    }

    func testNeteaseSessionFailureCarriesRefreshedCookies() {
        let refreshed = ["MUSIC_U": "new-token", "MUSIC_A": "new-anon"]
        let result = NeteaseDriver.sessionFailure(refreshed: refreshed)
        XCTAssertFalse(result.success)
        XCTAssertEqual(result.errorKind, .sessionExpired)
        XCTAssertTrue(result.sessionExpired)
        XCTAssertEqual(result.refreshedCookies, refreshed)
    }

    // MARK: - 3. WorkBuddy：无活动判据与刷新机会

    func testWorkBuddyNoActivityOnlyMatchesExplicitNoActivity() {
        let noActivityCode = WorkBuddyDriver.envelope(["code": 10002, "msg": "活动不存在"], status: 200)
        XCTAssertTrue(WorkBuddyDriver.isNoActivity(noActivityCode))

        let english = WorkBuddyDriver.envelope(["code": 0, "msg": "No Activity today"], status: 200)
        XCTAssertTrue(WorkBuddyDriver.isNoActivity(english))

        let chinese = WorkBuddyDriver.envelope(["code": 1, "msg": "当前没有签到活动"], status: 200)
        XCTAssertTrue(WorkBuddyDriver.isNoActivity(chinese))

        let processing = WorkBuddyDriver.envelope(["code": 10001, "msg": "请求处理中"], status: 200)
        XCTAssertFalse(WorkBuddyDriver.isNoActivity(processing))

        let genericFailure = WorkBuddyDriver.envelope(["code": 0, "msg": "系统繁忙"], status: 200)
        XCTAssertFalse(WorkBuddyDriver.isNoActivity(genericFailure))
    }

    func testWorkBuddyStatusClassifierRejectsNonNoActivityBusinessErrors() {
        // HTTP 400 带业务码，但不是「无活动」，必须抛错，不能显示成今天没活动。
        XCTAssertThrowsError(try WorkBuddyDriver.statusFromResponse(
            status: 400,
            json: ["code": 10001, "msg": "参数错误"]
        ))
        // HTTP 200 但业务码失败，不是 10002 或指定文案，同样必须抛错。
        XCTAssertThrowsError(try WorkBuddyDriver.statusFromResponse(
            status: 200,
            json: ["code": 10001, "msg": "系统繁忙"]
        ))
        // 业务成功但没有 data，也不能当成无活动。
        XCTAssertThrowsError(try WorkBuddyDriver.statusFromResponse(
            status: 200,
            json: ["code": 0]
        ))
    }

    func testWorkBuddyStatusClassifierResolvesRealStatuses() throws {
        let noActivity400 = try WorkBuddyDriver.statusFromResponse(
            status: 400,
            json: ["code": 10002, "msg": "没有签到活动"]
        )
        if case .noActivity(let message) = noActivity400 {
            XCTAssertEqual(message, "没有签到活动")
        } else {
            XCTFail("code 10002 + HTTP 400 应判无活动，实际 \(noActivity400)")
        }

        let noActivity200 = try WorkBuddyDriver.statusFromResponse(
            status: 200,
            json: ["code": 10002, "msg": "无签到活动"]
        )
        if case .noActivity = noActivity200 {
            // expected
        } else {
            XCTFail("code 10002 + HTTP 200 应判无活动，实际 \(noActivity200)")
        }

        let inactive = try WorkBuddyDriver.statusFromResponse(
            status: 200,
            json: ["code": 0, "data": ["active": false, "activity_name": "每日签到"]]
        )
        if case .noActivity(let message) = inactive {
            XCTAssertEqual(message, "每日签到")
        } else {
            XCTFail("active=false 应判无活动，实际 \(inactive)")
        }

        let active = try WorkBuddyDriver.statusFromResponse(
            status: 200,
            json: [
                "code": 0,
                "data": [
                    "active": true,
                    "today_checked_in": true,
                    "streak_days": 3,
                    "today_credit": 5,
                    "activity_name": "每日签到",
                ],
            ]
        )
        if case .active(let info) = active {
            XCTAssertTrue(info.checkedIn)
            XCTAssertEqual(info.streak, 3)
            XCTAssertEqual(info.todayCredit, 5)
            XCTAssertEqual(info.activityName, "每日签到")
            XCTAssertNil(info.cumulativeDays)
            XCTAssertNil(info.bonusCredit)
            XCTAssertTrue(info.milestones.isEmpty)
        } else {
            XCTFail("正常活动应判 active，实际 \(active)")
        }
    }

    func testWorkBuddyRefreshFailureDoesNotConsumeRefreshAttempt() {
        var gate = WorkBuddyDriver.RefreshGate()
        // 网络失败不算用过刷新机会，后续 401 仍可再刷新一次。
        gate.record(.failed(.network, "断网"))
        XCTAssertFalse(gate.settled)
        // 成功刷新后才算用过。
        gate.record(.ok(["MOCK_ACCESS": "new"]))
        XCTAssertTrue(gate.settled)

        var rejected = WorkBuddyDriver.RefreshGate()
        rejected.record(.rejected("refresh token 失效"))
        XCTAssertTrue(rejected.settled)
    }

    // MARK: - 4. 再漫画：任务列表 errno 非 0 标签到积分待重试

    func testZaimanhuaNonZeroTaskListErrnoMarksClaimIncomplete() {
        let failing = ZaimanhuaDriver.TaskList(
            errno: 500,
            message: "服务异常",
            session: false,
            tasks: [],
            days: nil
        )
        XCTAssertTrue(ZaimanhuaDriver.claimIncomplete(tasks: failing, fetchFailed: false))

        let ok = ZaimanhuaDriver.TaskList(
            errno: 0,
            message: "ok",
            session: false,
            tasks: [],
            days: 3
        )
        XCTAssertFalse(ZaimanhuaDriver.claimIncomplete(tasks: ok, fetchFailed: false))
        XCTAssertTrue(ZaimanhuaDriver.claimIncomplete(tasks: nil, fetchFailed: true))
        XCTAssertFalse(ZaimanhuaDriver.claimIncomplete(tasks: nil, fetchFailed: false))

        let sign = ZaimanhuaDriver.SignOutcome(
            errno: 0,
            message: "ok",
            session: false,
            already: false,
            points: 5,
            days: 3
        )
        let summary = ZaimanhuaDriver.summary(sign: sign, points: 5, days: 3, claimIncomplete: true)
        XCTAssertTrue(summary.contains("积分领取待重试"))
    }

    // MARK: - 5. OPPO：cmps 名字无法解析时回退扫 byId

    func testOppoFallsBackToByIdWhenCmpsNamesCannotResolve() {
        let json = """
        {
          "cmps": ["SignIn-broken"],
          "byId": {
            "SignIn-broken": {"attr": {}},
            "SignIn-valid": {"attr": {"activityInfo": {"activityId": "ACT-FALLBACK"}}}
          }
        }
        """
        let dsl = OppoDriver.dictionary(json) ?? [:]
        XCTAssertEqual(OppoDriver.signInCandidates(dsl), ["ACT-FALLBACK"])
    }

    func testOppoPrefersCmpsOrderBeforeByIdFallback() {
        let json = """
        {
          "cmps": ["SignIn-from-cmps"],
          "byId": {
            "SignIn-from-cmps": {"attr": {"activityInfo": {"activityId": "ACT-CMPS"}}},
            "SignIn-from-id": {"attr": {"activityInfo": {"activityId": "ACT-BYID"}}}
          }
        }
        """
        let dsl = OppoDriver.dictionary(json) ?? [:]
        XCTAssertEqual(OppoDriver.signInCandidates(dsl), ["ACT-CMPS"])
    }

    func testOppoByIdFallbackRespectsLevelsCap() {
        let json = """
        {
          "cmps": [{"name": "Header"}],
          "byId": {
            "SignIn-1": {"attr": {"activityInfo": {"activityId": "ACT-1"}}},
            "SignIn-2": {"attr": {"activityInfo": {"activityId": "ACT-2"}}},
            "SignIn-3": {"attr": {"activityInfo": {"activityId": "ACT-3"}}},
            "SignIn-4": {"attr": {"activityInfo": {"activityId": "ACT-4"}}}
          }
        }
        """
        let dsl = OppoDriver.dictionary(json) ?? [:]
        XCTAssertEqual(OppoDriver.signInCandidates(dsl), ["ACT-1", "ACT-2", "ACT-3"])
    }

    // MARK: - 6. 微博：verifyLogin 的 429/5xx 不能误判成登录过期

    func testWeiboVerifyLogin429IsRateLimitedNotExpired() {
        XCTAssertThrowsError(try WeiboDriver.validateVerifyLogin(status: 429, json: ["ok": 1])) { error in
            XCTAssertEqual(WeiboDriver.failureKind(error), .rateLimited)
        }
    }

    func testWeiboVerifyLogin5xxIsServerChangedNotExpired() {
        for status in [500, 503] {
            XCTAssertThrowsError(try WeiboDriver.validateVerifyLogin(status: status, json: ["ok": 1])) { error in
                XCTAssertEqual(WeiboDriver.failureKind(error), .serverChanged)
            }
        }
    }

    func testWeiboVerifyLoginStillDetectsExpiredAndAllowsNormalResponse() {
        for status in [302, 401, 403] {
            XCTAssertThrowsError(try WeiboDriver.validateVerifyLogin(status: status, json: nil)) { error in
                XCTAssertEqual(WeiboDriver.failureKind(error), .sessionExpired)
            }
        }
        XCTAssertThrowsError(try WeiboDriver.validateVerifyLogin(status: 200, json: ["ok": -100])) { error in
            XCTAssertEqual(WeiboDriver.failureKind(error), .sessionExpired)
        }
        XCTAssertNoThrow(try WeiboDriver.validateVerifyLogin(status: 200, json: ["ok": 1]))
        XCTAssertNoThrow(try WeiboDriver.validateVerifyLogin(status: 200, json: nil))
    }
}
