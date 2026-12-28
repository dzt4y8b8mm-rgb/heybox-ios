import XCTest
@testable import HeyboxCheckin

/// 百度网盘契约：信封解析（`error_code` / `errno` 混用）、业务码语义、HTTP 状态到 `FailureKind` 的映射、
/// 账号 id 哈希，以及平台能力开关是否接全（漏一处就会出现「入口显示未移植」「一键签到静默跳过」）。
///
/// 夹具照上游 `BaiduPanContractTest.kt` 的响应形状手写，账号 id、昵称都是假值；
/// 走网络的那几段（三个通道的真实签到）这里测不到，靠真机日志里的 `error_code` 验。
final class BaiduPanContractTests: XCTestCase {

    private func envelope(_ text: String) -> BaiduPanDriver.Envelope {
        let data = Data(text.utf8)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        return BaiduPanDriver.envelope(json)
    }

    // MARK: - 账号 id

    func testAccountIdIsBDUSSHash() {
        let id = BaiduPanDriver.accountId(for: ["BDUSS": "test-bduss"])
        XCTAssertNotNil(id)
        XCTAssertEqual(id?.count, 16)
        // 同一份 BDUSS 每次都要算出同一个 id，否则重启就多出一个账号。
        XCTAssertEqual(id, BaiduPanDriver.accountId(for: ["BDUSS": "test-bduss"]))
        // 不同 BDUSS 不能撞 id。
        XCTAssertNotEqual(id, BaiduPanDriver.accountId(for: ["BDUSS": "other-bduss"]))
    }

    func testAccountIdNeedsBDUSS() {
        XCTAssertNil(BaiduPanDriver.accountId(for: [:]))
        XCTAssertNil(BaiduPanDriver.accountId(for: ["STOKEN": "x"]))
    }

    // MARK: - 信封

