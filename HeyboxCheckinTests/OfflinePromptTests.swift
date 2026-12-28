import XCTest
@testable import HeyboxCheckin

/// 离线周期与弹窗配额：同一段离线只弹一次，快捷指令不消耗配额。
///
/// 豆沙包点名的两条验收重点都在这里断言：
/// 1. 离线周期「只弹一次」；
/// 2. 快捷指令（无界面）只探测、不 claim，不消耗前台配额。
///
/// 另附单账号执行的预检口径：命中时标 `offline`、不是失败、不写记录、不占 in-flight。
@MainActor
final class OfflinePromptTests: XCTestCase {

    private var accountBackend = MemoryBackend()
    private var recordBackend = MemoryBackend()
    private var heyboxBackend = MemoryBackend()
    private var savedAccountBackend: StoreBackend = KeychainBackend()
    private var savedRecordBackend: StoreBackend = UserDefaultsBackend()
    private var savedHeyboxBackend: StoreBackend = KeychainBackend()

    override func setUp() {
        super.setUp()
        NetworkGate.resetEpisode()
        NetworkGate.resetCache()
        OfflinePrompt.reset()
        accountBackend = MemoryBackend()
        recordBackend = MemoryBackend()
        heyboxBackend = MemoryBackend()
        savedAccountBackend = PlatformAccountStore.backend
        savedRecordBackend = PlatformRecordStore.backend
        savedHeyboxBackend = AccountStore.backend
        PlatformAccountStore.backend = accountBackend
        PlatformRecordStore.backend = recordBackend
        AccountStore.backend = heyboxBackend
        RunOrigin.setManual(false)
        Inflight.reset()
    }

    override func tearDown() {
        PlatformAccountStore.backend = savedAccountBackend
        PlatformRecordStore.backend = savedRecordBackend
        AccountStore.backend = savedHeyboxBackend
        NetworkGate.resetEpisode()
        NetworkGate.resetCache()
        OfflinePrompt.reset()
        Inflight.reset()
        RunOrigin.setManual(false)
        super.tearDown()
    }

    // MARK: - 周期

    func testEpisodeOpensOnlyOnOnlineToOfflineTransition() {
        NetworkGate.recordProbe(true)
        XCTAssertEqual(NetworkGate.episode, 0, "在线不算离线周期")

        NetworkGate.recordProbe(false)
        XCTAssertEqual(NetworkGate.episode, 1, "在线转离线：开一个新周期")

        NetworkGate.recordProbe(false)
        NetworkGate.recordProbe(false)
        XCTAssertEqual(NetworkGate.episode, 1, "持续离线不变周期，否则点几次就弹几次")

        NetworkGate.recordProbe(true)
        XCTAssertEqual(NetworkGate.episode, 1, "恢复在线不把编号清回 0（清回 0 会让第二段离线永远不弹）")

        NetworkGate.recordProbe(false)
        XCTAssertEqual(NetworkGate.episode, 2, "再断一次是新周期，允许再提示一次")
    }

    func testFirstProbeOfflineCountsAsOneEpisode() {
        XCTAssertEqual(NetworkGate.episode, 0, "起始没有周期")
        NetworkGate.recordProbe(false)
        XCTAssertEqual(NetworkGate.episode, 1, "冷启动第一次探测就没网，也算一个周期")
    }

    // MARK: - 配额

    func testClaimOnlyOncePerEpisode() {
        NetworkGate.recordProbe(false)
        XCTAssertTrue(OfflinePrompt.claim(), "这段离线第一次提示")
        XCTAssertFalse(OfflinePrompt.claim(), "同一段离线再点执行，不再弹")
        XCTAssertFalse(OfflinePrompt.claim(), "第三次也一样")
    }

    func testClaimSilentWhenOnline() {
        NetworkGate.recordProbe(true)
        XCTAssertFalse(OfflinePrompt.claim(), "在线时不弹")
    }

    func testNewEpisodeAllowsAnotherPrompt() {
        NetworkGate.recordProbe(false)
        XCTAssertTrue(OfflinePrompt.claim())
        NetworkGate.recordProbe(true)
        NetworkGate.recordProbe(false)
        XCTAssertTrue(OfflinePrompt.claim(), "断-恢复-再断，是新的一段离线，该再提示")
        XCTAssertFalse(OfflinePrompt.claim())
    }

    /// 快捷指令路径：只探测、不 claim，所以回到 App 时该弹的还是弹。
    func testQuickActionProbeDoesNotConsumeQuota() {
        NetworkGate.recordProbe(false)   // 后台快捷指令的预检
        XCTAssertTrue(OfflinePrompt.claim(), "后台探测不能把前台弹窗配额用掉")
    }

    // MARK: - 单账号执行也要预检（不是失败）

