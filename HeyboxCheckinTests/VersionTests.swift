import XCTest
@testable import HeyboxCheckin

/// 版本比较：决定「要不要提示更新」和「已下载的包能不能直接用」。
/// 这里出错会让人被反复提示更新，或者永远不提示。
final class VersionTests: XCTestCase {

    func testNormalizedStripsLeadingVAndSpace() {
        XCTAssertEqual(UpdateChecker.normalized("v0.24.3"), "0.24.3")
        XCTAssertEqual(UpdateChecker.normalized("V1.0"), "1.0")
        XCTAssertEqual(UpdateChecker.normalized(" 0.3"), "0.3")
        XCTAssertEqual(UpdateChecker.normalized("0.24.3"), "0.24.3")
    }

    func testIsNewer() {
        XCTAssertTrue(UpdateChecker.isNewer("0.12.6", than: "0.12.5"))
        XCTAssertFalse(UpdateChecker.isNewer("0.12.5", than: "0.12.5"))
        XCTAssertFalse(UpdateChecker.isNewer("0.12.4", than: "0.12.5"))
        XCTAssertTrue(UpdateChecker.isNewer("0.25", than: "0.24.9"), "按数字逐段比，不能按字符串比")
        XCTAssertFalse(UpdateChecker.isNewer("0.9", than: "0.10"), "0.9 比 0.10 旧")
        XCTAssertTrue(UpdateChecker.isNewer("1.0", than: "0.99.99"))
        XCTAssertTrue(UpdateChecker.isNewer("0.24.3.1", than: "0.24.3"), "多一段也算新")
    }

    func testShouldPromptSkipsOnlySkippedVersion() {
        XCTAssertTrue(UpdateChecker.shouldPrompt(version: "0.26.0", skipped: nil), "没跳过就提示")
        XCTAssertTrue(UpdateChecker.shouldPrompt(version: "0.26.0", skipped: ""), "空串等于没跳过")
        XCTAssertFalse(UpdateChecker.shouldPrompt(version: "0.26.0", skipped: "0.26.0"), "跳过的那一版不再提示")
        XCTAssertFalse(UpdateChecker.shouldPrompt(version: "v0.26.0", skipped: "0.26.0"), "带 v 前缀也算同一版")
        XCTAssertTrue(UpdateChecker.shouldPrompt(version: "0.27.0", skipped: "0.26.0"), "跳过的只是那一版，更新的版本照样提示")
        XCTAssertTrue(UpdateChecker.shouldPrompt(version: "0.25.1", skipped: "0.26.0"), "比跳过的版本旧也不能被误伤")
    }

    func testSkipVersionPersistsNormalized() {
        let original = UpdateChecker.skippedVersion
        defer { UpdateChecker.skippedVersion = original }
        UpdateChecker.skip(version: "v0.26.0")
        XCTAssertEqual(UpdateChecker.skippedVersion, "0.26.0")
        UpdateChecker.skippedVersion = nil
        XCTAssertNil(UpdateChecker.skippedVersion)
    }
}
