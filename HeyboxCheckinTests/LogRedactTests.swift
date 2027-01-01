import XCTest
@testable import HeyboxCheckin

/// 日志脱敏：这是「日志里不该出现凭证」这条底线的守门测试。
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

    /// 键名变体：驼峰、下划线、后缀版本号，都要按「键名含敏感片段」拦住。
    /// 这些是旧实现（固定 10 个键名精确匹配）漏掉的一批。
    func testRedactMasksKeyNameVariants() {
        let raw = #"""
        {"refreshToken":"rt-111","heybox_token":"ht-222","ltoken_v2":"lt-333",
         "sessionid":"sid-444","Authorization":"Bearer aaa-555","MUSIC_U":"mu-666",
         "device_id":"dev-777","SECRETKEY":"sk-888"}
        """#
        let out = LogStore.redact(raw)

        for secret in ["rt-111", "ht-222", "lt-333", "sid-444", "aaa-555", "mu-666", "dev-777", "sk-888"] {
            XCTAssertFalse(out.contains(secret), "键名变体的值漏进日志了：\(secret)")
        }
        XCTAssertTrue(out.contains(#""refreshToken":"***""#), "打码要保留键名，否则看不出是哪个字段")
    }

    /// 一段真实形态的假 Cookie：打码后整串搜不到任何一段原文。
    func testRedactLeavesNoRecoverableCookieFragment() {
        let fakeCookie = "SUB=_2A25L" + String(repeating: "a1B2c3D4", count: 12)
        let raw = "cookie: \"\(fakeCookie)\""
        let out = LogStore.redact(raw)

        XCTAssertFalse(out.contains(fakeCookie), "整串 Cookie 还在")
        XCTAssertFalse(out.contains(String(fakeCookie.prefix(20))), "Cookie 前 20 位还在")
    }

    /// 对齐上游 e6a4220 的 audit 清单：手机号、验证码、小黑盒 ID 这类也要打掉，
    /// 但 `error_code` 这种排查必需的字段必须留着（上游是精确键名匹配，我们照抄一半）。
    func testRedactMasksUpstreamAuditKeys() {
        let raw = #"{"phone_num":"13800001111","phone":"13800001111","heybox_id":"123456","code":"654321","mid":"abc","error_code":"E1001"}"#
        let out = LogStore.redact(raw)

        for secret in ["13800001111", "123456", "654321"] {
            XCTAssertFalse(out.contains(secret), "上游 audit 要求打码的字段漏了：\(secret)")
        }
        XCTAssertTrue(out.contains(#""error_code":"E1001""#), "错误码是排查必需，不能被误打码")
    }

    /// 非敏感字段和非字符串值都不动，嵌套结构也不该被改坏。
    func testRedactKeepsHarmlessContent() {
        let raw = #"{"nickname":"小明","error_code":0,"task_list":["签到","抽奖"],"nested":{"status":"ok"}}"#
        let out = LogStore.redact(raw)

        XCTAssertEqual(out, raw, "没有敏感字段时应当原样输出")
    }

    /// 引号没闭合的畸形响应：不能崩，也不能把原文丢掉。
    func testRedactSurvivesMalformedJSON() {
        let raw = #"{"SESSDATA":"broken"#
        let out = LogStore.redact(raw)

        XCTAssertFalse(out.contains("broken"), "值没闭合时也要先打码")
    }

    /// 键名本身保留，只丢查询参数的值。排查时只关心「打了哪个接口」。
    func testSafePathDropsQueryValues() {
        let out = LogStore.safePath("https://api.xiaoheihe.cn/bbs/app/api/task/list?pkey=very-secret&heybox_id=9")

        XCTAssertFalse(out.contains("very-secret"), "URL 查询参数的值漏进日志了")
        XCTAssertTrue(out.contains("api.xiaoheihe.cn"))
        XCTAssertTrue(out.contains("pkey"), "参数名要留下，否则不知道调的是哪个接口")
    }

    /// 解析不了的 URL 不能原样回写：那可能正是一条带 token 的坏串。
    /// `http://[abc` 的 IPv6 括号没闭合，`URL(string:)` 一定返回 nil。
    func testSafePathHidesUnparsableInput() {
        let raw = "http://[abc/path?token=abc123"
        let out = LogStore.safePath(raw)

        XCTAssertFalse(out.contains("abc123"), "坏 URL 的原文漏进日志了")
        XCTAssertNotEqual(out, raw, "解析不了的 URL 不能原样返回")
    }

    /// append 统一走 sanitize：拼进日志的响应片段也会被打码，换行压成一行。
    func testSanitizeRedactsEveryLogMessage() {
        let raw = "返回 {\"SESSDATA\":\"sess-secret\",\"code\":0}\n第二行"
        let out = LogStore.sanitize(raw)

        XCTAssertFalse(out.contains("sess-secret"), "sanitize 漏掉了拼进日志的凭证")
        XCTAssertTrue(out.contains(#""SESSDATA":"***""#))
        XCTAssertTrue(out.contains("⏎"), "换行要压成一行")
        XCTAssertFalse(out.contains("\n"))
    }

    /// B 站扫码成功响应的 data.url 查询串里带着 SESSDATA / bili_jct。
    /// 键名 url 直接整段打码；其它非敏感键里的 URL 查询参数值也要洗掉。
    func testRedactMasksCredentialsInsideURLValues() {
        let raw = #"{"code":0,"msg":"ok","url":"https://passport.bilibili.com/x/passport-login/web/crossDomain?DedeUserID=12345&SESSDATA=sess-secret-value&bili_jct=jct-secret-value","next":"https://passport.bilibili.com/x/passport-login/web/crossDomain?SESSDATA=sess-secret-2&bili_jct=jct-secret-2&gourl=https%3A%2F%2Fwww.bilibili.com"}"#
        let out = LogStore.redact(raw)

        for secret in ["sess-secret-value", "jct-secret-value", "sess-secret-2", "jct-secret-2", "12345"] {
            XCTAssertFalse(out.contains(secret), "URL 里的凭据漏进日志了：\(secret)")
        }
        XCTAssertTrue(out.contains(#""url":"***""#), "url 键要整段打码")
        XCTAssertTrue(out.contains("SESSDATA=***"), "嵌在其它字段里的 URL 查询值也要打码")
        XCTAssertTrue(out.contains(#""msg":"ok""#), "无 URL 的普通字段原样保留")
    }

    /// WorkBuddy 国际版登录/续期响应里的 token 与邮箱不能出现在日志里。
    func testRedactMasksIntlTokensAndEmail() {
        let raw = #"{"accessToken":"test-intl-access-token","refreshToken":"test-intl-refresh-token","email":"intl-user@example.com","user_email":"nested@example.com","mail":"backup@example.com","msg":"国际版登录"}"#
        let out = LogStore.redact(raw)

        for secret in ["test-intl-access-token", "test-intl-refresh-token", "intl-user@example.com", "nested@example.com", "backup@example.com"] {
            XCTAssertFalse(out.contains(secret), "国际版 token/邮箱漏进日志了：\(secret)")
        }
        XCTAssertTrue(out.contains(#""accessToken":"***""#))
        XCTAssertTrue(out.contains(#""refreshToken":"***""#))
        XCTAssertTrue(out.contains(#""email":"***""#))
        XCTAssertTrue(out.contains(#""user_email":"***""#))
        XCTAssertTrue(out.contains(#""mail":"***""#))
        XCTAssertTrue(out.contains(#""msg":"国际版登录""#), "非敏感字段要保留")

        // 国际版账号 ID 带 intl: 前缀，日志里同样只留首尾各两位。
        let masked = LogStore.maskId("intl:intl-uid-001")
        XCTAssertFalse(masked.contains("intl-uid-001"))
        XCTAssertTrue(masked.hasPrefix("in"))
        XCTAssertTrue(masked.hasSuffix("01"))
    }

    /// 账号 ID 只留前 2 后 2；太短的整串打码。
    func testMaskId() {
        XCTAssertEqual(LogStore.maskId("1234567890"), "12******90")
        XCTAssertEqual(LogStore.maskId("12345"), "12*45")
        XCTAssertEqual(LogStore.maskId("123"), "***")
        XCTAssertEqual(LogStore.maskId(""), "*")
    }
}
