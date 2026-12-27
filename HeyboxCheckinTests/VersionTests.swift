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
}
