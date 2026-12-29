import XCTest
@testable import HeyboxCheckin

/// 0.27.1 审查打回批次的纯逻辑守门测试。
final class ReviewFixTests: XCTestCase {

    // MARK: - B 站：全失败 success=false，skip 不误伤

    func testBilibiliAllFailedIsNotSuccess() {
        XCTAssertFalse(
            BilibiliDriver.overallSuccess(
                tasks: ["watch": .executed, "share": .executed],
                options: ["watch", "share"]
            ),
            "选中的槽一个都没成、全是失败 → 整次不算成功"
        )
        XCTAssertFalse(
            BilibiliDriver.overallSuccess(
                tasks: ["vip": .skip, "share": .executed],
                options: ["vip", "share"]
            ),
            "不适用槽不算成：其余失败时仍是全失败"
        )
    }

    func testBilibiliPartialOrAllSkipIsSuccess() {
        XCTAssertTrue(
            BilibiliDriver.overallSuccess(
                tasks: ["watch": .finish, "share": .executed],
                options: ["watch", "share"]
            ),
            "部分成功仍算成功（和贴吧/微博口径一致）"
        )
        XCTAssertTrue(
            BilibiliDriver.overallSuccess(
                tasks: ["vip": .skip],
                options: ["vip"]
            ),
            "全 skip（没开大会员）不算失败"
        )
        XCTAssertTrue(
            BilibiliDriver.overallSuccess(
                tasks: ["watch": .waiting, "share": .waiting],
                options: []
            ),
            "没请求任何槽不算失败"
        )
        XCTAssertTrue(
            BilibiliDriver.overallSuccess(
                tasks: ["vip": .paused, "share": .paused],
                options: ["vip", "share"]
            ),
            "风控暂停（paused）不是失败，不算全失败"
        )
    }
}
