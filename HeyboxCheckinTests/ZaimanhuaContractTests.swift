import XCTest
@testable import HeyboxCheckin

/// 再漫画契约：`lginfo` / `addinfo` / `token` 三种 Cookie 的解析、签到 errno 语义、
/// 任务列表与领奖判定、摘要文案。
///
/// 夹具照上游 `ZaimanhuaContractTest.kt` 的响应形状构造（`errno` 0 成功 / 1 已签到 / 99 未登录），
/// 账号 id、昵称、token 都是假值；真实响应要等真机验证后再补。
/// 走网络的那几段（`signIn` / `probe`）这里测不到，靠 CI 之外的真人真机。
final class ZaimanhuaContractTests: XCTestCase {

    private let token = "eyJhbGciOiJIUzI1NiJ9.eyJ1aWQiOjEwMDAxfQ.fake-signature"

    // MARK: - 夹具

    /// 照上游造一个 `lginfo`：JSON → Base64 → URL 编码。
    private func loginCookie(uid: String = "10001", name: String = "测试用户") -> String {
        let json = "{\"uid\":\"\(uid)\",\"nickname\":\"\(name)\",\"token\":\"\(token)\"}"
        let base64 = Data(json.utf8).base64EncodedString()
        return base64.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? base64
    }

    private let signInOK = """
    {"errno":0,"errmsg":"","data":{"jifen":5}}
    """
    private let signInAlready = """
    {"errno":1,"errmsg":"今日已签到","data":{}}
    """
    private let signInUnauth = """
    {"errno":99,"errmsg":"请先登录","data":{}}
    """
    private let signInError = """
    {"errno":2,"errmsg":"活动已结束","data":{}}
    """
    private let taskListClaimable = """
    {"errno":0,"errmsg":"","data":{"task":{"dayTask":[
      {"id":8,"title":"每日签到","status":2,"currency":{"credits":5}},
      {"id":13,"title":"阅读 10 分钟","status":1,"progress_count":0,"target_count":10,"currency":{"credits":2}}
    ],"newUserTask":[],"sumSignTask":{"continuousSignDays":3,"sumSignDays":12}},
    "userCurrency":{"credits":123}}}
    """
    private let taskListSigned = """
    {"errno":0,"errmsg":"","data":{"task":{"dayTask":[
      {"id":8,"title":"每日签到","status":3,"currency":{"credits":5}}
    ],"newUserTask":[],"signInfo":{"currentSign":true},
    "sumSignTask":{"continuousSignDays":3,"sumSignDays":12}},"userCurrency":{"credits":123}}}
    """
    private let taskListUnauth = """
    {"errno":99,"errmsg":"请先登录","data":{}}
    """

    // MARK: - 凭据解析

    func testLoginInfoFromLGInfo() {
        let info = ZaimanhuaDriver.loginInfo(["lginfo": loginCookie()])
        XCTAssertEqual(info?.uid, "10001")
        XCTAssertEqual(info?.nickname, "测试用户")
        XCTAssertEqual(info?.token, token)
    }

    func testLoginInfoFromAddInfo() {
        let addinfo = "10001|user|测试用户||0|0|\(token)"
        let info = ZaimanhuaDriver.loginInfo(["addinfo": addinfo])
        XCTAssertEqual(info?.uid, "10001")
        XCTAssertEqual(info?.username, "user")
        XCTAssertEqual(info?.nickname, "测试用户")
        XCTAssertEqual(info?.token, token)
    }

    func testLoginInfoFromBareTokenCookie() {
        // 手机版登录页会直接写一枚 host 为 .zaimanhua.com 的 token Cookie（上游 1045d7f）。
        let info = ZaimanhuaDriver.loginInfo(["token": token])
        XCTAssertEqual(info?.token, token)
        XCTAssertNil(info?.uid, "裸 token 里没有 uid，要让 resolveProfile 去问接口")
    }

