import XCTest
@testable import HeyboxCheckin

/// 0.26.0 槽资格检测：会员 / 绑定这类门槛先只读检测，没资格标「不适用」、不进分母、自动跳过。
/// 这里锁住纯逻辑：三态语义、Codable 往返、哪些平台有资格检测、百度网盘「不是超会」的业务码判据。
final class EligibilityTests: XCTestCase {

    // MARK: - 三态语义

    func testNotEligibleSlotsExcludesUnknownAndEligible() {
        let report = EligibilityReport(slots: [
            "growth": .notEligible(reason: "需要超级会员"),
            "answer": .unknown,
            "points": .eligible,
        ])
        XCTAssertEqual(report.notEligibleSlots, ["growth"], "只有 notEligible 才是不适用；unknown 不算")
        XCTAssertEqual(report.slots["growth"]?.reason, "需要超级会员")
        XCTAssertNil(report.slots["answer"]?.reason)
        XCTAssertTrue(report.slots["growth"]?.isNotEligible == true)
        XCTAssertFalse(report.slots["answer"]?.isNotEligible == true)
        XCTAssertFalse(report.slots["points"]?.isNotEligible == true)
    }

    func testNotEligibleUnwrappedFromDenominator() {
        let report = EligibilityReport(slots: [
            "growth": .notEligible(reason: "需要超级会员"),
            "answer": .unknown,
            "points": .eligible,
        ])
        let enabled: Set<String> = ["growth", "answer", "points"]
        let counted = enabled.subtracting(report.notEligibleSlots)
        XCTAssertEqual(counted, ["answer", "points"], "不适用槽不进分母；unknown 照旧进分母")
    }

    func testHasVerdictsDistinguishesEmptyReport() {
        XCTAssertFalse(EligibilityReport().hasVerdicts, "什么都没查到不能覆盖当天已有结论")
        XCTAssertTrue(EligibilityReport(slots: ["vip": .unknown]).hasVerdicts)
    }

    // MARK: - 缓存往返（DailyCache 按天整份存 EligibilityReport）

    func testEligibilityReportCodableRoundTrip() throws {
        var report = EligibilityReport()
        report.slots = [
            "vip": .notEligible(reason: "需要大会员"),
            "checkin": .eligible,
            "other": .unknown,
        ]
        report.rows = [EligibilityRow(id: "vip", label: "大会员", bound: false, detail: "未开通：大会员权益不适用")]
        report.needsStoken = true

        let data = try JSONEncoder().encode(report)
        let decoded = try JSONDecoder().decode(EligibilityReport.self, from: data)
        XCTAssertEqual(decoded, report)
        XCTAssertEqual(decoded.slots["vip"]?.reason, "需要大会员")
        XCTAssertEqual(decoded.notEligibleSlots, ["vip"])
        XCTAssertTrue(decoded.needsStoken)
    }

    // MARK: - 平台覆盖

    func testHasEligibilityCheckCoversExactlyNinePlatforms() {
        let expected: [PlatformKind] = [
            .mihoyo, .kuro, .tieba, .skland, .bilibili, .baidupan, .workbuddy, .netease, .weibo,
        ]
        for platform in PlatformKind.allCases {
            XCTAssertEqual(platform.hasEligibilityCheck, expected.contains(platform),
                           "\(platform.rawValue) 的资格检测开关和 PlatformCheckinService.eligibility 要对得上")
        }
    }

    // MARK: - B 站大会员权益：只有年度及以上大会员可领（0.28.2 真机反馈）

    func testBilibiliAnnualVipOnlyEligibility() {
        // 月度大会员：不是年度 → 不适用，不进分母，不能当成可领
        let monthly = BilibiliDriver.vipEligibility(
            isLogin: true, isVip: true, vipType: 1, vipLabel: "月度大会员"
        )
        XCTAssertEqual(monthly.slots["vip"], .notEligible(reason: "需要年度大会员"))
        XCTAssertEqual(monthly.notEligibleSlots, ["vip"])
        XCTAssertFalse(monthly.rows.first?.bound ?? true)
        // 年度大会员：可领
        let annual = BilibiliDriver.vipEligibility(
            isLogin: true, isVip: true, vipType: 2, vipLabel: "年度大会员"
        )
        XCTAssertEqual(annual.slots["vip"], .eligible)
        XCTAssertTrue(annual.notEligibleSlots.isEmpty)
        XCTAssertTrue(annual.rows.first?.bound ?? false)
        // 没开大会员：沿用「需要大会员」
        let none = BilibiliDriver.vipEligibility(
            isLogin: true, isVip: false, vipType: 0, vipLabel: ""
        )
        XCTAssertEqual(none.slots["vip"], .notEligible(reason: "需要大会员"))
        // type 字段缺失时用 label 兜底
        let labelFallback = BilibiliDriver.vipEligibility(
            isLogin: true, isVip: true, vipType: 0, vipLabel: "年度大会员"
        )
        XCTAssertEqual(labelFallback.slots["vip"], .eligible)
        // 未登录 / 查不到：空报告，不算不适用
        let guest = BilibiliDriver.vipEligibility(
            isLogin: false, isVip: false, vipType: 0, vipLabel: ""
        )
        XCTAssertTrue(guest.slots.isEmpty)
    }

