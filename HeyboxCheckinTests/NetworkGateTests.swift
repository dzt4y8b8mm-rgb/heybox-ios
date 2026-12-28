import XCTest
@testable import HeyboxCheckin

/// 断网守卫：预检挡住整批、聚合判定中途断网。
///
/// 豆沙包点名的三条口径在这里断言：断网跳过**不写记录、不进分母、不触发实时活动**。
/// 前两条能在单测里直接看；第三条由 `missed` 为空时不会 `showActivity` 保证，
/// 这里断言「没写记录」即等价于「没有产生未完成项」。
final class NetworkGateTests: XCTestCase {

    private var accountBackend = MemoryBackend()
    private var recordBackend = MemoryBackend()
    private var savedAccountBackend: StoreBackend = KeychainBackend()
    private var savedRecordBackend: StoreBackend = UserDefaultsBackend()

    override func setUp() {
        super.setUp()
        accountBackend = MemoryBackend()
        recordBackend = MemoryBackend()
        savedAccountBackend = PlatformAccountStore.backend
        savedRecordBackend = PlatformRecordStore.backend
        PlatformAccountStore.backend = accountBackend
        PlatformRecordStore.backend = recordBackend
        NetworkGate.resetCache()
        RunOrigin.setManual(false)
    }

    override func tearDown() {
        PlatformAccountStore.backend = savedAccountBackend
        PlatformRecordStore.backend = savedRecordBackend
        NetworkGate.resetCache()
        super.tearDown()
    }

    private func account(_ id: String = "936001") -> PlatformAccount {
        PlatformAccount(
            platform: .bilibili,
            accountId: id,
            displayName: "测试号",
            cookies: ["SESSDATA": "x", "bili_jct": "y", "DedeUserID": id, "buvid3": "z"],
            addedAt: Date(),
            enabled: true
        )
    }

    // MARK: - 层 1：预检

    func testPreflightFalseSkipsWholeBatchAndWritesNothing() async {
        let acc = account()
        let text = await PlatformCheckinService.runAll(accounts: [acc], preflight: { false })

        XCTAssertEqual(text, NetworkGate.offlineText, "预检不通时只回一句「网络未连接」")
        XCTAssertNil(PlatformRecordStore.today(account: acc.id), "断网跳过不能写今日记录")
        XCTAssertEqual(accountBackend.writeCount, 0, "断网时连账号存储都不该动")
    }

    func testPreflightFailureDoesNotProduceFailureLines() async {
        let text = await PlatformCheckinService.runAll(
            accounts: [account("1"), account("2"), account("3")],
            preflight: { false }
        )
        XCTAssertFalse(text.contains("未完成"), "不该产出逐账号失败行")
        XCTAssertFalse(text.contains("失败"), "断网不是失败")
        XCTAssertEqual(text.components(separatedBy: "\n").count, 1, "整批只有一行提示")
    }

    // MARK: - 层 2：聚合

    func testTwoConsecutiveNetworkFailuresAbort() {
        var gate = NetworkGate.Aggregator(threshold: 2)
        XCTAssertFalse(gate.record(success: false, kind: .network), "第一个失败还不够")
        XCTAssertTrue(gate.record(success: false, kind: .network), "连着两个网络失败判定断网")
    }

    func testSuccessResetsConsecutiveCount() {
        var gate = NetworkGate.Aggregator(threshold: 2)
        _ = gate.record(success: false, kind: .network)
        _ = gate.record(success: true, kind: nil)
        XCTAssertFalse(gate.record(success: false, kind: .network), "中间成功过就不算全局断网")
    }

    func testNonNetworkFailureResetsCount() {
        var gate = NetworkGate.Aggregator(threshold: 2)
        _ = gate.record(success: false, kind: .network)
        _ = gate.record(success: false, kind: .sessionExpired)
        XCTAssertFalse(gate.record(success: false, kind: .network), "别的失败说明网是通的")
    }

    func testThresholdThreeNeedsThreeInARow() {
        var gate = NetworkGate.Aggregator(threshold: 3)
        XCTAssertFalse(gate.record(success: false, kind: .network))
        XCTAssertFalse(gate.record(success: false, kind: .network))
        XCTAssertTrue(gate.record(success: false, kind: .network))
    }

    func testAnySuccessDisablesOfflineVerdict() {
        var gate = NetworkGate.Aggregator(threshold: 1)
        _ = gate.record(success: true, kind: nil)
        XCTAssertFalse(gate.record(success: false, kind: .network), "本轮跑成过，就不是全局断网")
    }

    // MARK: - 文案

    func testOfflineTextTellsUserWhatToDo() {
        XCTAssertTrue(NetworkGate.offlineText.contains("网络未连接"))
        XCTAssertTrue(NetworkGate.offlineText.contains("Wi-Fi"), "要告诉用户怎么恢复")
        XCTAssertTrue(NetworkGate.abortedText(remaining: 5).contains("5"), "中途断网要说还剩几个没跑")
    }
}
