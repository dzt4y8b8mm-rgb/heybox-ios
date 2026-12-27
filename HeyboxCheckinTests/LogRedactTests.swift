import XCTest
@testable import HeyboxCheckin

/// 日志脱敏：这是「日志里不该出现凭证」这条底线的守门测试。
/// 只测当前实现**已经做到**的事，第 3 项（脱敏收紧）会把标准抬高，届时这里同步加用例。
final class LogRedactTests: XCTestCase {

    /// 已知凭证键名：值必须被打成 ***，键名和 JSON 结构保留。
    func testRedactMasksKnownCredentialValues() {
        let raw = #"{"status":"ok","SESSDATA":"sess-abc-123","bili_jct":"jct-987"}"#
        let out = LogStore.redact(raw)

        XCTAssertFalse(out.contains("sess-abc-123"), "SESSDATA 的值漏进日志了")
        XCTAssertFalse(out.contains("jct-987"), "bili_jct 的值漏进日志了")
        XCTAssertTrue(out.contains(#""SESSDATA":"***""#))
        XCTAssertTrue(out.contains(#""bili_jct":"***""#))
        XCTAssertTrue(out.contains(#""status":"ok""#), "非敏感字段要原样保留，否则日志没法用")
    }

    /// 键名本身保留，只丢查询参数的值。排查时只关心「打了哪个接口」。
    func testSafePathDropsQueryValues() {
        let out = LogStore.safePath("https://api.xiaoheihe.cn/bbs/app/api/task/list?pkey=very-secret&heybox_id=9")

        XCTAssertFalse(out.contains("very-secret"), "URL 查询参数的值漏进日志了")
        XCTAssertTrue(out.contains("api.xiaoheihe.cn"))
        XCTAssertTrue(out.contains("pkey"), "参数名要留下，否则不知道调的是哪个接口")
    }

    /// 账号 ID 只留前 2 后 2；太短的整串打码。
    func testMaskId() {
        XCTAssertEqual(LogStore.maskId("1234567890"), "12******90")
        XCTAssertEqual(LogStore.maskId("12345"), "12*45")
        XCTAssertEqual(LogStore.maskId("123"), "***")
        XCTAssertEqual(LogStore.maskId(""), "*")
    }
}
