import XCTest
@testable import HeyboxCheckin

/// 凭据草稿：用户在 vivo 那种「判定卡住只能关页面」的情况下，已读到的 cookie 不能白丢。
/// 草稿按平台隔离，写进钥匙串，写完账号就删。
final class WebLoginDraftTests: XCTestCase {

    private let platform = PlatformKind.vivo

    override func setUpWithError() throws {
        try super.setUpWithError()
        // 与 KeychainStoreTests 同一口径：不签名的构建没有钥匙串 entitlement，整组 skip 而不是假绿。
        if case .failure(let error) = KeychainStore.write("probe", account: WebLoginDraft.key(platform)) {
            WebLoginDraft.clear(platform)
            // 同 KeychainStoreTests：CI 上缺 entitlement 直接失败，不能静默跳过。
            if ProcessInfo.processInfo.environment["CI"] != nil {
                XCTFail("CI 构建缺少钥匙串 entitlement（\(error.localizedDescription)），钥匙串草稿测试不能跳过")
                return
            }
            throw XCTSkip("当前构建没有钥匙串 entitlement（\(error.localizedDescription)），这组测试跳过")
        }
        WebLoginDraft.clear(platform)
    }

    override func tearDown() {
        WebLoginDraft.clear(platform)
        super.tearDown()
    }

    func testSaveThenLoadRoundTrip() {
        let cookies = ["refresh_token": "r-value", "BBS-CSRF-TOKEN": "c-value"]

        WebLoginDraft.save(cookies, platform)

        XCTAssertEqual(WebLoginDraft.load(platform), cookies)
    }

    /// 草稿按平台隔离：vivo 的草稿不能被另一个平台的登录页读到。
    func testDraftIsIsolatedPerPlatform() {
        WebLoginDraft.save(["refresh_token": "r-value"], platform)

        XCTAssertEqual(WebLoginDraft.load(PlatformKind.bilibili), [:])
        XCTAssertEqual(WebLoginDraft.load(platform)["refresh_token"], "r-value")
    }

    /// 写账号成功后必须删掉：留着等于把凭据多存一份，还会让下次进页面多一个没用的入口。
    func testClearRemovesDraft() {
        WebLoginDraft.save(["refresh_token": "r-value"], platform)

        WebLoginDraft.clear(platform)

        XCTAssertEqual(WebLoginDraft.load(platform), [:])
        XCTAssertNil(KeychainStore.read(account: WebLoginDraft.key(platform)))
    }

    /// 空凭据不写：免得上一次的空结果把有用的草稿覆盖掉。
    func testEmptyCookiesDoNotOverwriteExistingDraft() {
        WebLoginDraft.save(["refresh_token": "r-value"], platform)

        WebLoginDraft.save([:], platform)

        XCTAssertEqual(WebLoginDraft.load(platform)["refresh_token"], "r-value")
    }
}