    private func platformAccount(_ id: String = "936001") -> PlatformAccount {
        PlatformAccount(
            platform: .bilibili,
            accountId: id,
            displayName: "测试号",
            cookies: ["SESSDATA": "x", "bili_jct": "y", "DedeUserID": id, "buvid3": "z"],
            addedAt: Date(),
            enabled: true
        )
    }

    private func seedHeyboxAccount() {
        let config = HeyboxConfig(
            session: HeyboxSession(heyboxId: "999001", pkey: "pkey", deviceId: "dev", tokenId: "tok"),
            device: HeyboxDevice(model: "iPhone", osVersion: "18.0")
        )
        _ = AccountStore.upsert(config)
    }

    func testPlatformSingleRunOfflineWritesNothing() async {
        let acc = platformAccount()

        let result = await PlatformCheckinService.run(acc, preflight: { false })

        XCTAssertTrue(result.offline, "单账号执行命中预检失败要显式标 offline")
        XCTAssertEqual(result.summary, NetworkGate.offlineText)
        XCTAssertNil(result.errorKind, "断网不是失败，不能有失败分类")
        XCTAssertFalse(result.skipped, "不是「正在执行」被跳过")
        XCTAssertNil(PlatformRecordStore.today(account: acc.id), "不写当天记录")
        XCTAssertEqual(accountBackend.writeCount, 0, "账号存储不该动")
        XCTAssertEqual(recordBackend.writeCount, 0, "记录后端一个字都不写")
    }

    func testPlatformSingleRunOfflineDoesNotStayInflight() async {
        let acc = platformAccount()

        _ = await PlatformCheckinService.run(acc, preflight: { false })
        // 预检失败在占坑之前返回：下一次执行不该被判「正在执行」。
        XCTAssertTrue(Inflight.claim(InflightKey.platform(acc.id)), "离线返回后不能留下 in-flight 占位")
        Inflight.release(InflightKey.platform(acc.id))
    }

    func testCheckinSingleRunOfflineIsNotFailure() async {
        seedHeyboxAccount()

        let outcome = await CheckinService.run(preflight: { false })

        XCTAssertTrue(outcome.offline, "小黑盒单账号也要显式标 offline")
        XCTAssertNil(outcome.errorKind, "断网不是失败")
        XCTAssertFalse(outcome.skipped, "不是「正在执行」被跳过")
        XCTAssertEqual(outcome.message, NetworkGate.offlineText)
    }

    // MARK: - 配额只管自动入口

    /// 真机 0.24.10 的 bug：启动那一下把配额用掉，用户点执行只看到页面最下面一行小字。
    /// 这条断言住「主动入口永远要弹」，谁把它改回 quota 就会红。
    func testUserInitiatedAlertIgnoresQuota() {
        OfflinePrompt.reset()
        NetworkGate.resetEpisode()
        NetworkGate.recordProbe(false)

        XCTAssertTrue(OfflinePrompt.claim(), "自动入口（启动）先弹一次")
        XCTAssertFalse(OfflinePrompt.claim(), "自动入口同一段离线不重复弹")
        XCTAssertTrue(OfflinePrompt.needsAlertForUserAction(), "主动入口不占配额，点一次就要弹一次")
    }

    /// 自动入口的口径没变：同一段离线一次，断一次恢复再断会重新弹。
    func testAutomaticPromptOncePerEpisode() {
        OfflinePrompt.reset()
        NetworkGate.resetEpisode()

        NetworkGate.recordProbe(false)
        XCTAssertTrue(OfflinePrompt.claim(), "第一段离线要弹")
        XCTAssertFalse(OfflinePrompt.claim(), "同一段离线不重复弹")

        NetworkGate.recordProbe(true)
        NetworkGate.recordProbe(false)
        XCTAssertTrue(OfflinePrompt.claim(), "恢复后再断是新周期，要再弹一次")
    }

    // MARK: - 文案

    func testLaunchAndRunTextsAreDistinct() {
        XCTAssertTrue(NetworkGate.offlineLaunchText.contains("连不上外网"), "启动时说的是「现在什么都做不了」")
        XCTAssertTrue(NetworkGate.offlineLaunchText.contains("Wi-Fi"))
        XCTAssertNotEqual(NetworkGate.offlineLaunchText, NetworkGate.offlineText, "两句文案分工不同，不能混用")
    }

    /// 三条主动入口的文案各说各的场景，且都点明「没记成失败 / 进度没动」，让用户敢再点一次。
    func testUserActionTextsSayNothingWasRecorded() {
        XCTAssertTrue(NetworkGate.offlineRunAllText.contains("没有开始执行"))
        XCTAssertTrue(NetworkGate.offlineRunAllText.contains("进度都没动"))
        XCTAssertTrue(NetworkGate.offlineSingleText.contains("没执行"))
        XCTAssertTrue(NetworkGate.offlineSingleText.contains("没记成失败"))
        XCTAssertNotEqual(NetworkGate.offlineRunAllText, NetworkGate.offlineSingleText)
    }
}