    func testBilibiliNavParsesVipTypeAndLabel() {
        let monthly = dict(#"{"isLogin":true,"vip":{"status":1,"type":1,"label":{"text":"月度大会员"}}}"#)
        let m = BilibiliDriver.navInfo(from: monthly)
        XCTAssertTrue(m.isVip)
        XCTAssertEqual(m.vipType, 1)
        XCTAssertFalse(m.isAnnualVip)
        let annual = dict(#"{"isLogin":true,"vip":{"status":1,"type":2,"label":{"text":"年度大会员"}}}"#)
        let a = BilibiliDriver.navInfo(from: annual)
        XCTAssertTrue(a.isAnnualVip)
        let none = dict(#"{"isLogin":true,"vip":{"status":0,"type":0,"label":{"text":""}}}"#)
        XCTAssertFalse(BilibiliDriver.navInfo(from: none).isAnnualVip)
    }

    // MARK: - 百度网盘「不是超级会员」判据（照上游夹具）

    func testBaiduPanNotVipCodes() {
        // growth_status_no_member = {"error_code":10001,"error_msg":"not vip"}
        XCTAssertTrue(BaiduPanDriver.notVip(code: 10001, message: "not vip"))
        // growth_sign_not_allowed = {"error_code":421003,"error_msg":"signin not allow"}
        XCTAssertTrue(BaiduPanDriver.notVip(code: 421003, message: "signin not allow"))
        XCTAssertTrue(BaiduPanDriver.notVip(code: 421003, message: ""))
        XCTAssertTrue(BaiduPanDriver.notVip(code: nil, message: "Not VIP"))
        // 别的错误码（登录过期 -6、未知码、普通失败）不能判成「不是超会」
        XCTAssertFalse(BaiduPanDriver.notVip(code: -6, message: "账户已过期"))
        XCTAssertFalse(BaiduPanDriver.notVip(code: 500, message: "系统繁忙"))
        XCTAssertFalse(BaiduPanDriver.notVip(code: nil, message: ""))
    }

    // MARK: - 百度网盘「还是不是超级会员」的判据（0.26.1：不能用 signinlist 的 error_code == 0 判超会）

    private func dict(_ text: String) -> [String: Any] {
        let data = Data(text.utf8)
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    func testBaiduPanTemplateSuperVip() {
        // gettemplatevariable 的 result.is_svip / is_evip（f4pan / urldb 同款用法）
        XCTAssertEqual(
            BaiduPanDriver.templateSuperVip(dict(#"{"errno":0,"result":{"loginstate":1,"is_vip":"0","is_svip":"1"}}"#)),
            true
        )
        XCTAssertEqual(
            BaiduPanDriver.templateSuperVip(dict(#"{"errno":0,"result":{"is_vip":"0","is_svip":"0","is_evip":"0"}}"#)),
            false
        )
        XCTAssertEqual(
            BaiduPanDriver.templateSuperVip(dict(#"{"errno":0,"result":{"is_vip":1,"is_svip":0}}"#)),
            false,
            "普通会员不是超级会员"
        )
        XCTAssertEqual(BaiduPanDriver.templateSuperVip(dict(#"{"errno":0,"result":{"is_evip":"1"}}"#)), true)
        XCTAssertNil(
            BaiduPanDriver.templateSuperVip(dict(#"{"errno":0,"result":{}}"#)),
            "响应里没有会员身份字段 → 看不出，不能当成不是超会"
        )
    }

    func testBaiduPanMemberSuperVip() {
        // 上游 member_info 夹具：vip_type 2 = 超级会员
        XCTAssertEqual(
            BaiduPanDriver.memberSuperVip(dict(
                #"{"error_code":0,"data":{"level_info":{"current_level":7,"current_value":34567},"vip_type":2}}"#
            )),
            true
        )
        // 非超级会员：vip_type 0 / 1
        XCTAssertEqual(
            BaiduPanDriver.memberSuperVip(dict(
                #"{"error_code":0,"data":{"level_info":{"current_level":0,"current_value":0},"vip_type":0}}"#
            )),
            false
        )
        XCTAssertEqual(BaiduPanDriver.memberSuperVip(dict(#"{"error_code":0,"data":{"vip_type":1}}"#)), false)
        // Web 端口径：current_product.detail_cluster
        XCTAssertEqual(
            BaiduPanDriver.memberSuperVip(dict(#"{"error_code":0,"current_product":{"detail_cluster":"svip"}}"#)),
            true
        )
        XCTAssertEqual(
            BaiduPanDriver.memberSuperVip(dict(#"{"error_code":0,"current_product":{"detail_cluster":"vip"}}"#)),
            false
        )
        // product_infos：有效期内的 svip 才算
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(
            BaiduPanDriver.memberSuperVip(
                dict(#"{"error_code":0,"product_infos":[{"detail_cluster":"svip","end_time":1800000100}]}"#),
                now: now
            ),
            true
        )
        XCTAssertEqual(
            BaiduPanDriver.memberSuperVip(
                dict(#"{"error_code":0,"product_infos":[{"detail_cluster":"svip","end_time":1700000000}]}"#),
                now: now
            ),
            false
        )
        XCTAssertEqual(
            BaiduPanDriver.memberSuperVip(dict(#"{"error_code":0,"product_infos":[]}"#), now: now),
            false,
            "会员接口答了、没有任何会员产品 → 不是超会"
        )
        // 业务码明说不是：10001 not vip → false
        XCTAssertEqual(BaiduPanDriver.memberSuperVip(dict(#"{"error_code":10001,"error_msg":"not vip"}"#)), false)
        // 看不出（空 data / 登录过期 / 没见过的码）→ nil，不判「不适用」
        XCTAssertNil(BaiduPanDriver.memberSuperVip(dict(#"{"error_code":0,"data":{}}"#)))
        XCTAssertNil(BaiduPanDriver.memberSuperVip(dict(#"{"error_code":-6,"error_msg":"请先登录"}"#)))
        XCTAssertNil(BaiduPanDriver.memberSuperVip(dict(#"{"error_code":500,"error_msg":"系统繁忙"}"#)))
    }
}