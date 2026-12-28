import XCTest
@testable import HeyboxCheckin

/// 「整段读—改—写」在并发下不能丢数据的守门测试。
///
/// 背景：四个 store 原来是「读整段 JSON → 改数组 → 整段写回」，没有锁。
/// 快捷指令并发跑多账号时同时写，后写的会整段覆盖先写的，一个账号的 cookie
/// 或一条当天记录直接消失。这四个 store 现在各有一把串行队列。
///
/// 这些用例注入 `MemoryBackend`，并在写之前故意停 20ms，把「读—改—写」的窗口拉开：
/// 去掉串行队列时，两个线程都会读到旧值再各自写回，断言立刻红；有队列时后到的只能排队。
final class StoreConcurrencyTests: XCTestCase {

    private var oldAccountBackend: StoreBackend = KeychainBackend()
    private var oldPlatformAccountBackend: StoreBackend = KeychainBackend()
    private var oldRecordBackend: StoreBackend = UserDefaultsBackend()
    private var oldPlatformRecordBackend: StoreBackend = UserDefaultsBackend()

    override func setUp() {
        super.setUp()
        Inflight.reset()
        // 记下真实后端，tearDown 原样还回去，别把别的用例的状态搞串。
        oldAccountBackend = AccountStore.backend
        oldPlatformAccountBackend = PlatformAccountStore.backend
        oldRecordBackend = RecordStore.backend
        oldPlatformRecordBackend = PlatformRecordStore.backend
    }

    override func tearDown() {
        AccountStore.backend = oldAccountBackend
        PlatformAccountStore.backend = oldPlatformAccountBackend
        RecordStore.backend = oldRecordBackend
        PlatformRecordStore.backend = oldPlatformRecordBackend
        Inflight.reset()
        super.tearDown()
    }

    // MARK: - 造数据

    private func config(_ heyboxId: String) -> HeyboxConfig {
        HeyboxConfig(
            session: HeyboxSession(heyboxId: heyboxId, pkey: "pkey", deviceId: "dev", tokenId: "tok"),
            device: HeyboxDevice(model: "iPhone", osVersion: "18.0")
        )
    }

    private func platformAccount(_ id: String, platform: PlatformKind = .bilibili) -> PlatformAccount {
        PlatformAccount(
            platform: platform,
            accountId: id,
            displayName: "\(platform.label) \(id)",
            cookies: ["SESSDATA": "old"],
            addedAt: Date(),
            enabled: true
        )
    }

    /// 把「读—改—写」的窗口拉开：写之前停一下。
    private func slowBackend() -> MemoryBackend {
        let backend = MemoryBackend()
        backend.beforeWrite = { _, _ in Thread.sleep(forTimeInterval: 0.02) }
        return backend
    }

    // MARK: - 四个 store 的并发写

    /// 两个线程同时新增不同的小黑盒账号：两条都要在。
    func testConcurrentAccountUpsertKeepsBoth() async {
        AccountStore.backend = slowBackend()

        let first = config("101")
        let second = config("102")
        let a = Task.detached { AccountStore.upsert(first, alias: "甲") }
        let b = Task.detached { AccountStore.upsert(second, alias: "乙") }
        let (ra, rb) = await (a.value, b.value)

        XCTAssertNotNil(ra, "第一个账号没写进去")
        XCTAssertNotNil(rb, "第二个账号没写进去")
        XCTAssertEqual(Set(AccountStore.all().map(\.id)), ["101", "102"], "并发新增丢了账号，说明读—改—写没串行")
    }

    /// 两个账号同时写当天记录：两条记录都要在，字段不能互相覆盖。
    func testConcurrentRecordMergeKeepsBoth() async {
        RecordStore.backend = slowBackend()

        let a = Task.detached {
            RecordStore.merge(outcome: CheckinOutcome(ok: true, message: "甲"), account: "101")
        }
        let b = Task.detached {
            RecordStore.merge(outcome: CheckinOutcome(ok: true, message: "乙"), account: "102")
        }
        _ = await (a.value, b.value)

        let records = RecordStore.all()
        XCTAssertEqual(Set(records.map(\.account)), ["101", "102"], "并发 merge 丢了当天的记录")
        XCTAssertEqual(records.first { $0.account == "101" }?.message, "甲")
        XCTAssertEqual(records.first { $0.account == "102" }?.message, "乙")
    }

