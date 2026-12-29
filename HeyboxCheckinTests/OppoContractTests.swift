import XCTest
@testable import HeyboxCheckin

/// OPPO 商城契约：信封解析、活动发现、DSL 解析与签到 / 累计奖的分界。
///
/// 移植自上游 `OppoContractTest.kt` 的纯逻辑部分（上游那份的响应形状来自
/// 2026-12-28 的公开实现 AutoOPPO / QL_TimingScript / rh-docs，全部是测试假值，
/// **尚未用真实账号复核**；平台改版时先改夹具再改驱动）。
final class OppoContractTests: XCTestCase {

    // MARK: - 夹具（与上游 app/src/test/resources/fixtures/oppo/ 对齐）

    private let advertJSON = #"""
    {
      "code": 200,
      "data": [
        {
          "id": 1310,
          "title": "福利专区",
          "details": [
            {
              "id": 63960,
              "title": "积分商城",
              "link": "https://hd.opposhop.cn/bp/b371ce270f7509f0?uc=qiandao&messageListId=13&nightModelEnable=true&us=minishouye&um=fulizhuanqu",
              "status": true
            },
            {
              "id": 63961,
              "title": "积分换好礼",
              "link": "https://hd.opposhop.cn/bp/0000000000000000",
              "status": true
            }
          ]
        }
      ]
    }
    """#

    private let activityHTML = #"""
    <!DOCTYPE html>
    <html>
    <head><title>积分商城</title></head>
    <body>
    <div id="app"></div>
    <script>
    window.__APP__ = {"business":"mall","scoreId":{"creditsAddActionId":"ADD-1","creditsDeductActionId":"DED-1"}};
    window.__DSL__ = {"activityId":"JIMU-1","cmps":["Header-1","SignIn-putong","SignIn-yinka","SignIn-jinzuan","Task-list","Raffle-main"],"byId":{"SignIn-putong":{"attr":{"activityInfo":{"activityId":"ACT-PUTONG"}}},"SignIn-yinka":{"attr":{"activityInfo":{"activityId":"ACT-YINKA"}}},"SignIn-jinzuan":{"attr":{"activityInfo":{"activityId":"ACT-JINZUAN"}}},"Task-list":{"attr":{"taskActivityInfo":{"activityId":"ACT-TASK"}}},"Raffle-main":{"attr":{"activityInformation":{"raffleId":"RAFFLE-1"}}}}};
    </script>
    </body>
    </html>
    """#

    private let activitySingleHTML = #"""
    <!DOCTYPE html>
    <html>
    <head><title>积分商城</title></head>
    <body>
    <div id="app"></div>
    <script>
    window.__DSL__ = {"activityId":"JIMU-2","cmps":["Header-1","SignIn-only"],"byId":{"SignIn-only":{"attr":{"activityInfo":{"activityId":"ACT-ONLY"}}}}};
    </script>
    </body>
    </html>
    """#

    private let activityNoDSLHTML = #"""
    <!DOCTYPE html>
    <html>
    <head><title>积分商城</title></head>
    <body>
    <div id="app">活动已结束</div>
    <script>
    window.__APP__ = {};
    </script>
    </body>
    </html>
    """#

    // MARK: - 信封解析

    func testParseCommonReadsJSONEnvelope() {
        let common = OppoDriver.parseCommon(#"{"code":200,"message":"success","data":{"awardValue":5}}"#)
        XCTAssertEqual(common.code, 200)
        XCTAssertEqual(common.message, "success")
        XCTAssertTrue(common.ok)
        XCTAssertEqual(OppoDriver.longOrNull(common.json?["data"] as? [String: Any], "awardValue"), 5)
    }

    func testParseCommonFallsBackToErrMsgAndErrorMessage() {
        let err = OppoDriver.parseCommon(#"{"code":403,"message":"用户未登录","errMsg":"用户未登录","errorMessage":"用户未登录","data":null}"#)
        XCTAssertEqual(err.code, 403)
        XCTAssertEqual(err.message, "用户未登录")
        XCTAssertFalse(err.ok)

        let second = OppoDriver.parseCommon(#"{"code":403,"errorMessage":"authenticate fail"}"#)
        XCTAssertEqual(second.code, 403)
        XCTAssertEqual(second.message, "authenticate fail")

        let third = OppoDriver.parseCommon(#"{"code":400,"msg":"活动不存在"}"#)
        XCTAssertEqual(third.message, "活动不存在")
    }

    func testParseCommonReadsXMLEnvelopeAndStringCode() {
        let xml = OppoDriver.parseCommon("<CommonResult><code>403</code><message>用户未登录</message></CommonResult>")
        XCTAssertEqual(xml.code, 403)
        XCTAssertEqual(xml.message, "用户未登录")
        XCTAssertNil(xml.json)

        let xmlErr = OppoDriver.parseCommon("<CommonResult><code>500</code><errMsg>系统繁忙</errMsg></CommonResult>")
        XCTAssertEqual(xmlErr.code, 500)
        XCTAssertEqual(xmlErr.message, "系统繁忙")

        let stringCode = OppoDriver.parseCommon(#"{"code":"200","msg":"ok"}"#)
        XCTAssertEqual(stringCode.code, 200)
        XCTAssertTrue(stringCode.ok)
    }

    func testLongAndIntReadNumbersAndTrimmedStrings() {
        let json: [String: Any] = ["a": 268, "b": " 5 ", "c": "null", "d": NSNull()]
        XCTAssertEqual(OppoDriver.longOrNull(json, "a"), 268)
        XCTAssertEqual(OppoDriver.intOrNull(json, "a"), 268)
        XCTAssertEqual(OppoDriver.longOrNull(json, "b"), 5)
        XCTAssertNil(OppoDriver.longOrNull(json, "c"))
        XCTAssertNil(OppoDriver.longOrNull(json, "d"))
        XCTAssertNil(OppoDriver.longOrNull(json, "missing"))
        XCTAssertNil(OppoDriver.stringOrNull(json, "c"))
        XCTAssertNil(OppoDriver.stringOrNull(json, "d"))
        XCTAssertNil(OppoDriver.stringOrNull(json, "empty"))
        XCTAssertEqual(OppoDriver.stringOrNull(["name": " 测试用户 "], "name"), "测试用户")
    }

    // MARK: - 活动发现

    func testActivityURLPrefersPointsMallEntry() throws {
        let json = try XCTUnwrap(OppoDriver.dictionary(advertJSON))
        let link = OppoDriver.activityURL(fromAdvert: json)
        XCTAssertEqual(
            link,
            "https://hd.opposhop.cn/bp/b371ce270f7509f0?uc=qiandao&messageListId=13&nightModelEnable=true&us=minishouye&um=fulizhuanqu"
        )
    }

    func testActivityURLNormalizesRelativeLinks() {
        let json: [String: Any] = ["data": [["title": "积分商城", "link": "/bp/abc"]]]
        XCTAssertEqual(OppoDriver.activityURL(fromAdvert: json), "https://hd.opposhop.cn/bp/abc")

        let bare: [String: Any] = ["data": [["name": "签到活动", "jumpUrl": "/bp/xyz"]]]
        XCTAssertEqual(OppoDriver.activityURL(fromAdvert: bare), "https://hd.opposhop.cn/bp/xyz")

        // 不带斜杠的「bp/xyz」不命中 /bp/，与上游 collectLinks 的过滤口径一致
        let noSlash: [String: Any] = ["data": [["title": "积分商城", "link": "bp/xyz"]]]
        XCTAssertNil(OppoDriver.activityURL(fromAdvert: noSlash))

        let none: [String: Any] = ["data": [["title": "没有链接"]]]
        XCTAssertNil(OppoDriver.activityURL(fromAdvert: none))
    }

    // MARK: - DSL 解析

    func testExtractAssignedJSONReadsDSLAndAPP() throws {
        let dsl = try XCTUnwrap(OppoDriver.extractAssignedJSON(html: activityHTML, marker: "window.__DSL__"))
        XCTAssertEqual(dsl["activityId"] as? String, "JIMU-1")
        let app = try XCTUnwrap(OppoDriver.extractAssignedJSON(html: activityHTML, marker: "window.__APP__"))
        XCTAssertEqual(app["business"] as? String, "mall")
        let scoreId = try XCTUnwrap(app["scoreId"] as? [String: Any])
        XCTAssertEqual(scoreId["creditsAddActionId"] as? String, "ADD-1")
    }

    func testExtractAssignedJSONReturnsNilWhenMissing() {
        XCTAssertNil(OppoDriver.extractAssignedJSON(html: activityNoDSLHTML, marker: "window.__DSL__"))
        XCTAssertNotNil(OppoDriver.extractAssignedJSON(html: activityNoDSLHTML, marker: "window.__APP__"))
    }

    func testExtractAssignedJSONHandlesBracesInsideStrings() throws {
        let html = #"<script>window.__DSL__ = {"activityId":"A{1}","note":"} 不是结尾 \" 引号","n":1};</script>"#
        let dsl = try XCTUnwrap(OppoDriver.extractAssignedJSON(html: html, marker: "window.__DSL__"))
        XCTAssertEqual(dsl["activityId"] as? String, "A{1}")
        XCTAssertEqual(dsl["note"] as? String, "} 不是结尾 \" 引号")
        XCTAssertEqual(dsl["n"] as? Int, 1)
    }

    func testSignInCandidatesFollowComponentOrder() throws {
        let dsl = try XCTUnwrap(OppoDriver.extractAssignedJSON(html: activityHTML, marker: "window.__DSL__"))
        XCTAssertEqual(OppoDriver.signInCandidates(dsl), ["ACT-PUTONG", "ACT-YINKA", "ACT-JINZUAN"])
    }

    func testSignInCandidatesSingleComponent() throws {
        let dsl = try XCTUnwrap(OppoDriver.extractAssignedJSON(html: activitySingleHTML, marker: "window.__DSL__"))
        XCTAssertEqual(OppoDriver.signInCandidates(dsl), ["ACT-ONLY"])
    }

    func testSignInCandidatesFallbackToByIdKeysWhenCmpsHasNoNames() {
        // cmps 里没有含 SignIn 的字符串（如对象数组）时，直接扫 byId 的键；与上游同口径
        let json = #"{"cmps":[{"name":"Header"}],"byId":{"SignIn-putong":{"attr":{"activityInfo":{"activityId":"ACT-PUTONG"}}},"Header-1":{"attr":{}}}}"#
        let dsl = OppoDriver.dictionary(json) ?? [:]
        XCTAssertEqual(OppoDriver.signInCandidates(dsl), ["ACT-PUTONG"])
        XCTAssertTrue(OppoDriver.signInCandidates(["cmps": ["Header-1"]]).isEmpty)
        XCTAssertTrue(OppoDriver.signInCandidates(["byId": ["SignIn-x": ["attr": ["activityInfo": ["activityId": "ACT-X"]]]]]).isEmpty)
    }

    // MARK: - 累计奖 / 请求体 / 摘要

    func testMatchAwardOnlyWhenDaysHitExactly() {
        let awards: [Any] = [
            ["awardId": "AWARD-7", "signDayNum": 7],
            ["awardId": "AWARD-14", "signDayNum": 14],
            ["awardId": "AWARD-21", "signDayNum": 21],
            ["awardId": "AWARD-28", "signDayNum": 28],
        ]
        XCTAssertEqual(OppoDriver.matchAward(awards, days: 7), "AWARD-7")
        let miss: [Any] = [["awardId": "AWARD-14", "signDayNum": 14]]
        XCTAssertNil(OppoDriver.matchAward(miss, days: 12))
        XCTAssertNil(OppoDriver.matchAward(nil, days: 7))
        XCTAssertNil(OppoDriver.matchAward(awards, days: nil))
    }

    func testBuildSignBodyCarriesOptionalFields() {
        let full = OppoDriver.buildSignBody(activityId: "ACT-PUTONG", business: "mall", creditsAddActionId: "ADD-1")
        XCTAssertTrue(full.contains("\"activityId\":\"ACT-PUTONG\""))
        XCTAssertTrue(full.contains("\"business\":\"mall\""))
        XCTAssertTrue(full.contains("\"creditsAddActionId\":\"ADD-1\""))

        let minimal = OppoDriver.buildSignBody(activityId: "ACT-ONLY", business: nil, creditsAddActionId: "  ")
        XCTAssertTrue(minimal.contains("\"activityId\":\"ACT-ONLY\""))
        XCTAssertFalse(minimal.contains("business"))
        XCTAssertFalse(minimal.contains("creditsAddActionId"))
    }

    func testSummaryMatchesUpstreamWording() {
        XCTAssertEqual(
            OppoDriver.summary(already: false, points: 5, days: 12, award: nil, balance: 268),
            "OPPO商城 签到成功 · +5 积分 · 累计 12 天 · 积分余额 268"
        )
        let already = OppoDriver.summary(already: true, points: nil, days: 12, award: nil, balance: 268)
        XCTAssertTrue(already.hasPrefix("OPPO商城 今日已签到"))
        XCTAssertFalse(already.contains("积分 ·"))
        let award = OppoDriver.summary(already: false, points: 0, days: 7, award: "包邮券", balance: nil)
        XCTAssertTrue(award.contains("领取 包邮券"))
        XCTAssertFalse(award.contains("+0 积分"))
        XCTAssertFalse(award.contains("积分余额"))
    }

    func testRewardsOnlyIncludePositivePointsAndDays() {
        XCTAssertEqual(OppoDriver.rewards(points: 5, days: 12), ["signed": 1, "points": 5, "days": 12])
        XCTAssertEqual(OppoDriver.rewards(points: 0, days: 0), ["signed": 1])
        XCTAssertEqual(OppoDriver.rewards(points: nil, days: nil), ["signed": 1])
    }

    // MARK: - 渠道 Cookie / 登录文案 / 失败分类

    func testWithChannelInjectsDefaultsWithoutOverwriting() {
        var base = OppoDriver.withChannel(["sessionid": "S-1"])
        XCTAssertEqual(base["source_type"], "504")
        XCTAssertEqual(base["s_channel"], "h5_m")

        let kept = OppoDriver.withChannel(["source_type": "777", "s_channel": "custom"])
        XCTAssertEqual(kept["source_type"], "777")
        XCTAssertEqual(kept["s_channel"], "custom")

        base["source_type"] = "  "
        XCTAssertEqual(OppoDriver.withChannel(base)["source_type"], "504")
    }

    func testSessionMessageOnlyMatchesAuthWording() {
        XCTAssertTrue(OppoDriver.isSessionMessage("用户未登录"))
        XCTAssertTrue(OppoDriver.isSessionMessage("请先登录后再操作"))
        XCTAssertTrue(OppoDriver.isSessionMessage("登录已失效"))
        XCTAssertFalse(OppoDriver.isSessionMessage("活动不存在"))
        XCTAssertFalse(OppoDriver.isSessionMessage("今日已签到"))
        XCTAssertFalse(OppoDriver.isSessionMessage(""))
    }

    func testFailureKindMapping() {
        XCTAssertEqual(OppoDriver.failureKind(OppoDriver.OppoError.http(401)), .sessionExpired)
        // OPPO 商城的 403 是 isLogin 回「未登录」，不是风控
        XCTAssertEqual(OppoDriver.failureKind(OppoDriver.OppoError.http(403)), .sessionExpired)
        XCTAssertEqual(OppoDriver.failureKind(OppoDriver.OppoError.http(429)), .rateLimited)
        XCTAssertEqual(OppoDriver.failureKind(OppoDriver.OppoError.http(500)), .serverChanged)
        XCTAssertEqual(OppoDriver.failureKind(OppoDriver.OppoError.http(404)), .unknown)
        XCTAssertEqual(OppoDriver.failureKind(OppoDriver.OppoError.message("x")), .unknown)
        XCTAssertEqual(OppoDriver.failureKind(URLError(.notConnectedToInternet)), .network)
        XCTAssertFalse(FailureKind.network.needsRelogin)
    }

    // MARK: - 平台接线（漏一个开关入口就会「未移植」）

    func testOppoPlatformWiring() {
        XCTAssertTrue(PlatformKind.oppo.available)
        XCTAssertEqual(PlatformKind.oppo.label, "OPPO商城")
        XCTAssertEqual(PlatformKind.oppo.taskSlots, ["checkin"])
        XCTAssertEqual(PlatformKind.oppo.taskTitles, ["checkin": "每日签到"])
        XCTAssertEqual(PlatformKind.oppo.loginMethods, [.web])
        XCTAssertEqual(PlatformKind.oppo.balanceUnit, "积分")
        XCTAssertTrue(PlatformKind.oppo.defaultOffSlots.isEmpty)
        XCTAssertFalse(PlatformKind.oppo.hasEligibilityCheck)
        XCTAssertTrue(PlatformDriverRegistryHasOppo())
    }

    private func PlatformDriverRegistryHasOppo() -> Bool {
        (PlatformRegistry.driver(for: .oppo) as? OppoDriver) != nil
    }
}