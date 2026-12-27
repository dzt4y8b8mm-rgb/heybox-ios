import XCTest
@testable import HeyboxCheckin

/// 判重口径的回归用例。这段逻辑改错一次就是「改 A 坏 B」：
/// 2026-12-27 重登误弹「已经添加过了」就是三处各写各的、口径不一致造成的。
final class DuplicateCheckTests: XCTestCase {

    private let relogin = DuplicateCheck.id(platform: "sonkwo", accountId: "10139148")

    /// 普通添加：列表里没有，正常写。
    func testNewAccountProceeds() {
        let out = DuplicateCheck.outcome(
            existing: ["sonkwo:1", "weibo:2"],
            candidate: "sonkwo:3",
            reloginId: nil
        )
        XCTAssertEqual(out, .proceed)
    }

    /// 普通添加撞到已有的号：拦下来，弹「已经添加过了」。
    func testAddExistingIsDuplicate() {
        let out = DuplicateCheck.outcome(
            existing: ["sonkwo:1", "sonkwo:3"],
            candidate: "sonkwo:3",
            reloginId: nil
        )
        XCTAssertEqual(out, .alreadyAdded(accountId: "sonkwo:3"))
    }

    /// **重登同一个号**：这是刷新凭据，不能算重复（本轮修的 bug）。
    func testReloginSameAccountProceeds() {
        let out = DuplicateCheck.outcome(
            existing: [relogin],
            candidate: relogin,
            reloginId: relogin
        )
        XCTAssertEqual(out, .proceed)
    }

    /// 重登时登成了列表里已有的**另一个**号：仍然算重复，不能悄悄覆盖。
    func testReloginToAnotherExistingIsDuplicate() {
        let out = DuplicateCheck.outcome(
            existing: [relogin, "sonkwo:99999"],
            candidate: "sonkwo:99999",
            reloginId: relogin
        )
        XCTAssertEqual(out, .alreadyAdded(accountId: "sonkwo:99999"))
    }

    /// 重登时登成了列表里没有的**另一个**号：先问一句再写。
    func testReloginToNewAccountAsksFirst() {
        let out = DuplicateCheck.outcome(
            existing: [relogin],
            candidate: "sonkwo:88888",
            reloginId: relogin
        )
        XCTAssertEqual(out, .otherAccount(accountId: "sonkwo:88888"))
    }

    /// 空字符串的重登目标按「不是重登」处理，别把空 id 当成一个真账号放行。
    func testEmptyReloginIdIsIgnored() {
        let out = DuplicateCheck.outcome(
            existing: ["sonkwo:1"],
            candidate: "sonkwo:1",
            reloginId: ""
        )
        XCTAssertEqual(out, .alreadyAdded(accountId: "sonkwo:1"))
    }

    /// 判重用的 id 必须和 `PlatformAccount.id` 同一个格式，否则永远判不出重复。
    func testIdFormatMatchesPlatformAccount() {
        let account = PlatformAccount(
            platform: .sonkwo,
            accountId: "10139148",
            displayName: "杉果",
            cookies: [:],
            addedAt: Date(),
            enabled: true
        )
        XCTAssertEqual(account.id, DuplicateCheck.id(platform: "sonkwo", accountId: "10139148"))
    }

    /// 弹窗文案里的 ID 只露账号那一段，不露 `平台:` 前缀。
    func testPromptHidesPlatformPrefix() {
        let prompt = CommitPrompt(kind: .alreadyAdded, accountId: "sonkwo:10139148")
        XCTAssertEqual(prompt.displayId, "10139148")
        XCTAssertTrue(prompt.message.contains("10139148"))
        XCTAssertFalse(prompt.message.contains("sonkwo:"))
    }

    /// 小黑盒短信那条是事后告知，文案不能写「要不要加」——它已经加进去了。
    func testPromptTextDiffersForAlreadyWrittenPath() {
        let ask = CommitPrompt(kind: .otherAccount, accountId: "heybox:123")
        let told = CommitPrompt(kind: .otherAccountAdded, accountId: "heybox:123")
        XCTAssertTrue(ask.message.contains("要把它加进账号列表吗"))
        XCTAssertTrue(told.message.contains("已经加进账号列表"))
        XCTAssertFalse(told.message.contains("要把它加进账号列表吗"))
    }
}
