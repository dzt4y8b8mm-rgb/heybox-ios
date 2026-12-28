import XCTest
@testable import HeyboxCheckin

/// 网页登录完成判定的两条兜底：父域 cookie 匹配、落地 URL 取账号 id。
/// vivo 真机 bug（登录后一直转圈）就是这里两个方向都漏了。
final class WebLoginFallbackTests: XCTestCase {

    // MARK: - 父域 cookie

    /// 核心回归：凭据落在父域 `.vivo.com.cn`，我们查 `bbs.vivo.com.cn`，旧实现
    /// `".vivo.com.cn".contains("bbs.vivo.com.cn")` 为 false，整条凭据被丢掉。
    func testParentDomainCookieIsMatched() {
        XCTAssertTrue(WebCookieDomain.matches(cookieDomain: ".vivo.com.cn", target: "bbs.vivo.com.cn"))
        XCTAssertTrue(WebCookieDomain.matches(cookieDomain: "vivo.com.cn", target: "bbs.vivo.com.cn"))
        XCTAssertTrue(WebCookieDomain.matches(cookieDomain: ".163.com", target: "music.163.com"))
    }

    func testSameDomainAndSubdomainAreMatched() {
        XCTAssertTrue(WebCookieDomain.matches(cookieDomain: "bbs.vivo.com.cn", target: "bbs.vivo.com.cn"))
        XCTAssertTrue(WebCookieDomain.matches(cookieDomain: ".bbs.vivo.com.cn", target: "bbs.vivo.com.cn"))
        XCTAssertTrue(WebCookieDomain.matches(cookieDomain: "music.163.com", target: "163.com"))
    }

    /// 放宽到父域不能顺手把别的站也认了：`vvivo.com.cn` 不是 `bbs.vivo.com.cn` 的上级域。
    func testLookalikeDomainIsNotMatched() {
        XCTAssertFalse(WebCookieDomain.matches(cookieDomain: "vvivo.com.cn", target: "bbs.vivo.com.cn"))
        XCTAssertFalse(WebCookieDomain.matches(cookieDomain: "passport.vivo.com.cn", target: "bbs.vivo.com.cn"))
        XCTAssertFalse(WebCookieDomain.matches(cookieDomain: "notvivo.com.cn", target: "bbs.vivo.com.cn"))
        XCTAssertFalse(WebCookieDomain.matches(cookieDomain: "", target: "bbs.vivo.com.cn"))
        XCTAssertFalse(WebCookieDomain.matches(cookieDomain: "bbs.vivo.com.cn", target: ""))
    }

    // MARK: - 落地 URL 取 id

    /// vivo 回调落在 `bbs.vivo.com.cn/newbbs?openid=<uid>`，openid 就是它的账号 id。
    func testAccountIdIsReadFromLandingURL() {
        let url = URL(string: "https://bbs.vivo.com.cn/newbbs?openid=1234567&from=app")!
        XCTAssertEqual(WebLoginURL.accountId(url: url, keys: ["openid"]), "1234567")
    }

    func testAccountIdKeyIsCaseInsensitiveAndTrimmed() {
        let url = URL(string: "https://bbs.vivo.com.cn/newbbs?OpenId=%201234567%20")!
        XCTAssertEqual(WebLoginURL.accountId(url: url, keys: ["openid"]), "1234567")
    }

    func testAccountIdIsNilWhenAbsent() {
        XCTAssertNil(WebLoginURL.accountId(url: URL(string: "https://bbs.vivo.com.cn/newbbs")!, keys: ["openid"]))
        XCTAssertNil(WebLoginURL.accountId(url: URL(string: "https://bbs.vivo.com.cn/newbbs?openid=")!, keys: ["openid"]))
        // 没配键名时不做兜底，避免把无关 query 参数当账号 id。
        XCTAssertNil(WebLoginURL.accountId(url: URL(string: "https://bbs.vivo.com.cn/newbbs?openid=1")!, keys: []))
        XCTAssertNil(WebLoginURL.accountId(url: nil, keys: ["openid"]))
    }
}
