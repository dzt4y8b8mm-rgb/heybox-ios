import XCTest
@testable import HeyboxCheckin

/// 记录合并：同一天重复执行只该「补上完成的项」，不该把已经完成的项冲掉。
/// 第 4 项（存储串行化）会改写入方式，这些用例要一直绿着。
final class RecordMergeTests: XCTestCase {

    /// PlatformRecordStore 的 UserDefaults 键（那边是 private，这里按字面值清理）。
    private let platformKey = "platform-day-records"

    override func setUp() {
        super.setUp()
        RecordStore.clear()
        UserDefaults.standard.removeObject(forKey: platformKey)
    }

    override func tearDown() {
        RecordStore.clear()
        UserDefaults.standard.removeObject(forKey: platformKey)
        super.tearDown()
    }

    // MARK: - 小黑盒

    func testHeyboxMergeKeepsEarlierDoneFlags() {
        var first = CheckinOutcome(ok: true, message: "第一轮", coin: 30, exp: 5, streak: 2)
        first.results = [.sign: .done, .sharePost: .done]
        RecordStore.merge(outcome: first, account: "1001")

        var second = CheckinOutcome(ok: true, message: "第二轮")
        second.results = [.shareComment: .done]
        let record = RecordStore.merge(outcome: second, account: "1001")

        XCTAssertTrue(record.signDone, "第一轮做完的签到被第二轮冲掉了")
        XCTAssertTrue(record.postDone, "第一轮做完的分享帖子被第二轮冲掉了")
        XCTAssertTrue(record.commentDone)
        XCTAssertFalse(record.gameDone)

        // 第二轮没拿到币和经验的数值，不该把已有数字清成 0。
        XCTAssertEqual(record.coin, 30)
        XCTAssertEqual(record.exp, 5)
        XCTAssertEqual(record.streak, 2)
        // 摘要取最新一次。
        XCTAssertEqual(record.message, "第二轮")
    }

    func testHeyboxMergeIsIdempotentForSameOutcome() {
        var outcome = CheckinOutcome(ok: true, message: "同样的结果")
        outcome.results = [.sign: .done]
        RecordStore.merge(outcome: outcome, account: "1001")
        let record = RecordStore.merge(outcome: outcome, account: "1001")

        XCTAssertEqual(record.signDone, true)
        XCTAssertEqual(record.doneCount, 1)
        XCTAssertEqual(RecordStore.all().count, 1, "同一天同一账号只该有一条记录")
    }

    /// 旧版本存下的记录缺字段时，解码要按默认值补，而不是整批丢掉。
    func testLegacyRecordWithoutNewFieldsStillDecodes() throws {
        let legacy = #"[{"account":"1001","day":"2026-12-01","signDone":true}]"#
        let data = try XCTUnwrap(legacy.data(using: .utf8))
        UserDefaults.standard.set(data, forKey: "heybox-day-records")

        let list = RecordStore.all()
        XCTAssertEqual(list.count, 1)
        XCTAssertEqual(list.first?.signDone, true)
        XCTAssertEqual(list.first?.coin, 0, "缺的数值字段应该补默认值")
        XCTAssertEqual(list.first?.message, "")
    }

    // MARK: - 平台记录

    func testPlatformMergeNeverDowngradesFinish() {
        var first = PlatformRunResult(success: true, summary: "第一轮")
        first.tasks = ["sign": .finish, "watch": .executed]
        PlatformRecordStore.merge(first, account: "bilibili:1")

        var second = PlatformRunResult(success: true, summary: "第二轮")
        second.tasks = ["sign": .waiting, "watch": .skip]
        let record = PlatformRecordStore.merge(second, account: "bilibili:1")

        XCTAssertTrue(record.isDone("sign"), "已完成的槽不能被后续的 waiting 覆盖")
        XCTAssertEqual(record.tasks["watch"], PlatformTaskState.skip.rawValue)
        XCTAssertEqual(record.summary, "第二轮")
    }

    /// 手动打开一个被判「今天不适用」的任务时，要把跳过标记撤掉，
    /// 否则界面上开着、分母里却还当它不存在。
    func testClearSkipRestoresSlot() {
        var result = PlatformRunResult(success: true, summary: "")
        result.tasks = ["vip": .skip]
        PlatformRecordStore.merge(result, account: "bilibili:1")
        XCTAssertEqual(PlatformRecordStore.today(account: "bilibili:1")?.isSkipped("vip"), true)

        PlatformRecordStore.clearSkip(account: "bilibili:1", slot: "vip")
        XCTAssertEqual(PlatformRecordStore.today(account: "bilibili:1")?.isSkipped("vip"), false)
    }
}