    func testEnvelopeOKUsesErrorCode() {
        let env = envelope(#"{"error_code":0,"error_msg":"","data":{"today_signed":1}}"#)
        XCTAssertTrue(env.ok)
        XCTAssertFalse(env.loginExpired)
        XCTAssertNotNil(env.data)
    }

    func testEnvelopeOKUsesErrnoAlias() {
        let env = envelope(#"{"errno":0,"errmsg":"success","records":[]}"#)
        XCTAssertTrue(env.ok)
    }

    func testEnvelopeWithoutCodeCountsAsOK() {
        // 有些接口只回数据、不回报文（会员信息就是这样）。
        let env = envelope(#"{"level_info":{"current_level":7}}"#)
        XCTAssertTrue(env.ok)
    }

    func testEnvelopeLoginExpiredByCode() {
        let env = envelope(#"{"error_code":-6,"error_msg":"请先登录"}"#)
        XCTAssertFalse(env.ok)
        XCTAssertTrue(env.loginExpired)
    }

    func testEnvelopeLoginExpiredByMessage() {
        // 码是别的值、只有文案说掉登录时，也要判成过期。
        let env = envelope(#"{"error_code":2,"error_msg":"账户已过期，请重新登陆"}"#)
        XCTAssertTrue(env.loginExpired)
    }

    func testEnvelopeAlreadyByGrowthRepeatCode() {
        let env = envelope(#"{"error_code":421001,"error_msg":""}"#)
        XCTAssertTrue(env.already)
    }

    func testEnvelopeAlreadyByMessage() {
        let env = envelope(#"{"error_code":1234,"error_msg":"今天已经签到过了"}"#)
        XCTAssertTrue(env.already)
    }

    func testEnvelopeMessageTakesFirstNonEmptyField() {
        let env = envelope(#"{"error_code":1,"error_msg":"","show_msg":"没中奖","errmsg":"x"}"#)
        XCTAssertEqual(env.message, "没中奖")
    }

    // MARK: - 布尔与整数

    func testFlagAcceptsNumbersAndStrings() {
        XCTAssertTrue(BaiduPanDriver.flag(true))
        XCTAssertTrue(BaiduPanDriver.flag(1))
        XCTAssertTrue(BaiduPanDriver.flag("1"))
        XCTAssertTrue(BaiduPanDriver.flag("true"))
        XCTAssertFalse(BaiduPanDriver.flag(0))
        XCTAssertFalse(BaiduPanDriver.flag("false"))
        XCTAssertFalse(BaiduPanDriver.flag(nil))
        XCTAssertFalse(BaiduPanDriver.flag([String: Any]()))
    }

    func testInt64AcceptsNumbersAndStrings() {
        XCTAssertEqual(BaiduPanDriver.int64(14), 14)
        XCTAssertEqual(BaiduPanDriver.int64("14"), 14)
        XCTAssertNil(BaiduPanDriver.int64(nil))
        XCTAssertNil(BaiduPanDriver.int64("abc"))
    }

    // MARK: - HTTP 状态 → 失败分类

    private func response(_ status: Int, _ body: String) -> PlatformHTTP.Response {
        PlatformHTTP.Response(status: status, body: body, headers: [:], cookies: [:])
    }

    func testStatus401IsSessionExpired() {
        XCTAssertThrowsError(try BaiduPanDriver.json(response(401, "Unauthorized"))) { error in
            XCTAssertEqual(BaiduPanDriver.failureKind(error), .sessionExpired)
            XCTAssertEqual(BaiduPanDriver.failure(from: error).errorKind, .sessionExpired)
        }
    }

    func testStatus403IsRiskBlockedNotReLogin() {
        // 403 是风控，判成掉登录会让用户在完全正常的登录态下反复重登。
        XCTAssertThrowsError(try BaiduPanDriver.json(response(403, "Forbidden"))) { error in
            XCTAssertEqual(BaiduPanDriver.failureKind(error), .riskBlocked)
        }
    }

    func testStatus429IsRateLimited() {
        XCTAssertThrowsError(try BaiduPanDriver.json(response(429, ""))) { error in
            XCTAssertEqual(BaiduPanDriver.failureKind(error), .rateLimited)
        }
    }

    func testStatus500IsServerChanged() {
        XCTAssertThrowsError(try BaiduPanDriver.json(response(500, "<html>oops</html>"))) { error in
            XCTAssertEqual(BaiduPanDriver.failureKind(error), .serverChanged)
        }
    }

    func testNonJSONBodyIsServerChanged() {
        XCTAssertThrowsError(try BaiduPanDriver.json(response(200, "<html>login</html>"))) { error in
            XCTAssertEqual(BaiduPanDriver.failureKind(error), .serverChanged)
        }
    }

    func testJSONBodyParses() throws {
        let json = try BaiduPanDriver.json(response(200, #"{"error_code":0,"result":{"points":14}}"#))
        XCTAssertEqual(BaiduPanDriver.int64((json["result"] as? [String: Any])?["points"]), 14)
    }

    func testNoCookiesMeansExpiredWithoutRequest() async {
        let account = PlatformAccount(
            platform: .baidupan,
            accountId: "0123456789abcdef",
            displayName: "百度网盘账号",
            cookies: [:],
            addedAt: Date(),
            enabled: true
        )
        let result = await BaiduPanDriver().runDaily(account, options: ["growth", "answer", "points"])
        XCTAssertFalse(result.success)
        XCTAssertEqual(result.errorKind, .sessionExpired)
    }

    // MARK: - 平台能力开关（新增平台必须一次接全）

    func testPlatformCapabilitySwitches() {
        let kind = PlatformKind.baidupan
        XCTAssertEqual(kind.label, "百度网盘")
        XCTAssertTrue(kind.available, "available 漏接会显示「未移植」且一键签到静默跳过")
        XCTAssertEqual(kind.taskSlots, ["growth", "answer", "points"])
        XCTAssertEqual(kind.taskTitles["growth"], "成长值签到")
        XCTAssertEqual(kind.taskTitles["answer"], "每日答题")
        XCTAssertEqual(kind.taskTitles["points"], "积分签到")
        // 三槽都能跑，非会员由业务码判 skip，不靠默认关开关。
        XCTAssertTrue(kind.defaultOffSlots.isEmpty)
        XCTAssertEqual(kind.balanceUnit, "积分")
        XCTAssertEqual(kind.loginMethods, [.web])
        XCTAssertFalse(kind.symbol.isEmpty)
    }

    func testRegistryReturnsBaiduPanDriver() {
        let driver = PlatformRegistry.driver(for: .baidupan)
        XCTAssertNotNil(driver)
        XCTAssertTrue(driver is BaiduPanDriver)
        XCTAssertEqual(BaiduPanDriver.platform, .baidupan)
    }

    func testAllCasesEncodeRoundTrip() throws {
        // 新 case 必须能 Codable 往返，否则写进账号 JSON 会读不回来。
        let data = try JSONEncoder().encode(PlatformKind.baidupan)
        XCTAssertEqual(String(data: data, encoding: .utf8), "\"baidupan\"")
        XCTAssertEqual(try JSONDecoder().decode(PlatformKind.self, from: data), .baidupan)
    }
}