    func testLoginInfoFallsBackToJWTInsideOtherCookie() {
        let info = ZaimanhuaDriver.loginInfo(["session": "prefix \(token) suffix"])
        XCTAssertEqual(info?.token, token)
    }

    func testLoginInfoNilWhenNoCredential() {
        XCTAssertNil(ZaimanhuaDriver.loginInfo(["lginfo": "", "token": "   "]))
        XCTAssertNil(ZaimanhuaDriver.loginInfo([:]))
        XCTAssertFalse(ZaimanhuaDriver.hasCredential([:]))
    }

    func testDecodeLoginCookieAcceptsRawJSON() {
        let json = ZaimanhuaDriver.decodeLoginCookie("{\"uid\":\"7\",\"token\":\"\(token)\"}")
        XCTAssertEqual(json?["uid"] as? String, "7")
    }

    func testDecodeLoginCookieHandlesNestedEncoding() {
        // 上游最多解三轮：URL 编码 → Base64，再套一层 URL 编码也要解出来。
        let inner = Data("{\"uid\":\"9\"}".utf8).base64EncodedString()
        let outer = inner.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? inner
        let twice = outer.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? outer
        XCTAssertEqual(ZaimanhuaDriver.decodeLoginCookie(twice)?["uid"] as? String, "9")
    }

    func testDecodeLoginCookieHandlesMissingPadding() {
        // 去掉 Base64 末尾的 `=`，解码时自己补。
        var base64 = Data("{\"uid\":\"11\"}".utf8).base64EncodedString()
        while base64.hasSuffix("=") { base64.removeLast() }
        XCTAssertEqual(ZaimanhuaDriver.decodeLoginCookie(base64)?["uid"] as? String, "11")
    }

    func testParseAddInfoRejectsShortValue() {
        XCTAssertNil(ZaimanhuaDriver.parseAddInfo("10001|user"))
    }

    func testParseAddInfoFindsJWTWhenIndexSixIsEmpty() {
        let addinfo = "10001|user|测试用户||0|0||\(token)"
        XCTAssertEqual(ZaimanhuaDriver.parseAddInfo(addinfo)?.token, token)
    }

    // MARK: - 信封与签到语义

    func testEnvelopeParsesErrnoAndMessage() {
        let env = ZaimanhuaDriver.envelope(from: signInAlready)
        XCTAssertEqual(env.errno, 1)
        XCTAssertEqual(env.message, "今日已签到")
        XCTAssertFalse(env.session)
        XCTAssertFalse(env.ok)
    }

    func testEnvelopeAcceptsCodeKeyForWebDomain() {
        let env = ZaimanhuaDriver.envelope(from: "{\"code\":0,\"message\":\"ok\"}")
        XCTAssertEqual(env.errno, 0)
        XCTAssertTrue(env.ok)
    }

    func testEnvelopeTreatsErrno99AsSession() {
        XCTAssertTrue(ZaimanhuaDriver.envelope(from: signInUnauth).session)
    }

    func testEnvelopeTreatsSessionWordAsSession() {
        XCTAssertTrue(ZaimanhuaDriver.envelope(from: "{\"errno\":0,\"errmsg\":\"登录已过期\"}").session)
    }

    func testEnvelopeOnGarbageIsNotSession() {
        let env = ZaimanhuaDriver.envelope(from: "<html>502 Bad Gateway</html>")
        XCTAssertNil(env.errno)
        XCTAssertFalse(env.session)
    }

    func testSignOutcomeSuccessReadsPoints() {
        let outcome = ZaimanhuaDriver.signOutcome(ZaimanhuaDriver.envelope(from: signInOK))
        XCTAssertFalse(outcome.already)
        XCTAssertFalse(outcome.session)
        XCTAssertEqual(outcome.points, 5)
        XCTAssertNil(outcome.days, "签到响应里没有连签天数，要从任务列表拿")
    }

