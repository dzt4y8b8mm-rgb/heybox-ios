import XCTest
@testable import HeyboxCheckin

/// 错误文案映射：用户看到的是这些字，不是状态码。
/// 0.24.2 修的「发码假成功」就落在这里，所以要有用例钉住。
final class ErrorMappingTests: XCTestCase {

    func testShowCaptchaPointsToOfficialApp() {
        let error = HeyboxError.api(endpoint: "/account/login_code/", status: "show_captcha", msg: "需要人机验证")
        XCTAssertEqual(
            error.errorDescription,
            "小黑盒要求先做人机验证，这次短信没发出来。先用官方小黑盒 App 登录一次这个手机号，再回来点获取验证码；或过几分钟再试。"
        )
    }

    func testTooFrequent() {
        let error = HeyboxError.api(endpoint: "x", status: "err", msg: "操作过于频繁，请稍后再试")
        XCTAssertEqual(error.errorDescription, "请求过于频繁，稍后再试")
    }

    func testCaptchaExpired() {
        let error = HeyboxError.api(endpoint: "x", status: "err", msg: "验证码已过期")
        XCTAssertEqual(error.errorDescription, "验证码已过期，请重新获取")
    }

    func testCaptchaWrongKeepsServerMessage() {
        let error = HeyboxError.api(endpoint: "x", status: "err", msg: "验证码不正确")
        XCTAssertEqual(error.errorDescription, "验证码不正确（验证码不正确）")
    }

    func testSessionExpiredTellsUserToRelogin() {
        XCTAssertEqual(HeyboxError.sessionExpired.errorDescription, "登录已过期，请重新登录")
        XCTAssertEqual(HeyboxError.deviceTokenInvalid.errorDescription, "设备令牌失效，请重新登录")
    }

    /// 兜底分支要把状态码和原始消息带出来，否则排查时什么都看不到。
    func testUnknownApiErrorKeepsStatusAndMessage() {
        let error = HeyboxError.api(endpoint: "x", status: "something_new", msg: "没见过的错误")
        XCTAssertEqual(error.errorDescription, "接口错误（something_new）：没见过的错误")
    }
}
