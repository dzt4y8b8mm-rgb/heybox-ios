import XCTest
@testable import HeyboxCheckin

/// 风控 / 人机验证的当日暂停：停到 24:00、次日自动恢复、手动成功可清。
final class RiskGuardTests: XCTestCase {

    private let accountId = "risk-test-\(UUID().uuidString)"

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
        return calendar
    }

    override func tearDown() {
        RiskGuard.clear(accountId)
        super.tearDown()
    }

    func testPauseLastsUntilMidnightThenExpires() {
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 28, hour: 10, minute: 30))!
        let midnight = calendar.date(from: DateComponents(year: 2026, month: 12, day: 29, hour: 0, minute: 0))!

        RiskGuard.pause(accountId, reason: .riskBlocked, now: now, calendar: calendar)

        let until = RiskGuard.pausedUntil(accountId)
        XCTAssertNotNil(until)
        XCTAssertEqual(until!.timeIntervalSince1970, midnight.timeIntervalSince1970, accuracy: 1,
                       "暂停到当天 24:00，即次日 0 点")
        XCTAssertTrue(RiskGuard.isPaused(accountId, now: now), "当天算暂停中")
        XCTAssertTrue(RiskGuard.isPaused(accountId, now: midnight.addingTimeInterval(-1)))
        XCTAssertFalse(RiskGuard.isPaused(accountId, now: midnight), "过 0 点自动恢复")
        XCTAssertFalse(RiskGuard.isPaused(accountId, now: midnight.addingTimeInterval(60)))
    }

    func testReasonIsRecorded() {
        RiskGuard.pause(accountId, reason: .captcha, calendar: calendar)
        XCTAssertEqual(RiskGuard.reason(accountId), .captcha)
        XCTAssertTrue(RiskGuard.pausedText(accountId).contains("人机验证"), "摘要要说清是哪种暂停")
    }

    func testClearRemovesPause() {
        RiskGuard.pause(accountId, reason: .riskBlocked, calendar: calendar)
        XCTAssertTrue(RiskGuard.isPaused(accountId))
        RiskGuard.clear(accountId)
        XCTAssertFalse(RiskGuard.isPaused(accountId), "手动执行成功一次后要能清掉")
        XCTAssertNil(RiskGuard.pausedUntil(accountId))
        XCTAssertNil(RiskGuard.reason(accountId))
    }

    func testUnknownAccountIsNotPaused() {
        let unknown = "risk-unknown-\(UUID().uuidString)"
        XCTAssertFalse(RiskGuard.isPaused(unknown), "没记过的账号默认不暂停，别把所有人都挡住")
        XCTAssertNil(RiskGuard.pausedUntil(unknown))
    }

    func testRepauseExtendsFromThatSameDay() {
        let day1 = calendar.date(from: DateComponents(year: 2026, month: 12, day: 28, hour: 9))!
        RiskGuard.pause(accountId, reason: .riskBlocked, now: day1, calendar: calendar)
        // 同一天里再撞一次风控：仍然停在当天 24:00，不会越滚越长。
        let noon = calendar.date(from: DateComponents(year: 2026, month: 12, day: 28, hour: 12))!
        RiskGuard.pause(accountId, reason: .riskBlocked, now: noon, calendar: calendar)
        let midnight = calendar.date(from: DateComponents(year: 2026, month: 12, day: 29, hour: 0))!
        XCTAssertEqual(RiskGuard.pausedUntil(accountId)!.timeIntervalSince1970,
                       midnight.timeIntervalSince1970, accuracy: 1)
    }
}
