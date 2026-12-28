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

    func testHasEligibilityCheckCoversExactlySevenPlatforms() {
        let expected: [PlatformKind] = [.mihoyo, .kuro, .tieba, .skland, .bilibili, .baidupan, .workbuddy]
        for platform in PlatformKind.allCases {
            XCTAssertEqual(platform.hasEligibilityCheck, expected.contains(platform),
                           "\(platform.rawValue) 的资格检测开关和 PlatformCheckinService.eligibility 要对得上")
        }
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
}