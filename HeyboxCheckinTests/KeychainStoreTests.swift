import XCTest
@testable import HeyboxCheckin

/// 钥匙串写入的守门测试。
///
/// 重点关注的是**「写失败不能把旧凭据弄丢」**这条底线：旧实现先 `SecItemDelete`
/// 再 `SecItemAdd`，两步都不看返回值，删成功而写失败时旧值就没了。
/// 现在的实现走 Update 优先，这里用「重复写同一 key」来验证旧条目被覆盖而不是被删掉。
final class KeychainStoreTests: XCTestCase {

    private let account = "test-keychain-store"

    /// 历史上 CI 里 App 不签名（`CODE_SIGNING_ALLOWED=NO`），模拟器访问钥匙串会返回
    /// `-34018 A required entitlement isn't present`，这组只能整组 skip。
    /// 2026-12-27 起 CI 的测试构建改成 ad-hoc 签名 + `Config/HeyboxCheckin.entitlements`，
    /// 这 5 条在 CI 上是**真跑**的（run 52113827514：43 tests、0 skipped）。
    /// probe 保留：本地不签名的构建、或以后 CI 配置回退时，仍然跳到明处而不是假绿。
    override func setUpWithError() throws {
        try super.setUpWithError()
        if case .failure(let error) = KeychainStore.write("probe", account: account) {
            KeychainStore.delete(account: account)
            // CI 上签名/entitlements 回退时不能静默 skip 成假绿；本地不签名的构建才跳过。
            if ProcessInfo.processInfo.environment["CI"] != nil {
                XCTFail("CI 构建缺少钥匙串 entitlement（\(error.localizedDescription)），钥匙串测试不能跳过")
                return
            }
            throw XCTSkip("当前构建没有钥匙串 entitlement（\(error.localizedDescription)），这组测试跳过")
        }
        KeychainStore.delete(account: account)
    }

    override func tearDown() {
        KeychainStore.delete(account: account)
        super.tearDown()
    }

    func testWriteThenReadRoundTrip() {
        let result = KeychainStore.write("first-value", account: account)

        if case .failure(let error) = result {
            XCTFail("写入失败：\(error.localizedDescription)")
        }
        XCTAssertEqual(KeychainStore.read(account: account), "first-value")
    }

    /// 同一 key 再写一次：走 SecItemUpdate，读到新值，而且不会出现「删了没加上」的空档。
    func testOverwriteKeepsSingleEntry() {
        KeychainStore.write("v1", account: account)
        let second = KeychainStore.write("v2", account: account)

        if case .failure(let error) = second {
            XCTFail("覆盖写入失败：\(error.localizedDescription)")
        }
        XCTAssertEqual(KeychainStore.read(account: account), "v2")
    }

    /// 中文和超长内容（账号列表整段 JSON）也要能原样往返。
    func testWriteHandlesLongUnicodeValue() {
        let payload = String(repeating: "alias: 小号·杉果, cookie: ***; ", count: 200)
        KeychainStore.write(payload, account: account)

        XCTAssertEqual(KeychainStore.read(account: account), payload)
    }

    func testDeleteRemovesEntry() {
        KeychainStore.write("to-be-deleted", account: account)

        XCTAssertTrue(KeychainStore.delete(account: account))
        XCTAssertNil(KeychainStore.read(account: account))
    }

    /// 删除不存在的条目不算失败，调用方不必区分「本来就没有」。
    func testDeleteMissingEntryIsNotFailure() {
        XCTAssertTrue(KeychainStore.delete(account: "test-keychain-never-written"))
    }
}