    /// 20 个账号同时刷新 cookie（快捷指令并发就是这种形状）：20 条都要留住。
    func testConcurrentSetCookiesKeepsAll() async {
        PlatformAccountStore.backend = MemoryBackend()
        let ids = (0..<20).map { "acc\($0)" }
        for id in ids { PlatformAccountStore.upsert(platformAccount(id)) }

        // 从这里开始放大窗口：每个写之前停 20ms。
        (PlatformAccountStore.backend as? MemoryBackend)?.beforeWrite = { _, _ in
            Thread.sleep(forTimeInterval: 0.02)
        }

        await withTaskGroup(of: Void.self) { group in
            for id in ids {
                group.addTask {
                    PlatformAccountStore.setCookies(
                        PlatformCheckinServiceTestSupport.id(platform: .bilibili, accountId: id),
                        ["SESSDATA": "new-\(id)"]
                    )
                }
            }
        }

        let list = PlatformAccountStore.all()
        XCTAssertEqual(list.count, ids.count, "并发写丢了账号条目")
        for id in ids {
            let account = list.first { $0.accountId == id }
            XCTAssertEqual(account?.cookies["SESSDATA"], "new-\(id)", "\(id) 的 cookie 被别人的写覆盖了")
        }
    }

    /// 两个平台账号同时 merge 记录：两条都要在。
    func testConcurrentPlatformRecordMergeKeepsBoth() async {
        PlatformRecordStore.backend = slowBackend()

        let a = Task.detached {
            PlatformRecordStore.merge(
                PlatformRunResult(success: true, summary: "甲", tasks: ["sign": .finish]),
                account: "bilibili:1"
            )
        }
        let b = Task.detached {
            PlatformRecordStore.merge(
                PlatformRunResult(success: true, summary: "乙", tasks: ["sign": .finish]),
                account: "bilibili:2"
            )
        }
        _ = await (a.value, b.value)

        let records = PlatformRecordStore.all()
        XCTAssertEqual(Set(records.map(\.account)), ["bilibili:1", "bilibili:2"], "并发 merge 丢了平台的当天记录")
    }

    // MARK: - in-flight

    func testInflightBlocksSameAccountTwice() {
        let key = InflightKey.platform("bilibili:1")
        XCTAssertTrue(Inflight.claim(key), "第一次占用应该成功")
        XCTAssertFalse(Inflight.claim(key), "同一个账号不能被占用两次")
        XCTAssertEqual(Inflight.current, [key])

        Inflight.release(key)
        XCTAssertTrue(Inflight.claim(key), "释放之后应该能重新占用")
        Inflight.release(key)
    }

    /// 账号已经在跑时再触发：返回「跳过」，而且一个字都不写进当天记录。
    func testRunSkipsWhenAccountAlreadyRunning() async {
        let account = platformAccount("1")
        let recordBackend = MemoryBackend()
        PlatformRecordStore.backend = recordBackend
        XCTAssertTrue(Inflight.claim(account.id))

        let result = await PlatformCheckinService.run(account, preflight: { true })

        XCTAssertTrue(result.skipped, "已经被占用时应该返回 skipped")
        XCTAssertEqual(recordBackend.writeCount, 0, "被跳过的那次不能写当天记录")
        XCTAssertNil(result.error, "跳过不是失败")

        Inflight.release(account.id)
    }

    /// 一键执行时遇到正在跑的账号：跳过它、回调一次、不写记录，其他账号照常。
    func testRunAllReportsSkippedAndDoesNotMerge() async {
        PlatformAccountStore.backend = MemoryBackend()
        PlatformAccountStore.upsert(platformAccount("1"))
        let recordBackend = MemoryBackend()
        PlatformRecordStore.backend = recordBackend

        let busy = PlatformCheckinServiceTestSupport.id(platform: .bilibili, accountId: "1")
        XCTAssertTrue(Inflight.claim(busy))

        var skipped: [String] = []
        _ = await PlatformCheckinService.runAll(onSkipped: { id, _ in skipped.append(id) })

        XCTAssertEqual(skipped, [busy], "正在跑的账号应该通过 onSkipped 报出来")
        XCTAssertEqual(recordBackend.writeCount, 0, "跳过的那次不能写记录")

        Inflight.release(busy)
    }
}

/// 拼 id 的小工具：测试里要用和 store 完全一致的格式，别在测试里手拼字符串。
enum PlatformCheckinServiceTestSupport {
    static func id(platform: PlatformKind, accountId: String) -> String {
        DuplicateCheck.id(platform: platform.rawValue, accountId: accountId)
    }
}
