import XCTest
@testable import HeyboxCheckin

/// 完成度分母：关掉的任务、今天不适用的任务（没开通大会员、没绑角色）都不该进分母，
/// 否则账号永远「差一项」。这些是 0.23 那轮真实出过的 bug，锁在这里。
final class ProgressDenominatorTests: XCTestCase {

    private func record(_ tasks: [String: String]) -> PlatformDailyRecord {
        PlatformDailyRecord(
            account: "bilibili:1",
            day: "2026-12-27",
            tasks: tasks,
            summary: "",
            balance: nil,
            updatedAt: Date()
        )
    }

    func testSkippedSlotLeavesDenominator() {
        let r = record(["sign": "finish", "watch": "finish", "vip": "skip"])
        let slots: Set<String> = ["sign", "watch", "vip"]

        let p = r.progress(in: slots)
        XCTAssertEqual(p.total, 2, "今天不适用的槽不该进分母")
        XCTAssertEqual(p.done, 2)
        XCTAssertTrue(r.isSkipped("vip"))
        XCTAssertEqual(r.countedSlots(slots), ["sign", "watch"])
    }

    func testDisabledSlotNotCounted() {
        let r = record(["sign": "finish", "watch": "finish", "share": "finish"])
        let p = r.progress(in: ["sign"])

        XCTAssertEqual(p.total, 1, "用户关掉的任务不该拖累分母")
        XCTAssertEqual(p.done, 1)
    }

    func testExecutedSlotCountsInDenominatorButNotDone() {
        let r = record(["sign": "finish", "watch": "executed"])
        let p = r.progress(in: ["sign", "watch"])

        XCTAssertEqual(p.total, 2, "执行过但没完成，仍应留在分母里")
        XCTAssertEqual(p.done, 1)
    }

    func testDoneCountRespectsSlots() {
        let r = record(["sign": "finish", "watch": "finish"])

        XCTAssertEqual(r.doneCount, 2)
        XCTAssertEqual(r.doneCount(in: ["sign"]), 1, "只算启用中的槽")
        XCTAssertEqual(r.doneCount(in: []), 0)
    }

    /// 全部完成才叫「今日已完成」；跳过的那项不参与。
    func testAllCountedDoneWhenSkippedLeftOut() {
        let r = record(["sign": "finish", "vip": "skip"])
        let p = r.progress(in: ["sign", "vip"])

        XCTAssertEqual(p.done, p.total)
    }
}