    func testSignOutcomeErrno1IsAlreadySigned() {
        let outcome = ZaimanhuaDriver.signOutcome(ZaimanhuaDriver.envelope(from: signInAlready))
        XCTAssertTrue(outcome.already, "errno 1 是已签到，不能当失败")
        XCTAssertFalse(outcome.session)
    }

    func testSignOutcomeBusinessErrorIsNeitherAlreadyNorSession() {
        let outcome = ZaimanhuaDriver.signOutcome(ZaimanhuaDriver.envelope(from: signInError))
        XCTAssertFalse(outcome.already)
        XCTAssertFalse(outcome.session)
        XCTAssertEqual(outcome.errno, 2)
    }

    func testSignOutcomeAlreadyByMessageEvenWithZeroErrno() {
        let outcome = ZaimanhuaDriver.signOutcome(
            ZaimanhuaDriver.envelope(from: "{\"errno\":0,\"errmsg\":\"今日已签到\"}")
        )
        XCTAssertTrue(outcome.already)
    }

    // MARK: - 任务列表与领奖

    func testTaskListFindsCheckinTaskAndDays() {
        let list = ZaimanhuaDriver.taskList(ZaimanhuaDriver.envelope(from: taskListClaimable))
        XCTAssertEqual(list.tasks.count, 2)
        XCTAssertEqual(list.checkTask?.id, 8)
        XCTAssertEqual(list.checkTask?.status, 2, "status 2 是「可领取」，这时才去领积分")
        XCTAssertEqual(list.checkTask?.credits, 5)
        XCTAssertEqual(list.days, 3)
    }

    func testTaskListSignedHasNoClaimableStatus() {
        let list = ZaimanhuaDriver.taskList(ZaimanhuaDriver.envelope(from: taskListSigned))
        XCTAssertEqual(list.checkTask?.status, 3)
        XCTAssertEqual(list.days, 3)
    }

    func testTaskListUnauthIsSession() {
        let list = ZaimanhuaDriver.taskList(ZaimanhuaDriver.envelope(from: taskListUnauth))
        XCTAssertTrue(list.session)
        XCTAssertEqual(list.checkTask, nil)
    }

    func testTaskListEmptyOnNonJSON() {
        let list = ZaimanhuaDriver.taskList(ZaimanhuaDriver.envelope(from: "not json"))
        XCTAssertTrue(list.tasks.isEmpty)
        XCTAssertNil(list.errno)
    }

    // MARK: - 摘要与奖励

    func testSummaryOnSignedInWithPointsAndDays() {
        let sign = ZaimanhuaDriver.signOutcome(ZaimanhuaDriver.envelope(from: signInOK))
        let summary = ZaimanhuaDriver.summary(sign: sign, points: 5, days: 3, claimIncomplete: false)
        XCTAssertEqual(summary, "再漫画 签到成功 · 积分 +5 · 连签 3 天")
    }

    func testSummaryOnAlreadySignedWithoutPoints() {
        let sign = ZaimanhuaDriver.signOutcome(ZaimanhuaDriver.envelope(from: signInAlready))
        let summary = ZaimanhuaDriver.summary(sign: sign, points: nil, days: 3, claimIncomplete: false)
        XCTAssertEqual(summary, "再漫画 今日已签到 · 连签 3 天")
    }

    func testSummaryNotesClaimRetry() {
        let sign = ZaimanhuaDriver.signOutcome(ZaimanhuaDriver.envelope(from: signInOK))
        let summary = ZaimanhuaDriver.summary(sign: sign, points: nil, days: nil, claimIncomplete: true)
        XCTAssertEqual(summary, "再漫画 签到成功 · 积分领取待重试", "签到成功了，积分没领到只能提示重试，不能报失败")
    }

    func testRewardsAlwaysRecordSigned() {
        XCTAssertEqual(ZaimanhuaDriver.rewards(points: nil, days: nil)["signed"], 1)
        let rewards = ZaimanhuaDriver.rewards(points: 5, days: 3)
        XCTAssertEqual(rewards["points"], 5)
        XCTAssertEqual(rewards["days"], 3)
    }
}
