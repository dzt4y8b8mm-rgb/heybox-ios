import XCTest
@testable import HeyboxCheckin

/// 详情页「需要手动处理」小卡片的持久化：槽级手动事项跨次执行保留，
/// 对应槽出结果（完成 / 不适用 / 待补凭据）就清掉，账号删除时整条清空。
final class ManualActionTests: XCTestCase {

    private var savedBackend: StoreBackend = UserDefaultsBackend()

    override func setUp() {
        super.setUp()
        savedBackend = ManualActionStore.backend
        ManualActionStore.backend = MemoryBackend()
    }

    override func tearDown() {
        ManualActionStore.backend = savedBackend
        super.tearDown()
    }

    private let account = "mihoyo:42"

    func testMergeStoresManualActionAndClearsOnFinish() {
        var first = PlatformRunResult(success: true, summary: "社区打卡要验证")
        first.tasks = ["bbs": .executed, "game": .finish]
        first.manualActions = ["bbs": "需要人机验证，去米游社 App 手动打卡一次"]
        ManualActionStore.merge(account: account, result: first)

        XCTAssertEqual(
            ManualActionStore.all(account: account)["bbs"],
            "需要人机验证，去米游社 App 手动打卡一次"
        )

        var second = PlatformRunResult(success: true, summary: "搞定")
        second.tasks = ["bbs": .finish]
        ManualActionStore.merge(account: account, result: second)

        XCTAssertTrue(ManualActionStore.all(account: account).isEmpty, "对应槽完成后旧提示要清掉")
    }

    func testMergeClearsOnSkipAndWaiting() {
        for state in [PlatformTaskState.skip, .waiting, .paused] {
            var first = PlatformRunResult(success: true, summary: "")
            first.manualActions = ["bbs": "去手动打卡一次"]
            ManualActionStore.merge(account: account, result: first)
            XCTAssertEqual(ManualActionStore.all(account: account).count, 1)

            var second = PlatformRunResult(success: true, summary: "")
            second.tasks = ["bbs": state]
            ManualActionStore.merge(account: account, result: second)
            XCTAssertTrue(
                ManualActionStore.all(account: account).isEmpty,
                "\(state.rawValue) 应该清掉旧的手动事项"
            )
        }
    }

    func testExecutedKeepsExistingNoteAndEmptyTextDoesNotOverwrite() {
        var first = PlatformRunResult(success: true, summary: "")
        first.manualActions = ["bbs": "旧提示"]
        ManualActionStore.merge(account: account, result: first)

        var second = PlatformRunResult(success: true, summary: "")
        second.tasks = ["bbs": .executed]
        second.manualActions = ["bbs": ""]
        ManualActionStore.merge(account: account, result: second)
        XCTAssertEqual(ManualActionStore.all(account: account)["bbs"], "旧提示")

        var third = PlatformRunResult(success: true, summary: "")
        third.manualActions = ["bbs": "新提示"]
        ManualActionStore.merge(account: account, result: third)
        XCTAssertEqual(ManualActionStore.all(account: account)["bbs"], "新提示")
    }

    func testClearAllRemovesAccountNotesOnly() {
        var result = PlatformRunResult(success: true, summary: "")
        result.manualActions = ["bbs": "去手动打卡一次"]
        ManualActionStore.merge(account: account, result: result)
        ManualActionStore.merge(account: "kuro:7", result: result)

        ManualActionStore.clearAll(account: account)

        XCTAssertTrue(ManualActionStore.all(account: account).isEmpty)
        XCTAssertEqual(ManualActionStore.all(account: "kuro:7").count, 1)
    }

    /// 失败分支带着 manualActions 回来时，手动事项也得照存，不能被失败吞掉。
    func testMergeStoresManualActionsEvenWhenResultFailed() {
        var result = PlatformRunResult(
            success: false,
            summary: "库街区要求人工验证",
            error: "库街区要求人工验证",
            errorKind: .unknown
        )
        result.tasks = ["mingchao": .executed]
        result.manualActions = ["mingchao": "库街区要求人工验证：xxxx"]
        ManualActionStore.merge(account: "kuro:7", result: result)

        XCTAssertEqual(
            ManualActionStore.all(account: "kuro:7")["mingchao"],
            "库街区要求人工验证：xxxx"
        )
    }
}