import XCTest
@testable import HeyboxCheckin

/// 失败分类的纯逻辑守卫。
///
/// 这一批只锁三件事：
/// 1. 每类的「动作属性」唯一——只有登录失效给重登、只有网络/限流可自动重试、只有风控要暂停；
/// 2. 每类都有且只有一句下一步文案，不重复、不为空；
/// 3. `PlatformRunResult.sessionExpired` 只能由 `errorKind` 推出，不能自己变成 true。
///
/// 逐平台的错误码映射与「各平台断网分支」守卫放在笔二的测试里。
final class FailureKindTests: XCTestCase {

    // MARK: - 1. 动作属性唯一

    func testOnlySessionExpiredNeedsRelogin() {
        for kind in FailureKind.allCases {
            XCTAssertEqual(
                kind.needsRelogin,
                kind == .sessionExpired,
                "\(kind.rawValue) 的重登判定不对：只有登录失效才该给重登入口"
            )
        }
    }

    func testAutoRetryWhitelistIsNetworkAndRateLimitedOnly() {
        let retryable = FailureKind.allCases.filter { $0.canAutoRetry }
        XCTAssertEqual(Set(retryable), [.network, .rateLimited], "自动重试白名单只有网络与限流")
        // 明确点名：这几类越重试越糟或根本不通，不许进白名单。
        XCTAssertFalse(FailureKind.sessionExpired.canAutoRetry)
        XCTAssertFalse(FailureKind.captcha.canAutoRetry)
        XCTAssertFalse(FailureKind.riskBlocked.canAutoRetry)
    }

    func testOnlyRiskBlockedPauses() {
        for kind in FailureKind.allCases {
            XCTAssertEqual(kind.shouldPause, kind == .riskBlocked, "\(kind.rawValue) 的暂停判定不对")
        }
    }

    func testNotApplicableIsNotFailure() {
        XCTAssertFalse(FailureKind.notApplicable.isFailure, "「平台说今天没这项任务」不该算失败")
        for kind in FailureKind.allCases where kind != .notApplicable {
            XCTAssertTrue(kind.isFailure, "\(kind.rawValue) 应算失败")
        }
    }

    // MARK: - 2. 文案

    func testEveryKindHasNonEmptyGuidance() {
        for kind in FailureKind.allCases {
            XCTAssertFalse(kind.guidance.isEmpty, "\(kind.rawValue) 没有下一步文案")
            XCTAssertFalse(kind.label.isEmpty, "\(kind.rawValue) 没有类别名")
        }
    }

    func testGuidanceIsDistinctPerKind() {
        let texts = FailureKind.allCases.map { $0.guidance }
        XCTAssertEqual(Set(texts).count, texts.count, "两类给了同一句文案，用户分不出该做什么")
    }

    // MARK: - 3. sessionExpired 只有一个真相

    func testSessionExpiredDerivedFromErrorKind() {
        let expired = PlatformRunResult.failure("登录已过期", kind: .sessionExpired)
        XCTAssertTrue(expired.sessionExpired)
        XCTAssertTrue(expired.errorKind?.needsRelogin == true)

        // 断网、服务异常、限流、风控、验证码：一律不许出现重登入口。
        for kind in [FailureKind.network, .serverChanged, .rateLimited, .riskBlocked, .captcha, .verify, .unknown] {
            let result = PlatformRunResult.failure("随便一句文案", kind: kind)
            XCTAssertFalse(result.sessionExpired, "\(kind.rawValue) 被当成了登录过期")
            XCTAssertFalse(result.errorKind?.needsRelogin ?? true, "\(kind.rawValue) 不该给重登入口")
        }
    }

    // MARK: - 3.5 verify（待核对）独立成一类

    func testVerifyIsItsOwnKind() {
        XCTAssertEqual(FailureKind.verify.rawValue, "verify")
        XCTAssertEqual(FailureKind.verify.label, "待核对")
        XCTAssertTrue(FailureKind.verify.needsVerify, "verify 要能被上层认出来")
        XCTAssertFalse(FailureKind.verify.canAutoRetry, "verify 是下次执行复查，不是当场重试")
        XCTAssertFalse(FailureKind.verify.needsRelogin, "没核对到账不等于登录失效")
        XCTAssertFalse(FailureKind.verify.shouldPause, "待核对不需要暂停账号")
        XCTAssertTrue(FailureKind.verify.isFailure, "没核对到账算未完成，要进分母")
        // 只有 verify 一个类带 needsVerify，别的类不许顺手也标上。
        let verifying = FailureKind.allCases.filter { $0.needsVerify }
        XCTAssertEqual(verifying, [.verify])
    }

    func testVerifyNotesDoNotTurnIntoFailure() {
        // 「签到成功、积分没核对到账」：success 仍为 true，errorKind 必须为 nil，
        // 只在 verifyNotes 里说一句，否则槽状态和完成度会一起错。
        var result = PlatformRunResult(success: true, summary: "再漫画 签到成功 · 积分领取待重试")
        result.verifyNotes = ["签到积分"]
        XCTAssertTrue(result.success)
        XCTAssertNil(result.errorKind)
        XCTAssertEqual(result.verifyNotes, ["签到积分"])
        XCTAssertTrue(PlatformRunResult(success: true, summary: "x").verifyNotes.isEmpty, "默认不该带待核对项")
    }

    func testLegacyExpiredFlagStillMapsToSessionExpired() {
        // 过渡期：旧的 `failure(_:expired:)` 还在被 40 多处调用，必须与类型口径一致。
        XCTAssertTrue(PlatformRunResult.failure("x", expired: true).sessionExpired)
        XCTAssertEqual(PlatformRunResult.failure("x", expired: true).errorKind, .sessionExpired)
        XCTAssertFalse(PlatformRunResult.failure("x", expired: false).sessionExpired)
        XCTAssertEqual(PlatformRunResult.failure("x").errorKind, .unknown, "旧签名不说过期时是 unknown，不是猜测")
    }

    func testAlreadyRunningIsNotFailure() {
        let skipped = PlatformRunResult.alreadyRunning()
        XCTAssertTrue(skipped.success)
        XCTAssertTrue(skipped.skipped)
        XCTAssertNil(skipped.errorKind, "in-flight 跳过不是失败，不该带失败分类")
        XCTAssertFalse(skipped.sessionExpired)
    }

    // MARK: - 4. HTTP 状态码归类

    func testHTTPStatusMapping() {
        XCTAssertEqual(FailureKind.fromHTTPStatus(401), .sessionExpired)
        XCTAssertEqual(FailureKind.fromHTTPStatus(403), .riskBlocked, "403 是风控信号，不是过期")
        XCTAssertEqual(FailureKind.fromHTTPStatus(412), .riskBlocked)
        XCTAssertEqual(FailureKind.fromHTTPStatus(429), .rateLimited)
        XCTAssertEqual(FailureKind.fromHTTPStatus(408), .network)
        XCTAssertEqual(FailureKind.fromHTTPStatus(500), .serverChanged)
        XCTAssertEqual(FailureKind.fromHTTPStatus(502), .serverChanged)
        XCTAssertEqual(FailureKind.fromHTTPStatus(400), .unknown)
    }

    func testURLErrorIsNetwork() {
        XCTAssertEqual(FailureKind.from(URLError(.notConnectedToInternet)), .network)
        XCTAssertEqual(FailureKind.from(URLError(.timedOut)), .network)
        XCTAssertEqual(FailureKind.from(URLError(.cannotFindHost)), .network)
        struct Other: Error {}
        XCTAssertEqual(FailureKind.from(Other()), .unknown, "不认识的异常不能猜成网络")
    }
}
