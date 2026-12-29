import XCTest
@testable import HeyboxCheckin

/// 槽级风控 / 人机验证暂停（0.28.1）：暂停中的任务不进分母、自动跳过、手动成功清暂停。
final class TaskPauseTests: XCTestCase {

    private var savedBackend: StoreBackend = UserDefaultsBackend()
    private let account = "bilibili:pause-test"

    override func setUp() {
        super.setUp()
        savedBackend = TaskPauseStore.backend
        TaskPauseStore.backend = MemoryBackend()
        TaskPauseStore.clearAll(account: account)
        RiskGuard.clear(account)
        BiliShareGuard.clearPause(account)
    }

    override func tearDown() {
        TaskPauseStore.clearAll(account: account)
        RiskGuard.clear(account)
        BiliShareGuard.clearPause(account)
        TaskPauseStore.backend = savedBackend
        super.tearDown()
    }

    private func record(_ tasks: [String: String]) -> PlatformDailyRecord {
        PlatformDailyRecord(
            account: account, day: "2026-12-29", tasks: tasks, summary: "",
            balance: nil, updatedAt: Date()
        )
    }

    func testPausedSlotLeavesDenominator() {
        let r = record(["watch": "finish", "manga": "finish", "share": "paused"])
        let p = r.progress(in: ["watch", "manga", "share"])

        XCTAssertEqual(p.total, 2, "暂停中的槽不计入分母（2/4 里的分享要剔掉）")
        XCTAssertEqual(p.done, 2)
        XCTAssertTrue(r.isPaused("share"))
        XCTAssertFalse(r.isSkipped("share"), "暂停和资格不适用是两回事")
    }

    func testAllPausedKeepsDenominatorNonZero() {
        let r = record(["checkin": "paused"])
        let p = r.progress(in: ["checkin"])

        XCTAssertEqual(p.total, 1, "全被暂停时保留原槽，避免显示 0/0")
        XCTAssertEqual(p.done, 0)
    }

    func testStorePauseEntryAndClear() {
        let until = Date().addingTimeInterval(7 * 86_400)
        TaskPauseStore.pause(account: account, slot: "vip", reason: "被 B 站风控拦截", until: until)

        XCTAssertEqual(TaskPauseStore.rawPausedSlots(account: account), ["vip"])
        XCTAssertEqual(TaskPauseStore.entry(account: account, slot: "vip")?.reason, "被 B 站风控拦截")
        XCTAssertNil(TaskPauseStore.entry(account: account, slot: "share"))

        TaskPauseStore.clear(account: account, slot: "vip")
        XCTAssertTrue(TaskPauseStore.rawPausedSlots(account: account).isEmpty)
    }

    func testExpiredPauseNoLongerActive() {
        TaskPauseStore.pause(account: account, slot: "vip", reason: "风控", until: Date().addingTimeInterval(-1))
        XCTAssertTrue(TaskPauseStore.rawPausedSlots(account: account).isEmpty)
        XCTAssertNil(TaskPauseStore.entry(account: account, slot: "vip"))
    }

    func testLegacyShareKeyStillCountedAndDescribed() {
        BiliShareGuard.pause(account)
        XCTAssertEqual(TaskPauseStore.rawPausedSlots(account: account), ["share"])
        XCTAssertEqual(TaskPauseStore.entry(account: account, slot: "share")?.reason, "被 B 站风控拦截")
    }

    func testRiskGuardPausesAllEnabledSlots() {
        let id = "test-risk-\(UUID().uuidString)"
        defer { RiskGuard.clear(id) }
        RiskGuard.pause(id, reason: .riskBlocked)
        let paused = TaskPauseStore.pausedSlots(accountId: id, platform: .bilibili)
        XCTAssertTrue(paused.contains("watch"))
        XCTAssertTrue(paused.contains("manga"))
        XCTAssertTrue(paused.contains("vip"))
        XCTAssertFalse(paused.contains("share"), "默认关掉的槽不算启用，不该被账号级暂停带进来")
    }

    func testReconcileClearsFinishedButKeepsPaused() {
        TaskPauseStore.pause(account: account, slot: "vip", reason: "风控", until: Date().addingTimeInterval(3600))
        TaskPauseStore.pause(account: account, slot: "watch", reason: "风控", until: Date().addingTimeInterval(3600))
        let result = PlatformRunResult(success: true, summary: "", tasks: ["vip": .paused, "watch": .finish])

        TaskPauseStore.reconcile(account: account, result: result)

        XCTAssertEqual(TaskPauseStore.rawPausedSlots(account: account), ["vip"])
    }

    func testRecoveryTextDistinguishesMidnightAndDays() {
        let now = Date()
        let midnight = TaskPauseStore.endOfToday(now: now)
        XCTAssertEqual(
            TaskPauseStore.recoveryText(untilMs: Int64(midnight.timeIntervalSince1970 * 1000), now: now),
            "明天 0 点自动恢复"
        )
        let week = now.addingTimeInterval(7 * 86_400)
        XCTAssertEqual(
            TaskPauseStore.recoveryText(untilMs: Int64(week.timeIntervalSince1970 * 1000), now: now),
            "约 7 天后恢复"
        )
    }

    func testBilibiliVipOutcomeSeparatesRiskFromFailure() {
        XCTAssertEqual(
            BilibiliDriver.vipOutcome(status: 403, isJSON: false, code: 0, message: ""),
            .blocked("被 B 站风控拦截（HTTP 403）")
        )
        XCTAssertEqual(
            BilibiliDriver.vipOutcome(status: 200, isJSON: true, code: -403, message: "账号异常"),
            .blocked("账号异常")
        )
        XCTAssertEqual(
            BilibiliDriver.vipOutcome(status: 200, isJSON: true, code: -101, message: "风控拦截"),
            .blocked("风控拦截")
        )
        XCTAssertEqual(
            BilibiliDriver.vipOutcome(status: 200, isJSON: true, code: 0, message: ""),
            .ok
        )
        XCTAssertEqual(
            BilibiliDriver.vipOutcome(status: 200, isJSON: true, code: -101, message: "账号未登录"),
            .failed("账号未登录")
        )
        XCTAssertEqual(
            BilibiliDriver.vipOutcome(status: 200, isJSON: false, code: 0, message: ""),
            .failed("返回异常")
        )
        // 非年度大会员：B 站回 6034010 或文案点明年度大会员 → 不适用，不记失败
        XCTAssertEqual(
            BilibiliDriver.vipOutcome(status: 200, isJSON: true, code: 6034010, message: "会员状态异常"),
            .notEligible("需要年度大会员")
        )
        XCTAssertEqual(
            BilibiliDriver.vipOutcome(status: 200, isJSON: true, code: 400, message: "仅年度大会员可领取"),
            .notEligible("需要年度大会员")
        )
    }

    func testCountableSlotsFallsBackWhenAllPaused() {
        let all: Set<String> = ["a", "b"]
        XCTAssertEqual(TaskPauseStore.countableSlots(all, excluding: []), all)
        XCTAssertEqual(TaskPauseStore.countableSlots(all, excluding: ["b"]), ["a"])
        XCTAssertEqual(TaskPauseStore.countableSlots(all, excluding: all), all, "全暂停保留原槽")
        XCTAssertEqual(TaskPauseStore.countableSlots([], excluding: all), [])
    }
}