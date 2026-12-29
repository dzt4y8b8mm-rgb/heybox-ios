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

    /// 0.25.1：百度网盘三行里有一行是 skip 时，界面上不能再把它画成绿勾——
    /// 它不算完成、不进分母，页面显示 2/2（两绿 + 一行「不适用」）。
    func testSkippedSlotIsNotDone() {
        let r = record(["growth": "skip", "answer": "finish", "points": "finish"])
        let slots: Set<String> = ["growth", "answer", "points"]

        XCTAssertFalse(r.isDone("growth"), "跳过的槽不是完成，不能画绿勾")
        XCTAssertEqual(r.doneCount(in: slots), 2, "分母和分子都不把 skip 算进去")
        let p = r.progress(in: slots)
        XCTAssertEqual(p.done, 2)
        XCTAssertEqual(p.total, 2)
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

    func testPausedSlotLeavesDenominator() {
        let r = record(["watch": "finish", "manga": "finish", "vip": "finish", "share": "paused"])
        let p = r.progress(in: ["watch", "manga", "vip", "share"])

        XCTAssertEqual(p.total, 3, "暂停中的分享不计入分母，2/4 应变成 3/3")
        XCTAssertEqual(p.done, 3)
    }

    func testAllPausedDoesNotBecomeZeroSlots() {
        let r = record(["share": "paused"])
        let p = r.progress(in: ["share"])

        XCTAssertEqual(p.total, 1, "全部暂停时保留原槽，避免 0/0")
        XCTAssertEqual(p.done, 0)
    }
}
